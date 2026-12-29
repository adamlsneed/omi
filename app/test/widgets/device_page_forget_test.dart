import 'package:omi/services/pending_work/pending_work_store.dart';
import '../support/typed_conversation_screen.dart' show inertPendingWorkStore;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/capture/accessory_connect_panel.dart';
import 'package:omi/pages/home/device.dart';
import 'package:omi/services/devices/accessory_setup.dart';
import 'package:omi/pages/settings/device_settings.dart';
import 'package:omi/providers/device_provider.dart';

/// A device provider with no BLE behind it: paired/connected devices are absent, so the page
/// never reaches ServiceManager.
class _StubDeviceProvider extends ChangeNotifier implements DeviceProvider {
  _StubDeviceProvider({required this.connected, this.lastDevice, this.paired});

  bool connected;

  /// The device the page knows about while the link is down. Exposed as [connectedDevice], not
  /// [pairedDevice], so the page does not probe features through the (absent) device service.
  final BtDevice? lastDevice;

  /// What [getDeviceInfo] would have left behind: the stored device, or [BtDevice.empty] when
  /// nothing is remembered.
  final BtDevice? paired;
  int setIsConnectedCalls = 0;

  @override
  bool get isConnected => connected;

  @override
  bool get isSyncStalled => false; // The watchdog's stall (#15501) is not under test here.

  @override
  bool get hasRememberedDevice => paired?.id.isNotEmpty ?? false;

  @override
  bool get supportsInteractiveTutorial => connected && lastDevice != null;

  @override
  BtDevice? get connectedDevice => lastDevice;

  @override
  BtDevice? get pairedDevice => paired;

  @override
  int get batteryLevel => 0;

  @override
  int get displayBatteryLevel => batteryLevel;

  @override
  bool get batteryReadingStuck => false;
  @override
  int get settingsBatteryLevel => batteryLevel;

  @override
  bool get isCharging => false;

  @override
  bool get havingNewFirmware => false;

  @override
  String get latestStableFirmwareVersion => '';
  @override
  bool get offersStableFirmwareRollback => false;

  @override
  Future<void> getDeviceInfo({bool forceRefresh = false}) async {}

  @override
  void setIsConnected(bool value) {
    setIsConnectedCalls++;
    connected = value;
    notifyListeners();
  }

  @override
  Future<void> setConnectedDevice(BtDevice? device) async {}

  final disconnectsMarked = <String>[];
  @override
  void markDisconnectIntentional(String deviceId) => disconnectsMarked.add(deviceId);

  @override
  void updateConnectingStatus(bool value) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _app(DeviceProvider provider, Widget page) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: ChangeNotifierProvider<DeviceProvider>.value(value: provider, child: page),
  );
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(finder, 200, scrollable: find.byType(Scrollable).first);
  await tester.pump();
}

