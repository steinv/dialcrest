import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:twilio_voice/twilio_voice.dart';

import '../models/twilio_account.dart';
import 'account_auth_service.dart';
import 'account_removal.dart';
import 'device_setup.dart';
import 'storage_service.dart';
import 'subscription_service.dart';
import 'twilio_service.dart';

/// The Twilio accounts signed in on this device, all live at once: one
/// [TwilioService] per account, and a single [SubscriptionService] they share
/// (the license belongs to the person, so it covers every account).
///
/// Also the one owner of the app-wide push hooks — FCM's foreground stream,
/// notification taps, the native incoming-message channel and push-token
/// rotation — since there is only one of each however many accounts there
/// are. Each push names its account (`accountSid` in the payload), and is
/// handed to that account's service.
class AccountsService extends ChangeNotifier {
  final StorageService _storage;
  final AccountAuthService _auth;
  final AccountRemoval _removal;
  late final TwilioService Function(TwilioAccount account) _createService;
  late final SubscriptionService subscription;

  /// Keyed by account SID.
  final Map<String, TwilioService> _services = {};

  /// A text arrived on [account] while the app is in the foreground: update
  /// the open conversation live, or show the in-app banner. On iOS it comes
  /// from [FirebaseMessaging.onMessage]; on Android the app's own
  /// FirebaseMessagingService handles the push natively (so onMessage never
  /// reaches Dart there) and forwards it over [_incomingMessageChannel] as
  /// `onForegroundMessage` while the app is resumed. `truncated` means the
  /// push only had room for the start of the text.
  void Function(TwilioService account, String from, String body, String messageSid, String to,
      {required bool truncated})? onIncomingMessage;

  /// The user tapped a notification for a text on [account] (app was
  /// backgrounded or killed): open that conversation.
  void Function(TwilioService account, String from, String body)? onOpenConversation;

  /// The user tapped a missed-call notification (iOS only: on Android that
  /// notification belongs to the system dialer). The account is the one that
  /// was called, or null if the notification doesn't say.
  void Function(TwilioService? account)? onOpenCallHistory;

  /// Android's equivalent of `FirebaseMessaging.onMessage` and
  /// `getInitialMessage()`/`onMessageOpenedApp` — see
  /// IncomingMessageFcmHandler.kt/MainActivity.kt.
  static const _incomingMessageChannel =
      MethodChannel('be.peblet.twilio_phone/incoming_message');

  /// iOS only in practice: detects taps on the local notification
  /// _firebaseMessagingBackgroundHandler (main.dart) builds from a silent push —
  /// only sent by a backend that predates the alert push (incomingMessageApns).
  final FlutterLocalNotificationsPlugin _localNotifications = FlutterLocalNotificationsPlugin();

  StreamSubscription<RemoteMessage>? _onMessageSubscription;
  StreamSubscription<RemoteMessage>? _onMessageOpenedAppSubscription;
  StreamSubscription<String>? _tokenRefreshSubscription;
  StreamSubscription<User?>? _authSubscription;

  /// Tail of the line-name syncs, which must not interleave.
  Future<void> _lineLabelSync = Future.value();

  bool _started = false;
  bool _disposed = false;

  /// True while accounts are being signed out; the UI is blocked then (see
  /// SignOutGate).
  bool get signingOut => _signingOut;
  bool _signingOut = false;

  /// [removal] must be the app's one instance, which it shares with sign-in.
  /// [auth] and [serviceFactory] are for tests.
  AccountsService({
    required StorageService storageService,
    required AccountRemoval removal,
    AccountAuthService? auth,
    TwilioService Function(TwilioAccount account)? serviceFactory,
  })  : _storage = storageService,
        _removal = removal,
        _auth = auth ?? AccountAuthService.instance {
    _createService = serviceFactory ?? _twilioService;
  }

