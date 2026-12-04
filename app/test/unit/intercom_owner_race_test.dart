import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/env/env.dart';
import 'package:omi/utils/analytics/intercom.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Env implements EnvFields {
  @override
  String? get intercomAppId => 'fixture-intercom';
  @override
  String? get apiBaseUrl => '';
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final manager = IntercomManager.instance;
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = MethodChannel('maido.io/intercom');

  setUpAll(() async {
    Env.init(_Env());
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('direct onboarding login and captured update cannot cross sign-out during initialization', () async {
    final initialized = Completer<void>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'initialize') await initialized.future;
      if (call.method == 'loginIdentifiedUserWithUserId') calls.add('login:${call.arguments['userId']}');
      if (call.method == 'updateUser') calls.add('update:${call.arguments['userId']}');
      if (call.method == 'logout') calls.add('logout');
      return null;
    });
    addTearDown(() async {
      if (!initialized.isCompleted) initialized.complete();
      await pumpEventQueue();
    });
    SharedPreferencesUtil().uid = 'owner-a';
    final login = manager.loginIdentifiedUser('owner-a');
    final update = manager.updateUser('a@example.invalid', 'A', 'owner-a');
    await pumpEventQueue();
    expect(calls, isEmpty, reason: 'the native initialization is held');
    SharedPreferencesUtil().uid = '';
    manager.configureUser(uid: null, login: false, isCurrent: () => SharedPreferencesUtil().uid.isEmpty);
    initialized.complete();
    await Future.wait([login, update]);
    await pumpEventQueue();
    expect(calls.where((call) => call.startsWith('login:') || call.startsWith('update:')), isEmpty,
        reason: 'every manager entrypoint must fence captured identity work, not configureUser alone');
    expect(calls, contains('logout'), reason: 'iOS login:false still clears a previously native-identified user');
  });

  test('a direct native login already in flight is followed by sign-out cleanup', () async {
    final nativeLogin = Completer<void>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'loginIdentifiedUserWithUserId') await nativeLogin.future;
      return null;
    });
    addTearDown(() async {
      if (!nativeLogin.isCompleted) nativeLogin.complete();
      await pumpEventQueue();
    });
    SharedPreferencesUtil().uid = 'owner-a';
    final login = manager.loginIdentifiedUser('owner-a');
    await pumpEventQueue();
    expect(calls, contains('loginIdentifiedUserWithUserId'), reason: 'exercise the already-issued native call');
    SharedPreferencesUtil().uid = '';
    manager.configureUser(uid: null, login: false, isCurrent: () => true);
    nativeLogin.complete();
    await login;
    await pumpEventQueue();
    expect(calls.last, 'logout', reason: 'late native completion must not leave owner A signed in to support');
    expect(calls, isNot(contains('updateUser')));
  });

  test('current-owner direct login and profile update still reach the native SDK', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'loginIdentifiedUserWithUserId') calls.add('login:${call.arguments['userId']}');
      if (call.method == 'updateUser') calls.add('update:${call.arguments['userId']}');
      return null;
    });
    SharedPreferencesUtil().uid = 'current-owner';
    final login = manager.loginIdentifiedUser('current-owner');
    final update = manager.updateUser('current@example.invalid', 'Current', 'current-owner');
    await Future.wait([login, update]);
    expect(calls, ['login:current-owner', 'update:current-owner']);
  });

  test('direct login and update serialize with a newer configured owner', () async {
    final nativeLogin = Completer<void>();
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'loginIdentifiedUserWithUserId') {
        calls.add('login:${call.arguments['userId']}');
        if (call.arguments['userId'] == 'owner-a') await nativeLogin.future;
      }
      if (call.method == 'updateUser') calls.add('update:${call.arguments['userId']}');
      return null;
    });
    addTearDown(() async {
      if (!nativeLogin.isCompleted) nativeLogin.complete();
      await pumpEventQueue();
    });
    SharedPreferencesUtil().uid = 'owner-a';
    final login = manager.loginIdentifiedUser('owner-a');
    await pumpEventQueue();
    final staleUpdate = manager.updateUser('a@example.invalid', 'A', 'owner-a');
    SharedPreferencesUtil().uid = 'owner-b';
    manager.configureUser(uid: 'owner-b', isCurrent: () => SharedPreferencesUtil().uid == 'owner-b');
    await pumpEventQueue();
    expect(calls, ['login:owner-a'], reason: 'owner B cannot race an uncancellable owner A login');
    nativeLogin.complete();
    await Future.wait([login, staleUpdate]);
    await pumpEventQueue();
    expect(calls.where((call) => call.startsWith('login:')), ['login:owner-a', 'login:owner-b']);
    expect(calls, isNot(contains('update:owner-a')));
    expect(calls.where((call) => call.startsWith('update:')), hasLength(1));
  });
}
