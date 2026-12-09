import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/env/env.dart';
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/services/capture/capture_controller.dart' show firmwareDoubleTapPauseEnabled;
import 'package:omi/services/services.dart';
import 'package:omi/utils/platform/platform_manager.dart';

class _TestEnvFields implements EnvFields {
  @override
  String? get posthogApiKey => null;
  @override
  String? get apiBaseUrl => null;
  @override
  String? get intercomAppId => null;
  @override
  String? get intercomIOSApiKey => null;
  @override
  String? get intercomAndroidApiKey => null;
  @override
  String? get googleClientId => null;
  @override
  String? get googleClientSecret => null;
  @override
  bool? get useWebAuth => false;
  @override
  bool? get useAuthCustomToken => false;
}

// Fork firmware sends button state 6 on a press-and-hold (idea capture ENTER)
// and 7 when the hold mode ends (EXIT). The pendant enters idea-capture mode on
// its own, so the app must follow those signals even when upstream's Omi button
// actions toggle is off. Packets go through the same decoder the live BLE
// listener uses.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.path,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/package_info'),
      (call) async => {'appName': 'omi', 'packageName': 'com.omi.test', 'version': '0.0.0', 'buildNumber': '1'},
    );
    try {
      Env.init(_TestEnvFields());
    } catch (_) {}
    try {
      await ServiceManager.init();
    } catch (_) {}
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({'deviceIdHash': 'test-device-hash'});
    await SharedPreferencesUtil.init();
    await PlatformManager.initializeServices();
  });

  test('hold signals drive idea capture while Omi button actions are disabled', () async {
    var processCalls = 0;
    final processing = Completer<void>();
    final provider = CaptureProvider(
      speakerHaptic: (_, __) async => true,
      processInProgressConversation: () async {
        processCalls++;
        if (!processing.isCompleted) processing.complete();
        return null;
      },
    );
    provider.updateRecordingDevice(BtDevice(name: 'Omi', id: 'test-id', type: DeviceType.omi, rssi: -40));
    SharedPreferencesUtil().omiButtonActionsEnabled = false;

    provider.handleButtonPacketForTesting('test-id', [6, 0, 0, 0]);
    await pumpEventQueue();
    expect(provider.isIdeaCaptureActive, isTrue);

    provider.handleButtonPacketForTesting('test-id', [7, 0, 0, 0]);
    await processing.future.timeout(const Duration(seconds: 4));
    await pumpEventQueue();
    expect(provider.isIdeaCaptureActive, isFalse);
    expect(processCalls, 1, reason: 'leaving idea capture force-processes the captured window');

    provider.dispose();
  });

  test('idea End is admitted before the exit haptic can block', () async {
    final processed = Completer<void>();
    final exitHaptic = Completer<bool>();
    final hapticStarted = Completer<void>();
    var calls = 0;
    final provider = CaptureProvider(
      speakerHaptic: (_, pattern) {
        if (pattern != 1) return Future.value(true);
        hapticStarted.complete();
        return exitHaptic.future;
      },
      processInProgressConversation: () async {
        calls++;
        if (!processed.isCompleted) processed.complete();
        return null;
      },
    );
    addTearDown(() {
      if (!exitHaptic.isCompleted) exitHaptic.complete(true);
      provider.dispose();
    });
    provider.updateRecordingDevice(BtDevice(name: 'Omi', id: 'test-id', type: DeviceType.omi, rssi: -40));
    provider.handleButtonPacketForTesting('test-id', [6, 0, 0, 0]);
    await pumpEventQueue();
    provider.handleButtonPacketForTesting('test-id', [7, 0, 0, 0]);
    await processed.future.timeout(const Duration(seconds: 4));
    await hapticStarted.future.timeout(const Duration(seconds: 4));
    expect(calls, 1);
    expect(exitHaptic.isCompleted, isFalse);
    exitHaptic.complete(true);
  });

  test('firmware double-tap pause stays off while the app ignores button actions', () {
    final prefs = SharedPreferencesUtil();
    prefs.doubleTapAction = 1;
    prefs.omiButtonActionsEnabled = true;
    expect(firmwareDoubleTapPauseEnabled(prefs), isTrue);

    // Firmware would mute itself while the app kept showing recording.
    prefs.omiButtonActionsEnabled = false;
    expect(firmwareDoubleTapPauseEnabled(prefs), isFalse);

    prefs.omiButtonActionsEnabled = true;
    prefs.doubleTapAction = 0;
    expect(firmwareDoubleTapPauseEnabled(prefs), isFalse);
  });
  test('an exit haptic spanning a replacement cannot process the replacement recording', () async {
    final haptic = Completer<void>();
    final release = Completer<bool>();
    final processed = Completer<void>();
    final seen = <int>[];
    late CaptureProvider provider;
    provider = CaptureProvider(speakerHaptic: (_, level) {
      if (level != 1) return Future.value(true);
      haptic.complete();
      return release.future;
    }, processInProgressConversation: () async {
      seen.add(provider.systemSurfaceConversationRevision);
      if (!processed.isCompleted) processed.complete();
      return null;
    });
    addTearDown(() async {
      if (!release.isCompleted) release.complete(true);
      await pumpEventQueue();
      provider.dispose();
    });
    provider.updateRecordingDevice(BtDevice(name: 'Omi', id: 'test-id', type: DeviceType.omi, rssi: -40));
    provider.handleButtonPacketForTesting('test-id', [6, 0, 0, 0]);
    await pumpEventQueue();
    expect(provider.isIdeaCaptureActive, isTrue);
    provider.handleButtonPacketForTesting('test-id', [7, 0, 0, 0]);
    await haptic.future.timeout(const Duration(seconds: 4));
    provider.startNewOfflineRecording();
    final replacement = provider.systemSurfaceConversationRevision;
    release.complete(true);
    await processed.future.timeout(const Duration(seconds: 4));
    await pumpEventQueue();
    expect(seen, hasLength(1));
    expect(seen.single, lessThan(replacement));
  });
}