  /// The services of every signed-in account, in the order they were added.
  List<TwilioService> get services =>
      _storage.accounts.map((a) => _services[a.sid]).whereType<TwilioService>().toList();

  /// The account whose lines the app shows (its history, messages and
  /// settings, and the caller id it dials with). The others keep ringing and
  /// receiving messages in the background. The last one chosen, or else the
  /// first account; null when no account is signed in.
  TwilioService? get active {
    final chosen = _storage.activeAccountSid;
    if (chosen != null && _services.containsKey(chosen)) return _services[chosen];
    final first = _storage.primaryAccount?.sid;
    return first == null ? null : _services[first];
  }

  /// Shows [accountSid]'s lines.
  Future<void> setActive(String accountSid) async {
    if (!_services.containsKey(accountSid) || active?.accountSid == accountSid) return;
    await _storage.setActiveAccountSid(accountSid);
    notifyListeners();
  }

  /// [accountSid]'s name for the UI — see [TwilioAccount.displayName].
  String displayName(String accountSid) =>
      _storage.account(accountSid)?.displayName ?? accountSid;

  TwilioService? service(String accountSid) => _services[accountSid];

  /// Starts a service for every stored account and begins routing pushes.
  /// Set the callbacks first: a notification tap that launched the app is
  /// delivered right away.
  void start() {
    if (_started) return;
    _started = true;
    subscription = SubscriptionService(storageService: _storage);
    // A verified purchase re-registers every account for calls and SMS
    // notifications at once, instead of waiting for the next launch.
    subscription.onEntitlementVerified = () {
      for (final service in _services.values) {
        unawaited(service.refreshRegistrations());
      }
    };
    for (final account in _storage.accounts) {
      _startService(account);
    }
    // Once for the whole device, not per account.
    if (_storage.accounts.any((a) => _storage.getOnboardingCompleted(a.sid))) {
      unawaited(DeviceSetup.instance.runStartup());
    }
    unawaited(_initializePushRouting());
    unawaited(_refreshNames());
    // The line names are keyed by Voice identity, which includes the uid: a
    // recreated anonymous identity needs them registered again.
    _authSubscription = FirebaseAuth.instance.authStateChanges().listen((_) => _scheduleLineLabelSync());
  }

  /// Every change to the accounts (added, removed, renamed, another one shown)
  /// also re-syncs the line names the call screen shows.
  @override
  void notifyListeners() {
    // A sign-out can outlive the screen that owns this.
    if (_disposed) return;
    super.notifyListeners();
    _scheduleLineLabelSync();
  }

  void _scheduleLineLabelSync() {
    _lineLabelSync = _lineLabelSync.then((_) => _syncLineLabels()).catchError((Object e) {
      debugPrint('Could not sync line names: $e');
    });
  }

