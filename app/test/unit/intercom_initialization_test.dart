import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/env/env.dart';
import 'package:omi/utils/analytics/intercom.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/services/auth_service.dart';
import 'intercom_test_gateway.dart';

class _Env implements EnvFields {
  @override
  String? get intercomAppId => 'fixture-intercom';
  @override
  String? get intercomIOSApiKey => 'test-key';
  @override
  String? get intercomAndroidApiKey => 'test-key';
  @override
  String? get apiBaseUrl => '';
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('support callers join initialization, retry failure, and fence delayed identity work', () async {
    Env.init(_Env());
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    final gateway = IntercomTestGateway();
    final auth = AuthService.forTesting(tokenGateway: gateway);
    final manager = IntercomManager.forTesting(auth);
    void owner(String uid) {
      SharedPreferencesUtil().uid = uid;
      gateway.signIn(auth, uid);
    }

    final initialization = Completer<void>();
    final login = Completer<void>();
    var initializes = 0;
    final calls = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('maido.io/intercom');
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'isUserLoggedIn') return false;
      if (call.method == 'initialize') {
        initializes++;
        if (initializes == 1) throw PlatformException(code: 'fixture-init-error');
        await initialization.future;
      }
      if (call.method == 'loginIdentifiedUserWithUserId') {
        calls.add('owner:${call.arguments['userId']}');
        if (call.arguments['userId'] == 'current') await login.future;
      }
      return null;
    });
    addTearDown(() {
      if (!initialization.isCompleted) initialization.complete();
      if (!login.isCompleted) login.complete();
      messenger.setMockMethodCallHandler(channel, null);
    });

    await expectLater(manager.initIntercom(), throwsA(isA<PlatformException>()));
    await pumpEventQueue();
    final first = manager.initIntercom();
    final second = manager.initIntercom();
    expect(identical(first, second), isTrue);
    final display = manager.displayMessenger();
    final push = manager.sendTokenToIntercom('fixture-push-token');
    var stale = true;
    owner('stale');
    manager.configureUser(uid: 'stale', isCurrent: () => stale);
    await pumpEventQueue();
    expect(calls, ['initialize', 'initialize']);
    stale = false;
    owner('current');
    manager.configureUser(uid: 'current', isCurrent: () => true);
    initialization.complete();
    await Future.wait([first, second, display, push]);
    await pumpEventQueue();
    expect(calls, isNot(contains('owner:stale')));
    expect(calls, contains('owner:current'));
    expect(calls, isNot(contains('displayMessenger')), reason: 'the queued gesture belongs to the old owner revision');
    expect(calls, isNot(contains('sendTokenToIntercom')),
        reason: 'the queued push token must not cross identity changes');
    expect(calls, isNot(contains('updateUser')), reason: 'attributes follow the owner login');

    // A late native login cannot be cancelled, so the newest identity follows
    // it serially and the obsolete owner must not publish attributes.
    owner('newest');
    manager.configureUser(uid: 'newest', isCurrent: () => true);
    await pumpEventQueue();
    expect(calls, isNot(contains('owner:newest')));
    login.complete();
    await pumpEventQueue();
    expect(calls.where((value) => value.startsWith('owner:')), ['owner:current', 'owner:newest']);
    // The confirmed profile and product attributes belong only to the newest owner.
    expect(calls.where((value) => value == 'updateUser'), hasLength(2));
    // Positive control: current-owner consumers still use the initialized SDK.
    await manager.displayMessenger();
    await manager.sendTokenToIntercom('current-fixture-push-token');
    expect(calls, contains('displayMessenger'));
    expect(calls, contains('sendTokenToIntercom'));
    await manager.initIntercom();
    expect(initializes, 2, reason: 'successful initialization is reused');
  });
}