void main() {
  setUp(() async {
    final previousStore = PendingWorkStore.instance;
    final store = inertPendingWorkStore();
    PendingWorkStore.instance = store;
    addTearDown(() {
      PendingWorkStore.instance = previousStore;
      store.dispose();
    });
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  testWidgets('Forget Device asks first, and Cancel keeps the device', (tester) async {
    final provider = _StubDeviceProvider(connected: true);
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider, const DeviceSettings()));
    await tester.pump();

    expect(find.byKey(const Key('connect_device_button')), findsNothing);
    final forget = find.byKey(const Key('forget_device_button'));
    await _scrollTo(tester, forget);
    expect(find.descendant(of: forget, matching: find.text('Forget Device')), findsOneWidget);
    // Disconnect is its own row: it keeps the device, Forget removes it.
    expect(find.byKey(const Key('disconnect_device_button')), findsOneWidget);

    await tester.tap(forget);
    await tester.pumpAndSettle();

    expect(find.text('Forget Device?'), findsOneWidget);
    expect(find.text('Omi will stop connecting to this device.'), findsOneWidget);
    expect(find.text("Don't ask again"), findsNothing);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(find.text('Forget Device?'), findsNothing);
    expect(provider.setIsConnectedCalls, 0);
    expect(find.byType(DeviceSettings), findsOneWidget);
  });

  testWidgets('forgetting the displayed recorder leaves a different saved selection alone', (tester) async {
    final first = BtDevice(id: 'record-1234', name: 'Omi', type: DeviceType.omi, rssi: -50);
    final second = BtDevice(id: 'record-5678', name: 'Omi', type: DeviceType.omi, rssi: -60);
    final prefs = SharedPreferencesUtil();
    await prefs.btDeviceSet(first);
    await prefs.btDeviceSet(second);
    final provider = _StubDeviceProvider(connected: true, lastDevice: first);
    addTearDown(provider.dispose);
    await tester.pumpWidget(_app(provider, const DeviceSettings()));
    final forget = find.byKey(const Key('forget_device_button'));
    await _scrollTo(tester, forget);
    await tester.tap(forget);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forget Device').last);
    await tester.pumpAndSettle();
    expect(provider.disconnectsMarked, [first.id]);
    expect(prefs.btDevice.id, second.id);
    expect(prefs.btDevices.map((device) => device.id), [second.id]);
  });

  testWidgets('a busy iOS picker lets the user disconnect and retry without forgetting', (tester) async {
    final first = BtDevice(id: 'record-1234', name: 'Omi', type: DeviceType.omi, rssi: -50);
    await SharedPreferencesUtil().btDeviceSet(first);
    final provider = _StubDeviceProvider(connected: true, lastDevice: first);
    addTearDown(provider.dispose);
    var picks = 0;
    await tester.pumpWidget(_app(
        provider,
        Scaffold(
            body: SingleChildScrollView(
                child: AccessoryConnectPanel(
          onConnected: () {},
          devices: () async => [first],
          nearby: (_) async => {},
          pick: (_) async {
            picks++;
            return const AccessoryPick(AccessoryPickOutcome.failed, central: 'busy', refusal: 'central_alive');
          },
        )))));
    await tester.pumpAndSettle();
    final add = find.byKey(const Key('connect_accessory_add_device'));
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(provider.disconnectsMarked, isEmpty);
    await tester.tap(find.byKey(const Key('disconnect_for_pairing')));
    await tester.pumpAndSettle();
    expect(provider.disconnectsMarked, [first.id]);
    expect(SharedPreferencesUtil().btDevice.id, first.id);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(picks, 2);
  });

  testWidgets('a connected Omi links to the device picker with its distinguishing ID', (tester) async {
    final provider = _StubDeviceProvider(
      connected: true,
      lastDevice: BtDevice(id: 'pendant-DEA5', name: 'Omi', type: DeviceType.omi, rssi: -60),
    );
    addTearDown(provider.dispose);
    await tester.pumpWidget(_app(provider, const DeviceSettings()));
    final choose = find.byKey(const Key('choose_recording_device'));
    await _scrollTo(tester, choose);
    expect(choose.hitTestable(), findsOneWidget);
    expect(find.descendant(of: choose, matching: find.text('Your devices')), findsOneWidget);
    expect(find.descendant(of: choose, matching: find.text('Omi · DEA5')), findsOneWidget);
    expect(provider.disconnectsMarked, isEmpty);
  });

  testWidgets('Disconnect Device drops the link without asking, and keeps the device', (tester) async {
    final provider = _StubDeviceProvider(
      connected: true,
      lastDevice: BtDevice(id: 'pendant-1', name: 'Omi', type: DeviceType.omi, rssi: -60),
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider, const DeviceSettings()));
    await tester.pump();

    final disconnect = find.byKey(const Key('disconnect_device_button'));
    await _scrollTo(tester, disconnect);
    await tester.tap(disconnect);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Forget Device?'), findsNothing);
    expect(provider.disconnectsMarked, ['pendant-1']);
    expect(provider.setIsConnectedCalls, 1);
    expect(find.byType(DeviceSettings), findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 5));
    expect(find.byKey(const Key('disconnect_device_button')), findsNothing);
    // Connect is back by the disconnected message, above the current scroll position.
    final connect = find.byKey(const Key('connect_device_button'));
    await tester.scrollUntilVisible(connect, -200, scrollable: find.byType(Scrollable).first);
    await tester.pump();
    expect(connect.hitTestable(), findsOneWidget);
    expect(provider.connectedDevice?.id, 'pendant-1');
  });

  for (final type in DeviceType.values) {
    testWidgets('a saved disconnected ${type.name} shows Connect Device without scrolling', (tester) async {
      await tester.binding.setSurfaceSize(const Size(402, 874));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final provider = _StubDeviceProvider(
        connected: false,
        paired: BtDevice(id: 'saved-1', name: 'Saved device', type: type, rssi: -60),
      );
      addTearDown(provider.dispose);

      await tester.pumpWidget(_app(provider, const DeviceSettings()));
      await tester.pump();

      final connect = find.byKey(const Key('connect_device_button'));
      expect(connect.hitTestable(), findsOneWidget);
      final l10n = AppLocalizations.of(tester.element(connect));
      expect(tester.getTopLeft(connect).dy, greaterThan(tester.getBottomLeft(find.text(l10n.connectDeviceMessage)).dy));
      expect(tester.getBottomRight(connect).dy, lessThanOrEqualTo(874));
      expect(find.byKey(const Key('disconnect_device_button')), findsNothing);
    });
  }

  testWidgets('the full disconnected page offers just one Connect Device and keeps Forget below', (tester) async {
    // Build the entire lazy list so a second action at the bottom cannot escape the count.
    await tester.binding.setSurfaceSize(const Size(402, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final provider = _StubDeviceProvider(connected: false);
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider, const DeviceSettings()));
    await tester.pump();

    final connect = find.byKey(const Key('connect_device_button'));
    expect(connect, findsOneWidget);
    expect(find.text('Connect Device'), findsOneWidget);
    final forget = find.byKey(const Key('forget_device_button'));
    expect(tester.getTopLeft(forget).dy, greaterThan(tester.getBottomRight(connect).dy));
    expect(find.byKey(const Key('disconnect_device_button')), findsNothing);
  });

  testWidgets('the home alias shows the same page, with "Disconnected" and "Offline Sync"', (tester) async {
    final provider = _StubDeviceProvider(connected: false);
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider, const ConnectedDevice()));
    await tester.pump();

    expect(find.byType(DeviceSettings), findsOneWidget);
    expect(find.text('Disconnected'), findsWidgets);
    expect(find.text('Offline'), findsNothing);

    await _scrollTo(tester, find.text('Offline Sync'));
    expect(find.text('Offline Sync'), findsOneWidget);
    expect(find.text('SD Card Sync'), findsNothing);
  });

  testWidgets('a remembered but disconnected pendant still offers Diagnostics', (tester) async {
    final provider = _StubDeviceProvider(
      connected: false,
      lastDevice: BtDevice(id: 'pendant-1', name: 'Omi', type: DeviceType.omi, rssi: -60),
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider, const DeviceSettings()));
    await tester.pump();

    await _scrollTo(tester, find.text('Diagnostics'));
    expect(find.text('Diagnostics'), findsOneWidget);
  });

  testWidgets('no remembered device offers no Diagnostics', (tester) async {
    final provider = _StubDeviceProvider(connected: false);
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider, const DeviceSettings()));
    await tester.pump();

    expect(find.text('Diagnostics', skipOffstage: false), findsNothing);
  });

  testWidgets('the empty device sentinel (id "") offers no Diagnostics either', (tester) async {
    // getDeviceInfo() leaves pairedDevice = BtDevice.empty() when nothing is remembered; that
    // must not open native diagnostics keyed by a blank device id.
    final provider = _StubDeviceProvider(connected: false, paired: BtDevice.empty());
    addTearDown(provider.dispose);

    await tester.pumpWidget(_app(provider, const DeviceSettings()));
    await tester.pump();

    expect(find.text('Diagnostics', skipOffstage: false), findsNothing);
  });
}
