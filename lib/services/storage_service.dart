import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../../models/message.dart';
import '../models/call.dart';
import '../models/twilio_account.dart';

class TooManyAccountsException implements Exception {}

class StorageService extends ChangeNotifier {
  late SharedPreferences _prefs;
  final FlutterSecureStorage _secureStorage;

  StorageService({FlutterSecureStorage? secureStorage})
      : _secureStorage = secureStorage ?? const FlutterSecureStorage();

  /// Secure-storage key of the signed-in accounts, a JSON list of
  /// [TwilioAccount], in the order they were added.
  static const _accountsKey = 'twilio_accounts';

  /// The single account's keys from before multi-account support, migrated
  /// into [_accountsKey] on first launch.
  static const _legacySidKey = 'twilio_account_sid';
  static const _legacyTokenKey = 'twilio_auth_token';

  List<TwilioAccount> _accounts = [];

  /// Cached history per account SID.
  final Map<String, List<PhoneCall>> _calls = {};
  final Map<String, List<Message>> _messages = {};

  /// Every account signed in on this device, oldest first.
  List<TwilioAccount> get accounts => List.unmodifiable(_accounts);

  /// The first account signed in. The UI shows only this one until it can
  /// show several side by side; it is null when no account is signed in.
  TwilioAccount? get primaryAccount => _accounts.isEmpty ? null : _accounts.first;

