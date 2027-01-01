import 'dart:async';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

/// Owns the app's Firebase identity, which exists purely to authorize
/// account-scoped RTDB and Storage access (see database.rules.json). The
/// identity is an anonymous Firebase user carrying the `accountSids` custom
/// claim — every Twilio account it is linked to, as `|AC…|AC…|` — stamped
/// server-side by the twilioLinkAccount function once that account's
/// credentials are verified. Linking adds an account; it never replaces the
/// others, so one device can be on several Twilio accounts at once.
///
/// The identity is deliberately disposable: account data is keyed by
/// accountSid, not by its uid — the one exception being the server-only device
/// record the backend keeps per uid and prunes itself — and Firebase's anonymous-account
/// auto-cleanup deletes anon users ~30 days after creation regardless of
/// activity. So this service re-establishes the identity on demand — if the user
/// is signed out, the token lacks an expected account, or the anon account was
/// auto-deleted, it signs in anonymously again and re-links every account
/// using the (separately stored, persistent) Twilio credentials. All of this is
/// transparent to the user, who never re-enters anything.
///
/// A singleton because the Firebase identity is process-global and several
/// services ([TwilioService], [SubscriptionService], startup in main) need to
/// gate their RTDB access on it.
class AccountAuthService {
  AccountAuthService._();
  static final AccountAuthService instance = AccountAuthService._();

  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFunctions _functions =
      FirebaseFunctions.instanceFor(region: 'europe-west1');

  /// Every account linked (or being linked) this session, with its Auth Token,
  /// so recovery — after an auto-cleanup deletion, or any dropped claim — can
  /// re-link all of them without the callers having to re-supply them.
  final Map<String, String> _tokens = {};

  /// Whether this device still holds [accountSid] (see [setAccountFilter]).
  bool Function(String accountSid) _holds = (_) => true;

  /// Only accounts [holds] says the device still has may be linked. Linking
  /// adds to the claims, so a late link for an account the user just removed
  /// — a service's RTDB read still in flight — would put it back on the
  /// identity, and after a logout it would carry over to whoever signs in
  /// next. Set once at startup, from the account store.
  void setAccountFilter(bool Function(String accountSid) holds) => _holds = holds;

  /// De-dupes concurrent link attempts per account.
  final Map<String, Future<void>> _linksInFlight = {};

  /// Identity work runs one job at a time. The backend merges a link into the
  /// claims it reads, so two links running at once could each drop the
  /// other's account; and recreating the identity must not race a link.
  Future<void> _queue = Future.value();

  /// FirebaseAuth error codes that mean the current anonymous account is gone or
  /// no longer usable — e.g. deleted by the 30-day auto-cleanup — and the right
  /// response is to create a fresh anonymous identity and re-link.
  static const _recoverableIdentityErrors = {
    'user-not-found',
    'user-token-expired',
    'user-disabled',
    'user-token-revoked',
    'invalid-user-token',
  };

