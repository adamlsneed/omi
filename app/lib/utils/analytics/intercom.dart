import 'dart:async';

import 'package:intercom_flutter/intercom_flutter.dart';
import 'package:flutter/foundation.dart';

import 'package:omi/backend/http/api_fallback.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/env/env.dart';
import 'package:omi/utils/device.dart';
import 'package:omi/utils/platform/platform_service.dart';

class IntercomManager {
  static final IntercomManager _instance = IntercomManager._internal();
  static IntercomManager get instance => _instance;
  static final SharedPreferencesUtil _preferences = SharedPreferencesUtil();

  IntercomManager._internal();

  Intercom get _intercom => Intercom.instance;
  Future<void>? _initialization;

  Future<void> initIntercom() {
    final pending = _initialization;
    if (pending != null) return pending;
    final initialization = _initializeIntercom();
    _initialization = initialization;
    // Retry a failed initialization later, never duplicate a pending SDK call.
    unawaited(initialization.then<void>((_) {}, onError: (Object error, StackTrace stack) {
      if (identical(_initialization, initialization)) _initialization = null;
    }));
    return initialization;
  }

  Future<void> _run(Future<void> Function() action) {
    final revision = _userConfigurationRevision;
    // All SDK work shares the identity queue: a late user update must not finish
    // after a newer login, and queued work must not cross an owner revision.
    return _enqueueUserAction(() => _runCurrent(revision, action));
  }

  Future<void> _runCurrent(int revision, Future<void> Function() action) async {
    if (!_isIntercomEnabled || revision != _userConfigurationRevision) return;
    await initIntercom();
    if (revision != _userConfigurationRevision) return;
    await action();
  }

  Future<void> displayMessenger() => _run(() => _intercom.displayMessenger());

  /// Support login must not hold cached messages, app data or deep links.
  /// Fence delayed work to the caller's current owner.
  Future<void> _userConfiguration = Future<void>.value();
  int _userConfigurationRevision = 0;

  Future<void> _enqueueUserAction(Future<void> Function() action) {
    final operation = _userConfiguration.then((_) => action());
    // A failed optional operation must not poison subsequent logout/identity
    // cleanup. Return its original result to callers that observe the failure.
    _userConfiguration = operation.catchError((Object error) {});
    return operation;
  }

  void configureUser({required String? uid, required bool Function() isCurrent, bool login = true}) {
    final revision = ++_userConfigurationRevision;
    // Native login cannot be cancelled. Serialize it so a late old login cannot
    // finish after the new owner's login and replace that support identity.
    unawaited(_enqueueUserAction(
      () => _configureUser(uid, () => revision == _userConfigurationRevision && isCurrent(), login),
    ));
  }

  Future<void> _configureUser(String? uid, bool Function() isCurrent, bool login) async {
    try {
      if (!_isIntercomEnabled) return;
      await initIntercom();
      if (!isCurrent()) return;
      if (login && uid != null) {
        await _intercom.loginIdentifiedUser(userId: uid);
      } else if (uid == null) {
        // login:false on iOS means no anonymous login, not "keep the old user".
        // This also cleans up a previously issued login after it settles.
        await _intercom.logout();
        if (!isCurrent() || !login) return;
        await _intercom.loginUnidentifiedUser();
      }
      // No additional await between this owner check and the SDK side effect.
      if (isCurrent()) await _intercom.updateUser(customAttributes: _userAttributes);
    } catch (error) {
      debugPrint('Support identity setup deferred: ${error.runtimeType}');
      recordFallback(const ApiFallbackEvent(reason: ApiFallbackReason.error, outcome: ApiFallbackOutcome.degraded));
    }
  }

  /// Whether the messenger can be shown on this platform with the configured
  /// credentials. UI that offers a chat entry point hides itself when false.
  bool get isIntercomEnabled => _isIntercomEnabled;

  bool get _isIntercomEnabled =>
      PlatformService.isIntercomSupported && (Env.intercomAppId != null && Env.intercomAppId!.isNotEmpty);

  factory IntercomManager() {
    return _instance;
  }

  Future<void> _initializeIntercom() async {
    if (Env.intercomAppId == null) return;
    return PlatformService.executeIfSupportedAsync(
      _isIntercomEnabled,
      () => _intercom.initialize(
        Env.intercomAppId!,
        iosApiKey: Env.intercomIOSApiKey,
        androidApiKey: Env.intercomAndroidApiKey,
      ),
    );
  }

  Future displayChargingArticle(String device) async {
    return _run(() async {
      if (device == 'Omi DevKit 2') {
        return await _intercom.displayArticle('10003257-how-to-charge-devkit2');
      } else if (DeviceUtils.isDefaultOmiName(device)) {
        return await _intercom.displayArticle('12123047-how-to-charge-omi');
      } else {
        return await _intercom.displayArticle('9907475-how-to-charge-the-device');
      }
    });
  }

  Future loginIdentifiedUser(String uid) async {
    final revision = ++_userConfigurationRevision;
    return _enqueueUserAction(() => _runCurrent(revision, () => _intercom.loginIdentifiedUser(userId: uid)));
  }

  Future loginUnidentifiedUser() async {
    final revision = ++_userConfigurationRevision;
    return _enqueueUserAction(() => _runCurrent(revision, () async {
          await _intercom.logout();
          if (revision == _userConfigurationRevision) await _intercom.loginUnidentifiedUser();
        }));
  }

  Future displayEarnMoneyArticle() async {
    return _run(() => _intercom.displayArticle('10401566-build-publish-and-earn-with-omi-apps'));
  }

  Future displayFirmwareUpdateArticle() async {
    return _run(() => _intercom.displayArticle('9995941-updating-your-devkit2-firmware'));
  }

  Future logEvent(String eventName, {Map<String, dynamic>? metaData}) async {
    return _run(() => _intercom.logEvent(eventName, metaData));
  }

  Future updateCustomAttributes(Map<String, dynamic> attributes) async {
    return _run(() => _intercom.updateUser(customAttributes: attributes));
  }

  Future updateUser(String? email, String? name, String? uid) async {
    return _run(() => _intercom.updateUser(email: email, name: name, userId: uid));
  }

  Map<String, dynamic> get _userAttributes => {
        'Notifications Enabled': _preferences.notificationsEnabled,
        'Location Enabled': _preferences.locationEnabled,
        'Apps Enabled Count': _preferences.enabledAppsCount,
        'Apps Integrations Enabled Count': _preferences.enabledAppsIntegrationsCount,
        'Speaker Profile': _preferences.hasSpeakerProfile,
        'Calendar Enabled': _preferences.calendarEnabled,
        'Primary Language': _preferences.userPrimaryLanguage,
        'Authorized Storing Recordings': _preferences.permissionStoreRecordingsEnabled,
      };

  Future<void> setUserAttributes() => _run(() => _intercom.updateUser(customAttributes: _userAttributes));

  Future<void> sendTokenToIntercom(String token) async {
    return _run(() => _intercom.sendTokenToIntercom(token));
  }
}
