import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/env/env.dart';
import 'package:omi/utils/platform/platform_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Env implements EnvFields {
  @override
  String? get intercomAppId => 'fixture-intercom';
  @override
  String? get intercomIOSApiKey => 'fixture-key';
  @override
  String? get intercomAndroidApiKey => 'fixture-key';
  @override
  String? get apiBaseUrl => '';
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('optional Intercom initialization cannot hold request metadata or startup', () async {
    Env.init(_Env());
    SharedPreferences.setMockInitialValues({'deviceIdHash': 'fixture-device'});
    await SharedPreferencesUtil.init();
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/package_info'),
      (_) async => {'appName': 'omi', 'packageName': 'fixture.omi', 'version': '1.0', 'buildNumber': '1'},
    );
    final support = Completer<void>();
    var supportCalls = 0;
    messenger.setMockMethodCallHandler(const MethodChannel('maido.io/intercom'), (call) async {
      if (call.method == 'initialize') {
        supportCalls++;
        await support.future;
      }
      return null;
    });
    addTearDown(() {
      if (!support.isCompleted) support.complete();
      messenger.setMockMethodCallHandler(const MethodChannel('maido.io/intercom'), null);
      messenger.setMockMethodCallHandler(const MethodChannel('dev.fluttercommunity.plus/package_info'), null);
    });

    var ready = false;
    final initialization = PlatformManager.initializeServices().then((_) => ready = true);
    await pumpEventQueue();
    expect(supportCalls, 1, reason: 'the real Intercom platform boundary must be exercised');
    expect(PlatformManager.instance.appNamespace, 'fixture.omi');
    expect(ready, isTrue, reason: 'support chat is not a prerequisite for the first app frame');
    support.complete();
    await initialization;
  });
}