  TwilioAccount? account(String sid) {
    for (final account in _accounts) {
      if (account.sid == sid) return account;
    }
    return null;
  }

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    await _loadAccounts();
    if (!_loadFailed) await _onAccountsLoaded();
  }

  /// Whether the stored accounts could not be read (e.g. the keychain of a
  /// phone that is still locked). [_accounts] is then empty although accounts
  /// may well be stored, so saving it as is would erase them.
  bool _loadFailed = false;
  bool get accountsUnreadable => _loadFailed;

  Future<void> _onAccountsLoaded() async {
    await _migrateLegacyHistory();
    for (final account in _accounts) {
      _calls[account.sid] = _loadCalls(account.sid);
      _messages[account.sid] = _loadMessages(account.sid);
    }
    await _publishAccounts();
  }

  /// Reads the accounts again if that failed earlier. Returns whether that
  /// brought any back.
  Future<bool> recoverAccounts() async {
    if (!_loadFailed) return false;
    await _loadAccounts();
    if (_loadFailed) return false;
    await _onAccountsLoaded();
    notifyListeners();
    return hasCredentials();
  }

  static const _publishedAccountsKey = 'signed_in_accounts';

  /// Records which accounts are signed in where the push handlers, which run
  /// without the app, can read it: IncomingMessageFcmHandler.kt and the
  /// background handler in main.dart. Holds no credentials.
  Future<void> _publishAccounts() =>
      _prefs.setString(_publishedAccountsKey, '|${_accounts.map((a) => a.sid).join('|')}|');

  /// Whether a push for [accountSid] may be shown: not once the account was
  /// removed here, even if the backend doesn't know that yet.
  static bool showsPushesFor(SharedPreferences prefs, String accountSid) {
    final published = prefs.getString(_publishedAccountsKey);
    return published == null || published.contains('|$accountSid|');
  }

  /// Removed accounts this device could not be taken off the line of yet —
  /// see AccountRemoval.
  List<String> get pendingUnregistrations => _prefs.getStringList('pending_unregistrations') ?? const [];

  Future<void> addPendingUnregistration(String accountSid) =>
      _prefs.setStringList('pending_unregistrations', [...{...pendingUnregistrations, accountSid}]);

  Future<void> removePendingUnregistration(String accountSid) => _prefs.setStringList(
      'pending_unregistrations', pendingUnregistrations.where((sid) => sid != accountSid).toList());

  bool hasCredentials() => _accounts.isNotEmpty;

  // Accounts
  Future<void> _loadAccounts() async {
    final String? stored, sid, token;
    try {
      stored = await _secureStorage.read(key: _accountsKey);
      // The single account of before the update, if it wasn't moved over yet.
      sid = stored == null ? await _secureStorage.read(key: _legacySidKey) : null;
      token = stored == null ? await _secureStorage.read(key: _legacyTokenKey) : null;
      _loadFailed = false;
    } catch (e) {
      debugPrint('Error reading credentials: $e');
      _loadFailed = true;
      return;
    }
    try {
      if (stored != null) {
        _accounts = (jsonDecode(stored) as List)
            .map((json) => TwilioAccount.fromJson(json as Map<String, dynamic>))
            .toList();
        return;
      }
      // First launch after the update: move the single legacy account over.
      if (sid != null && token != null) {
        _accounts = [TwilioAccount(sid: sid, authToken: token)];
        await _saveAccounts();
      }
      await _secureStorage.delete(key: _legacySidKey);
      await _secureStorage.delete(key: _legacyTokenKey);
    } catch (e) {
      debugPrint('Error loading credentials: $e');
    }
  }

  Future<void> _saveAccounts() => _secureStorage.write(
        key: _accountsKey,
        value: jsonEncode(_accounts.map((a) => a.toJson()).toList()),
      );

  /// Adds an account, or stores a new Auth Token for one already signed in
  /// (keeping its place). Throws [TooManyAccountsException] past
  /// [TwilioAccount.maxAccounts].
  Future<void> addAccount(String accountSid, String authToken) async {
    // Bring back accounts that couldn't be read at launch before saving over
    // them. If they stay unreadable now that the phone is in use they are
    // lost anyway, and refusing would lock the user out for good.
    for (var attempt = 0; _loadFailed && attempt < 3; attempt++) {
      if (attempt > 0) await Future<void>.delayed(const Duration(milliseconds: 200));
      await recoverAccounts();
    }
    final updated = List<TwilioAccount>.from(_accounts);
    final index = updated.indexWhere((a) => a.sid == accountSid);
    if (index >= 0) {
      updated[index] = updated[index].copyWith(authToken: authToken);
    } else {
      final account = TwilioAccount(sid: accountSid, authToken: authToken);
      if (updated.length >= TwilioAccount.maxAccounts) throw TooManyAccountsException();
      updated.add(account);
    }
    final previous = _accounts;
    _accounts = updated;
    try {
      await _saveAccounts();
    } catch (e) {
      _accounts = previous;
      debugPrint('Error saving credentials: $e');
      throw Exception('Failed to save credentials');
    }
    _loadFailed = false;
    await removePendingUnregistration(accountSid);
    await _publishAccounts();
    _calls.putIfAbsent(accountSid, () => _loadCalls(accountSid));
    _messages.putIfAbsent(accountSid, () => _loadMessages(accountSid));
    notifyListeners();
  }

  /// Stores [accountSid]'s Twilio friendly name, shown to tell accounts apart.
  Future<void> setAccountName(String accountSid, String name) async {
    final index = _accounts.indexWhere((a) => a.sid == accountSid);
    if (index < 0 || _accounts[index].name == name) return;
    _accounts = List<TwilioAccount>.from(_accounts)
      ..[index] = _accounts[index].copyWith(name: name);
    try {
      await _saveAccounts();
    } catch (e) {
      debugPrint('Error saving account name: $e');
    }
    notifyListeners();
  }

  /// The Voice identities this device registered a line name for with
  /// twilio_voice (see AccountsService), so stale ones can be removed.
  List<String> get lineLabelIds => _prefs.getStringList('line_label_ids') ?? const [];

  Future<void> setLineLabelIds(List<String> ids) => _prefs.setStringList('line_label_ids', ids);

  /// The account whose lines the app shows — see AccountsService.active.
  String? get activeAccountSid => _prefs.getString('active_account_sid');

  Future<void> setActiveAccountSid(String accountSid) async {
    await _prefs.setString('active_account_sid', accountSid);
  }

  /// Forgets an account and its cached history. Its per-device settings
  /// (onboarding done, selected number, …) stay, for when it is added again.
  Future<void> removeAccount(String accountSid) async {
    _accounts = _accounts.where((a) => a.sid != accountSid).toList();
    await _publishAccounts();
    try {
      await _saveAccounts();
    } catch (e) {
      debugPrint('Error removing credentials: $e');
      throw Exception('Failed to clear credentials');
    }
    _calls.remove(accountSid);
    _messages.remove(accountSid);
    await _prefs.remove(_callsKey(accountSid));
    await _prefs.remove(_messagesKey(accountSid));
    notifyListeners();
  }

  /// When twilioRegister last completed successfully for [accountSid] on this
  /// device, or null if it's never run. Lets TwilioService skip re-running the
  /// (expensive, but idempotent) registration on every app launch.
  DateTime? getLastVoiceRegistration(String accountSid) {
    final millis = _prefs.getInt('twilio_registered_at_$accountSid');
    return millis != null ? DateTime.fromMillisecondsSinceEpoch(millis) : null;
  }

  Future<void> setLastVoiceRegistration(String accountSid, DateTime time) async {
    await _prefs.setInt('twilio_registered_at_$accountSid', time.millisecondsSinceEpoch);
  }

  /// The caller-id number the user picked for [accountSid] on this device, or
  /// null if they've never chosen one (in which case TwilioService falls back
  /// to the account's first phone number).
  String? getSelectedPhoneNumber(String accountSid) {
    return _prefs.getString('selected_phone_number_$accountSid');
  }

  Future<void> setSelectedPhoneNumber(String accountSid, String phoneNumber) async {
    await _prefs.setString('selected_phone_number_$accountSid', phoneNumber);
    notifyListeners();
  }

  /// Whether this device is in "vacation mode" for [accountSid] — paused from
  /// registering for incoming-call pushes on THIS device only. Other devices/
  /// clients sharing the same Twilio account are unaffected. Defaults to
  /// false (online / receiving calls).
  bool getVacationMode(String accountSid) {
    return _prefs.getBool('vacation_mode_$accountSid') ?? false;
  }

  Future<void> setVacationMode(String accountSid, bool vacationMode) async {
    await _prefs.setBool('vacation_mode_$accountSid', vacationMode);
    notifyListeners();
  }

  /// Whether this device has already run the one-time "configure the caller-id
  /// number for incoming too" onboarding for [accountSid] (see
  /// TwilioService._ensureIncomingConfigured). Set once onboarding succeeds so
  /// it never re-runs — in particular so it never re-adds incoming config that
  /// an advanced user later cleared on purpose.
  bool getIncomingAutoConfigured(String accountSid) {
    return _prefs.getBool('incoming_autoconfigured_$accountSid') ?? false;
  }

  Future<void> setIncomingAutoConfigured(String accountSid, bool value) async {
    await _prefs.setBool('incoming_autoconfigured_$accountSid', value);
  }

  /// Whether the first-run onboarding wizard has been finished (or explicitly
  /// skipped) for [accountSid] on this device. Per-device — most of what the
  /// wizard drives (OS permissions, the Android calling-account toggle) is
  /// device-local — so it correctly shows again when the same account signs in
  /// on a new device. Defaults to false so a brand-new user always sees it once.
  bool getOnboardingCompleted(String accountSid) {
    return _prefs.getBool('onboarding_completed_$accountSid') ?? false;
  }

  Future<void> setOnboardingCompleted(String accountSid, bool value) async {
    await _prefs.setBool('onboarding_completed_$accountSid', value);
  }

  List<String> getKnownPhoneNumbers(String accountSid) {
    return _prefs.getStringList('known_phone_numbers_$accountSid') ?? [];
  }

  Future<void> setKnownPhoneNumbers(String accountSid, List<String> numbers) async {
    await _prefs.setStringList('known_phone_numbers_$accountSid', numbers);
  }

  /// The store entitlement (paid subscription) this device last verified, if
  /// any. Deliberately NOT keyed by accountSid: a paid subscription belongs to
  /// the person's store account, not the Twilio line, so it follows them across
  /// whatever Twilio account they sign into. `store` is 'app_store'/'play_store'
  /// and `token` is the StoreKit signedTransactionInfo / Play purchaseToken the
  /// backend re-verifies. Both null for a device that has only ever trialed.
  String? get paidEntitlementStore => _prefs.getString('paid_entitlement_store');
  String? get paidEntitlementToken => _prefs.getString('paid_entitlement_token');

  Future<void> setPaidEntitlement(String store, String token) async {
    await _prefs.setString('paid_entitlement_store', store);
    await _prefs.setString('paid_entitlement_token', token);
  }

  Future<void> clearPaidEntitlement() async {
    await _prefs.remove('paid_entitlement_store');
    await _prefs.remove('paid_entitlement_token');
  }

  // History caches, one per account.
  static String _callsKey(String accountSid) => 'calls_$accountSid';
  static String _messagesKey(String accountSid) => 'messages_$accountSid';

  /// Before multi-account support the caches were global; they belonged to
  /// the one account there was.
  Future<void> _migrateLegacyHistory() async {
    final owner = primaryAccount?.sid;
    for (final (legacy, keyed) in [('calls', _callsKey), ('messages', _messagesKey)]) {
      final cached = _prefs.getStringList(legacy);
      if (cached == null) continue;
      if (owner != null && _prefs.getStringList(keyed(owner)) == null) {
        await _prefs.setStringList(keyed(owner), cached);
      }
      await _prefs.remove(legacy);
    }
  }

  List<PhoneCall> _loadCalls(String accountSid) {
    final callsJson = _prefs.getStringList(_callsKey(accountSid)) ?? [];
    return callsJson.map((json) => PhoneCall.fromJson(jsonDecode(json))).toList()
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp)); // newest first
  }

  List<Message> _loadMessages(String accountSid) {
    final messagesJson = _prefs.getStringList(_messagesKey(accountSid)) ?? [];
    return messagesJson.map((json) => Message.fromJson(jsonDecode(json))).toList()
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp)); // most recent first
  }

  /// [accountSid]'s cached call history, newest first.
  List<PhoneCall> callsFor(String accountSid) => _calls[accountSid] ?? const [];

  /// [accountSid]'s cached messages, most recent first.
  List<Message> messagesFor(String accountSid) => _messages[accountSid] ?? const [];

  Future<void> addCall(String accountSid, PhoneCall call) async {
    if (account(accountSid) == null) return;
    (_calls[accountSid] ??= []).insert(0, call); // newest first
    await _saveCalls(accountSid);
    notifyListeners();
  }

  /// Replaces [accountSid]'s cached call history with a freshly fetched list
  /// (e.g. from the Twilio REST API), kept sorted newest-first. Persisted so
  /// the list can be shown instantly — and offline — on the next launch.
  Future<void> setCalls(String accountSid, List<PhoneCall> calls) async {
    if (account(accountSid) == null) return;
    _calls[accountSid] = List<PhoneCall>.from(calls)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    await _saveCalls(accountSid);
    notifyListeners();
  }

  Future<void> clearCallHistory(String accountSid) async {
    _calls[accountSid]?.clear();
    await _saveCalls(accountSid);
    notifyListeners();
  }

  Future<void> _saveCalls(String accountSid) async {
    final callsJson = callsFor(accountSid).map((call) => jsonEncode(call.toJson())).toList();
    await _prefs.setStringList(_callsKey(accountSid), callsJson);
  }

  Future<void> addMessage(String accountSid, Message message) async {
    if (account(accountSid) == null) return;
    final messages = _messages[accountSid] ??= [];
    // Upsert by id so a message inserted live from a foreground push isn't
    // duplicated when the same message arrives again via a notification tap.
    // Real messages are keyed by their Twilio SID; synthetic ids never collide.
    messages.removeWhere((m) => m.id == message.id);
    messages.insert(0, message); // Add to beginning of list
    await _saveMessages(accountSid);
    notifyListeners();
  }

  /// Swaps in a fuller copy of a message already cached, keeping its place.
  Future<void> replaceMessage(String accountSid, Message message) async {
    final messages = _messages[accountSid];
    final index = messages?.indexWhere((m) => m.id == message.id) ?? -1;
    if (index < 0) return;
    messages![index] = message;
    await _saveMessages(accountSid);
    notifyListeners();
  }

  /// Replaces [accountSid]'s cached messages with a freshly fetched page (e.g.
  /// from the Twilio REST API), kept sorted newest-first. Persisted so recent
  /// messages can still be shown — and grouped into conversations — when offline.
  Future<void> setMessages(String accountSid, List<Message> messages) async {
    if (account(accountSid) == null) return;
    _messages[accountSid] = List<Message>.from(messages)
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
    await _saveMessages(accountSid);
    notifyListeners();
  }

  Future<void> clearMessageHistory(String accountSid) async {
    _messages[accountSid]?.clear();
    await _saveMessages(accountSid);
    notifyListeners();
  }

  Future<void> _saveMessages(String accountSid) async {
    final messagesJson =
        messagesFor(accountSid).map((message) => jsonEncode(message.toJson())).toList();
    await _prefs.setStringList(_messagesKey(accountSid), messagesJson);
  }
}
