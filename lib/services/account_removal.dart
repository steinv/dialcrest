import 'package:flutter/foundation.dart';

import 'account_auth_service.dart';
import 'storage_service.dart';

/// Signs accounts out of this device. Taking the device off a line needs the
/// backend; when that fails (offline) the account goes anyway, and the
/// unregistration is remembered and tried again at the next launch or resume
/// — until then the line keeps ringing and pushing its messages here.
class AccountRemoval {
  AccountRemoval({required StorageService storage, AccountAuthService? auth})
      : _storage = storage,
        _auth = auth ?? AccountAuthService.instance;

  final StorageService _storage;
  final AccountAuthService _auth;

  Future<void> _queue = Future.value();

  /// Completes once no removal or retry is running. Await it before signing
  /// in, or a retry still under way could take the new sign-in off its line.
  Future<void> get settled => _queue;

  Future<void> _serialized(Future<void> Function() job) {
    final result = _queue.then((_) => job());
    _queue = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// Signs [accountSids] out. [retire] stops an account's own registrations
  /// first; it returns false when one may still land afterwards. Every account
  /// is dealt with before a failure to erase credentials is thrown.
  Future<void> signOut(List<String> accountSids, {Future<bool> Function(String accountSid)? retire}) =>
      _serialized(() async {
        for (final sid in accountSids) {
          await _storage.addPendingUnregistration(sid);
        }
        await Future.wait(accountSids.map((sid) async {
          final retired = await retire?.call(sid) ?? true;
          final unregistered = await _auth.unregisterDevice(sid);
          if (retired && unregistered) await _storage.removePendingUnregistration(sid);
        }));
        Object? failure;
        for (final sid in accountSids) {
          try {
            await _storage.removeAccount(sid);
          } catch (e) {
            failure ??= e;
          }
        }
        await _dropAccess(accountSids);
        if (failure != null) throw failure;
      });

  /// Signs out accounts whose credentials Twilio rejected at startup. Never
  /// throws: the app must start whatever happens here.
  Future<void> signOutRejected(List<String> accountSids) async {
    if (accountSids.isEmpty) return;
    try {
      await signOut(accountSids);
    } catch (e) {
      debugPrint('Error signing out rejected accounts: $e');
    }
  }

  /// Tries the unregistrations that failed earlier again.
  Future<void> retryPending() => _serialized(() async {
        // Without the accounts there is no telling whether the identity is
        // still in use, so _dropAccess could drop one that is.
        if (_storage.accountsUnreadable) return;
        final pending = _storage.pendingUnregistrations;
        final done = <String>[];
        for (final sid in pending) {
          // Still signed in: the app was closed halfway through the sign-out.
          // Its service registers at launch, so taking it off the line now
          // would leave an account that looks fine but no longer rings.
          if (_storage.account(sid) != null) {
            await _storage.removePendingUnregistration(sid);
            continue;
          }
          if (!await _auth.unregisterDevice(sid)) continue;
          await _storage.removePendingUnregistration(sid);
          done.add(sid);
        }
        if (done.isNotEmpty) await _dropAccess(done);
      });

  /// Drops the accounts' claims, or the whole identity once nothing uses it.
  /// It is kept while an unregistration is pending: a device record can only
  /// be deleted by the identity it belongs to.
  Future<void> _dropAccess(List<String> accountSids) async {
    if (!_storage.hasCredentials() && _storage.pendingUnregistrations.isEmpty) {
      await _auth.signOut();
      return;
    }
    for (final sid in accountSids) {
      await _auth.unlink(sid);
    }
  }
}
