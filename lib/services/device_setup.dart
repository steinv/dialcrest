import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:twilio_voice/twilio_voice.dart';

/// The permissions and calling account the app needs on this device, however
/// many Twilio accounts there are. Android handles one permission request at
/// a time (a second one is dropped or refused), so everything asked for here
/// is shared between callers and asked one after another.
class DeviceSetup {
  DeviceSetup({TwilioVoicePlatform Function()? platform, Future<bool> Function()? askNotifications})
      : _platform = platform ?? (() => TwilioVoicePlatform.instance),
        _askNotifications = askNotifications ?? _askFirebase;

  static final DeviceSetup instance = DeviceSetup();

  final TwilioVoicePlatform Function() _platform;
  final Future<bool> Function() _askNotifications;

  Future<void> _queue = Future.value();
  Future<bool>? _notifications;
  Future<List<String>>? _phonePermissions;
  Future<void>? _startup;

  Future<T> _oneAtATime<T>(Future<T> Function() job) {
    final result = _queue.then((_) => job());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  static Future<bool> _askFirebase() async {
    final settings = await FirebaseMessaging.instance.requestPermission();
    return settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
  }

  /// Asks for notification permission; returns whether it is granted.
  Future<bool> requestNotifications() =>
      _notifications ??= _oneAtATime(_askNotifications).whenComplete(() => _notifications = null);

  /// Asks for the two Android permissions registering the calling account
  /// needs; returns the human-readable names of those still denied.
  Future<List<String>> ensurePhonePermissions() =>
      _phonePermissions ??= _oneAtATime(() async {
        final platform = _platform();
        if (!await platform.hasReadPhoneStatePermission()) {
          await platform.requestReadPhoneStatePermission();
        }
        if (!await platform.hasReadPhoneNumbersPermission()) {
          await platform.requestReadPhoneNumbersPermission();
        }
        return [
          if (!await platform.hasReadPhoneStatePermission()) 'Phone state',
          if (!await platform.hasReadPhoneNumbersPermission()) 'Phone numbers',
        ];
      }).whenComplete(() => _phonePermissions = null);

  /// Silent launch-time setup: asks for notifications, then registers the
  /// ConnectionService PhoneAccount and, if the user hasn't enabled it yet,
  /// opens the system screen where they can (Android requires that manual
  /// step). Only for a user who finished onboarding: until then the wizard
  /// explains and does all of this.
  Future<void> runStartup() => _startup ??= _runStartup().whenComplete(() => _startup = null);

  Future<void> _runStartup() async {
    try {
      await requestNotifications();
    } catch (e) {
      debugPrint('Error requesting notification permission: $e');
    }
    try {
      // Only bail out on what registerPhoneAccount itself needs. CALL_PHONE
      // and the microphone are requested when a call is placed.
      if ((await ensurePhonePermissions()).isNotEmpty) {
        debugPrint('Skipping phone account setup: required permissions were denied.');
        return;
      }
      final platform = _platform();
      await platform.registerPhoneAccount();
      if (!await platform.isPhoneAccountEnabled()) await platform.openPhoneAccountSettings();
    } catch (e) {
      debugPrint('Error ensuring phone account is enabled: $e');
    }
  }
}