  /// With several accounts, tells twilio_voice each account's name for this
  /// device's Voice identity on it (`<AccountSid>_<uid>`, deviceIdentity in
  /// functions/src/shared/webhooks.ts) as a registered client, and has the
  /// incoming-call screen show the caller and then that name: it shows which
  /// account rings — natively, even when the app isn't running. With one
  /// account there is nothing to tell apart, so it shows only the caller.
  Future<void> _syncLineLabels() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final services = this.services;
    final wanted = <String, String>{
      if (uid != null && services.length > 1)
        for (final service in services) '${service.accountSid}_$uid': displayName(service.accountSid),
    };
    final platform = TwilioVoicePlatform.instance;
    for (final id in _storage.lineLabelIds) {
      if (!wanted.containsKey(id)) await platform.unregisterClient(id);
    }
    for (final entry in wanted.entries) {
      await platform.registerClient(entry.key, entry.value);
    }
    await _storage.setLineLabelIds(wanted.keys.toList());
    await platform.setIncomingCallDisplay(
      wanted.isEmpty ? IncomingCallDisplay.caller : IncomingCallDisplay.callerAndRecipient,
    );
  }

  TwilioService _startService(TwilioAccount account) {
    // Link the identity to this account so its RTDB reads/writes are
    // authorized. Cheap when the token already carries it; best-effort —
    // every RTDB reader ensureLinked()s itself, and offline falls back to
    // defaults. Links run one at a time in AccountAuthService.
    unawaited(
      _auth
          .ensureLinked(account.sid, account.authToken)
          .catchError((Object e) => debugPrint('Skipping account link for ${account.sid}: $e')),
    );
    return _services[account.sid] = _createService(account);
  }

  TwilioService _twilioService(TwilioAccount account) => TwilioService(
        accountSid: account.sid,
        authToken: account.authToken,
        storageService: _storage,
        entitlementProvider: () => subscription.currentEntitlement,
        entitlementRecovery: subscription.recoverEntitlement,
      );

  /// Fetches each account's Twilio name, which can change in the console.
  Future<void> _refreshNames() async {
    for (final service in _services.values.toList()) {
      final name = await service.fetchAccountName();
      if (name != null && !_disposed) await _storage.setAccountName(service.accountSid, name);
    }
    if (!_disposed) notifyListeners();
  }

  /// Signs in one more account (or a new Auth Token for one already signed
  /// in), starts its service and shows it. Throws [TooManyAccountsException] past
  /// [TwilioAccount.maxAccounts]. The credentials must already be validated.
  Future<TwilioService> addAccount(String accountSid, String authToken) async {
    await _removal.settled;
    await _storage.addAccount(accountSid, authToken);
    final existing = _services.remove(accountSid);
    existing?.dispose();
    final service = _startService(_storage.account(accountSid)!);
    await _storage.setActiveAccountSid(accountSid);
    notifyListeners();
    unawaited(service.fetchAccountName().then((name) async {
      if (name == null || _disposed) return;
      await _storage.setAccountName(accountSid, name);
      if (!_disposed) notifyListeners();
    }));
    return service;
  }

  /// Signs one account out of this device: stops it ringing and pushing
  /// messages here, drops it from the identity's claims and forgets its
  /// credentials and cached history. Signing out the last account also drops
  /// the identity, so its claims can't be reused by whoever signs in next.
  Future<void> removeAccount(String accountSid) => _signOut([accountSid]);

  /// Signs every account out of this device.
  Future<void> removeAllAccounts() => _signOut(_storage.accounts.map((a) => a.sid).toList());

  Future<void> _signOut(List<String> accountSids) async {
    if (_signingOut) return;
    _signingOut = true;
    notifyListeners();
    final leaving = {for (final sid in accountSids) sid: _services[sid]};
    try {
      await _removal.signOut(
        accountSids,
        retire: (sid) async => await leaving[sid]?.retire() ?? true,
      );
    } finally {
      for (final MapEntry(key: sid, value: service) in leaving.entries) {
        service?.dispose();
        _services.remove(sid);
      }
      _signingOut = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _onMessageSubscription?.cancel();
    _onMessageOpenedAppSubscription?.cancel();
    _tokenRefreshSubscription?.cancel();
    _authSubscription?.cancel();
    _incomingMessageChannel.setMethodCallHandler(null);
    final platform = TwilioVoicePlatform.instance;
    // Only clear the hook if it's still ours: a later AccountsService may
    // already have installed its own. (Tear-offs of the same instance method
    // compare equal.)
    if (platform.deviceTokenChanged == _onDeviceTokenChanged) {
      platform.setOnDeviceTokenChanged((_) {});
    }
    if (_started) subscription.dispose();
    for (final service in _services.values) {
      service.dispose();
    }
    _services.clear();
    super.dispose();
  }

  /// The account a push or tap belongs to. A payload without an account (sent
  /// by a backend, or shown by an app version, from before several accounts)
  /// goes to the account shown; one naming an account no longer signed in is
  /// dropped.
  TwilioService? _route(Object? accountSid) {
    if (accountSid is String && accountSid.isNotEmpty) return _services[accountSid];
    return active;
  }

  /// The account a call came in on, from the Voice identity that was called:
  /// `client:<AccountSid>_<uid>` (deviceIdentity in
  /// functions/src/shared/webhooks.ts). Null if it names no signed-in account.
  TwilioService? accountForIdentity(String? identity) {
    final sid = RegExp(r'^(?:client:)?(AC[0-9a-f]{32})_').firstMatch(identity ?? '')?.group(1);
    return sid == null ? null : _services[sid];
  }

  /// Opens the call history for a tapped missed-call notification ([tap]:
  /// `{to: <called Voice identity>}`). Returns whether the UI took it.
  bool _handleMissedCallTap(Object? tap) {
    final handler = onOpenCallHistory;
    if (handler == null) return false;
    handler(accountForIdentity(tap is Map ? tap['to'] as String? : null));
    return true;
  }

  // ---- Push routing --------------------------------------------------------

  /// Wires up the foreground live-update/banner path ([onIncomingMessage]),
  /// the "tap a notification to open the conversation" path
  /// ([onOpenConversation], covering a cold start and an already-running tap
  /// on both platforms), the missed-call tap ([onOpenCallHistory]) and
  /// push-token rotation.
  Future<void> _initializePushRouting() async {
    // FCM rotates the device token occasionally (token TTL, app reinstall/data
    // clear, restore to a new device, etc). Without re-pushing it to Twilio
    // and the backend, the old binding silently stops receiving pushes.
    _tokenRefreshSubscription = FirebaseMessaging.instance.onTokenRefresh.listen((_) => _onPushTokenRotated());
    // twilio_voice reports a new push token as a DEVICETOKEN event. On Android
    // that is the FCM token: the app's own DialcrestFirebaseMessagingService is
    // the only FCM receiver, so firebase_messaging's service — and with it
    // onTokenRefresh above — never runs there. On iOS it is the PushKit token,
    // which the plugin registers itself, but only with the last access token it
    // was given: every account must register it again.
    TwilioVoicePlatform.instance.setOnDeviceTokenChanged(_onDeviceTokenChanged);

    try {
      // iOS only: initialize() throws on Android without Android settings.
      if (Platform.isIOS) {
        await _localNotifications.initialize(
          settings: const InitializationSettings(iOS: DarwinInitializationSettings()),
          onDidReceiveNotificationResponse: (details) => _handleNotificationPayload(details.payload),
        );
        final launchDetails = await _localNotifications.getNotificationAppLaunchDetails();
        if (launchDetails?.didNotificationLaunchApp == true) {
          _handleNotificationPayload(launchDetails!.notificationResponse?.payload);
        }
      }
      if (_disposed) return;

      _onMessageSubscription = FirebaseMessaging.onMessage.listen(_handleForegroundMessage);

      _incomingMessageChannel.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'onIncomingMessage':
            _handleNativeExtras(call.arguments);
          case 'onForegroundMessage':
            // The native side falls back to a system notification unless this is true.
            return _handleNativeForegroundMessage(call.arguments);
          case 'onOpenCallHistory':
            // AppDelegate keeps the tap pending for getInitialOpenCallHistory unless this is true.
            return _handleMissedCallTap(call.arguments);
        }
        return null;
      });
      final initialExtras = await _incomingMessageChannel
          .invokeMethod<Map<Object?, Object?>>('getInitialIncomingMessage');
      _handleNativeExtras(initialExtras);
      if (Platform.isIOS) {
        final missedCall =
            await _incomingMessageChannel.invokeMethod<Map<Object?, Object?>>('getInitialOpenCallHistory');
        if (missedCall != null) _handleMissedCallTap(missedCall);

        // The incoming-message push is an alert iOS shows by itself (see
        // incomingMessageApns in functions/src/shared/webhooks.ts); its taps
        // arrive through firebase_messaging, not flutter_local_notifications.
        _onMessageOpenedAppSubscription = FirebaseMessaging.onMessageOpenedApp.listen(_handleRemoteMessageTap);
        final initialMessage = await FirebaseMessaging.instance.getInitialMessage();
        if (initialMessage != null) _handleRemoteMessageTap(initialMessage);
      }
    } catch (e, stackTrace) {
      debugPrint('Error initializing notification-tap handling: $e');
      debugPrintStack(stackTrace: stackTrace);
    }
  }

  void _onDeviceTokenChanged(String _) {
    for (final service in _services.values) {
      service.onPushTokenRotated(messaging: Platform.isAndroid);
    }
  }

  void _onPushTokenRotated() {
    for (final service in _services.values) {
      service.onPushTokenRotated();
    }
  }

  /// iOS: a tap on an incoming-message alert opens its conversation.
  void _handleRemoteMessageTap(RemoteMessage message) {
    if (message.data['dialcrest_type'] != 'incoming_message') return;
    final from = message.data['sender'];
    if (from == null || from.isEmpty) return;
    final account = _route(message.data['accountSid']);
    if (account == null) return;
    onOpenConversation?.call(account, from, message.data['body'] ?? '');
  }

  /// iOS: a text arriving while the app is in the foreground.
  void _handleForegroundMessage(RemoteMessage message) {
    if (message.data['dialcrest_type'] != 'incoming_message') return;
    final account = _route(message.data['accountSid']);
    if (account == null || account.isVacationMode) return;
    onIncomingMessage?.call(
      account,
      message.data['sender'] ?? '',
      message.data['body'] ?? '',
      message.data['messageSid'] ?? '',
      message.data['to'] ?? '',
      truncated: message.data['truncated'] == 'true',
    );
  }

  /// Android's [_handleForegroundMessage]: an incoming-message push that
  /// IncomingMessageFcmHandler.kt forwarded because the app is resumed. Returns
  /// whether it was taken (or deliberately suppressed: vacation mode, or an
  /// account no longer signed in); false — no UI listening yet — makes the
  /// native side post the system notification.
  bool _handleNativeForegroundMessage(Object? arguments) {
    if (arguments is! Map) return false;
    final account = _route(arguments['accountSid']);
    if (account == null || account.isVacationMode) return true;
    final handler = onIncomingMessage;
    if (handler == null) return false;
    final from = arguments['from'] as String?;
    if (from == null || from.isEmpty) return false;
    handler(
      account,
      from,
      (arguments['body'] as String?) ?? '',
      (arguments['messageSid'] as String?) ?? '',
      (arguments['to'] as String?) ?? '',
      truncated: arguments['truncated'] == 'true',
    );
    return true;
  }

  /// Extras from a tapped [IncomingMessageFcmHandler] Android notification,
  /// forwarded either at cold start or live via MainActivity.onNewIntent.
  void _handleNativeExtras(Map<Object?, Object?>? extras) {
    if (extras == null) return;
    final from = extras['from'] as String?;
    if (from == null) return;
    final account = _route(extras['accountSid']);
    if (account == null) return;
    onOpenConversation?.call(account, from, (extras['body'] as String?) ?? '');
  }

  /// A tapped iOS local notification, built by _firebaseMessagingBackgroundHandler
  /// (main.dart) with a JSON-encoded {from, body, accountSid} payload.
  void _handleNotificationPayload(String? payload) {
    if (payload == null) return;
    try {
      final decoded = jsonDecode(payload) as Map<String, dynamic>;
      final from = decoded['from'] as String?;
      if (from == null) return;
      final account = _route(decoded['accountSid']);
      if (account == null) return;
      onOpenConversation?.call(account, from, (decoded['body'] as String?) ?? '');
    } catch (e) {
      debugPrint('Error decoding notification payload: $e');
    }
  }
}