  Future<T> _serialized<T>(Future<T> Function() job) {
    final result = _queue.then((_) => job());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Ensures an anonymous Firebase identity exists. Idempotent; safe to call
  /// before any RTDB access. Does not itself set any account claim.
  Future<void> ensureSignedIn() async {
    if (_auth.currentUser == null) {
      await _auth.signInAnonymously();
    }
  }

  /// Re-establishes this device's anonymous identity after a callable rejected
  /// it as 'unauthenticated' — typically because Firebase's ~30-day anonymous
  /// auto-cleanup deleted the user while a cached ID token still looked valid.
  /// Forces an ID-token refresh (which surfaces the deletion), recreates the
  /// anonymous user if it's gone — then re-linking every account — or else
  /// links [accountSid] again. Data is keyed by accountSid and by store
  /// identity, never by uid, so nothing is lost: the backend simply registers
  /// this device under its new uid on the next call.
  Future<void> recoverIdentity(String accountSid, String authToken) {
    _tokens[accountSid] = authToken;
    return _serialized(() async {
      final user = _auth.currentUser;
      try {
        if (user == null) throw FirebaseAuthException(code: 'user-not-found');
        await user.getIdToken(true);
      } on FirebaseAuthException catch (e) {
        if (!_recoverableIdentityErrors.contains(e.code)) rethrow;
        debugPrint('Anon identity invalid (${e.code}); recreating before retrying.');
        await _recreateAndRelinkAll(first: accountSid);
        return;
      }
      await _callLinkFunction(accountSid, authToken);
    });
  }

  /// Links the current identity to [accountSid] for RTDB authorization:
  /// verifies the creds and adds the account to the claims server-side
  /// (twilioLinkAccount), then refreshes the ID token so the claim is live.
  /// Remembers the creds for later transparent recovery. Concurrent calls for
  /// the same account share one attempt; different accounts link one after
  /// another.
  Future<void> link(String accountSid, String authToken) {
    _tokens[accountSid] = authToken;
    final inFlight = _linksInFlight[accountSid];
    if (inFlight != null) return inFlight;
    late final Future<void> attempt;
    // Only clear the guard if it still points at *this* attempt, so a newer
    // attempt's guard survives an older one completing.
    attempt = _serialized(() => _runLink(accountSid, authToken)).whenComplete(() {
      if (identical(_linksInFlight[accountSid], attempt)) _linksInFlight.remove(accountSid);
    });
    return _linksInFlight[accountSid] = attempt;
  }

  Future<void> _runLink(String accountSid, String authToken) async {
    // Checked before signing in: after a logout, a late link must not create
    // a new identity either.
    _checkHeld(accountSid);
    await ensureSignedIn();
    try {
      await _callLinkFunction(accountSid, authToken);
    } on FirebaseAuthException catch (e) {
      if (!_recoverableIdentityErrors.contains(e.code)) rethrow;
      // The anon account was deleted/disabled (most likely the 30-day
      // auto-cleanup). Recreate it and link once more — transparent to the user.
      debugPrint('Anon identity invalid (${e.code}); recreating and re-linking.');
      await _recreateAndRelinkAll(first: accountSid);
    }
  }

  /// Replaces a dead anonymous identity with a fresh one and links every known
  /// account to it, [first] first: that one's failure is the caller's; the
  /// others re-link on their own next access if they fail here.
  Future<void> _recreateAndRelinkAll({required String first}) async {
    await _auth.signOut();
    await _auth.signInAnonymously();
    await _callLinkFunction(first, _tokens[first]!);
    for (final entry in _tokens.entries.toList()) {
      if (entry.key == first) continue;
      try {
        await _callLinkFunction(entry.key, entry.value);
      } catch (e) {
        debugPrint('Could not re-link ${entry.key} after recreating the identity: $e');
      }
    }
  }

  void _checkHeld(String accountSid) {
    if (!_holds(accountSid)) {
      _tokens.remove(accountSid);
      throw StateError('$accountSid is no longer signed in on this device');
    }
  }

  Future<void> _callLinkFunction(String accountSid, String authToken) async {
    _checkHeld(accountSid);
    await _functions.httpsCallable('twilioLinkAccount').call({
      'accountSid': accountSid,
      'authToken': authToken,
    });
    // Force-refresh so the freshly-set claim is present in the cached token that
    // RTDB will use. Throws (recoverably) if the identity was deleted.
    await _auth.currentUser!.getIdToken(true);
  }

  /// Guarantees the current token carries [accountSid]'s claim, (re-)linking —
  /// and re-signing-in if the anon account was auto-deleted — when it doesn't.
  /// Callers await this before reading or writing account-scoped RTDB nodes.
  ///
  /// [authToken] may be omitted once [link] has been called for [accountSid]
  /// this session (the remembered token is reused); it is required otherwise.
  Future<void> ensureLinked(String accountSid, [String? authToken]) async {
    final token = authToken ?? _tokens[accountSid];
    if (token == null) {
      throw StateError('ensureLinked called before $accountSid was linked');
    }
    // Ride out an in-flight link for this account before inspecting the token.
    final inFlight = _linksInFlight[accountSid];
    if (inFlight != null) await inFlight;
    if (await _hasClaim(accountSid)) {
      _tokens[accountSid] = token;
      return;
    }
    await link(accountSid, token);
  }

  /// Whether the *current, cached* token already asserts [accountSid]. Reads the
  /// token without forcing a network refresh, so the common already-linked path
  /// stays cheap; a still-valid cached token for a since-deleted account is
  /// honored by Firebase until it expires, at which point a refresh fails and
  /// the next [ensureLinked] recovers.
  Future<bool> _hasClaim(String accountSid) async {
    final user = _auth.currentUser;
    if (user == null) return false;
    try {
      final result = await user.getIdTokenResult();
      return claimsInclude(result.claims, accountSid);
    } catch (e) {
      debugPrint('Could not read ID token claims: $e');
      return false;
    }
  }

  /// Whether [claims] link [accountSid]: listed in `accountSids`, or — for an
  /// identity linked by a backend that predates multi-account support — the
  /// single `accountSid`.
  @visibleForTesting
  static bool claimsInclude(Map<String, dynamic>? claims, String accountSid) {
    final linked = claims?['accountSids'];
    if (linked is String && linked.contains('|$accountSid|')) return true;
    return claims?['accountSid'] == accountSid;
  }

  /// Takes this device off [accountSid]'s line (twilioUnregisterDevice deletes
  /// its device record), so the line stops ringing it and pushing it messages —
  /// call before dropping the identity, whose record it is (see
  /// AccountRemoval, which retries a failure). Bounded; returns whether this
  /// device is off the line.
  Future<bool> unregisterDevice(String accountSid) async {
    // Without an identity there is no record left that is ours to delete.
    if (_auth.currentUser == null) return true;
    try {
      await _functions
          .httpsCallable('twilioUnregisterDevice')
          .call({'accountSid': accountSid})
          .timeout(const Duration(seconds: 10));
      return true;
    } catch (e) {
      debugPrint('Error unregistering device from $accountSid: $e');
      return false;
    }
  }

  /// When the user removes [accountSid] from the app while keeping others:
  /// takes it off this identity's claims (twilioUnlinkAccount) and forgets its
  /// creds. Best-effort: if this fails the claim just lingers on an identity
  /// that no longer uses it, and the backend drops it once more accounts are
  /// linked than it keeps.
  Future<void> unlink(String accountSid) async {
    _tokens.remove(accountSid);
    try {
      await _serialized(() async {
        if (_auth.currentUser == null) return;
        await _functions
            .httpsCallable('twilioUnlinkAccount')
            .call({'accountSid': accountSid})
            .timeout(const Duration(seconds: 10));
        await _auth.currentUser?.getIdToken(true);
      });
    } catch (e) {
      debugPrint('Error unlinking $accountSid: $e');
    }
  }

  /// When the last account is removed: drop the identity so its claims can't
  /// be reused by the next user, and forget the remembered creds.
  Future<void> signOut() async {
    _tokens.clear();
    _linksInFlight.clear();
    try {
      await _serialized(() => _auth.signOut());
    } catch (e) {
      debugPrint('Error signing out anonymous identity: $e');
    }
  }
}
