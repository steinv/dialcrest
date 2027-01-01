import 'package:dialcrest/services/account_removal.dart';
import 'package:dialcrest/services/storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FlakySecureStorage secure;
  late StorageService storage;
  late FakeAuth auth;
  late AccountRemoval removal;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    secure = FlakySecureStorage();
    storage = StorageService(secureStorage: secure);
    await storage.init();
    await storage.addAccount(sid(1), 'tok1');
    await storage.addAccount(sid(2), 'tok2');
    auth = FakeAuth();
    removal = AccountRemoval(storage: storage, auth: auth);
  });

  test('takes the device off the line, then drops the account\'s claim', () async {
    await removal.signOut([sid(1)]);
    expect(auth.log, ['unregister ${sid(1)}', 'unlink ${sid(1)}']);
    expect(storage.accounts.map((a) => a.sid), [sid(2)]);
    expect(storage.pendingUnregistrations, isEmpty);
  });

  test('drops the identity with the last account', () async {
    await removal.signOut([sid(1), sid(2)]);
    expect(auth.log.last, 'signOut');
    expect(storage.hasCredentials(), isFalse);
  });

  test('offline, remembers to take the device off the line and does so later', () async {
    auth.online = false;
    await removal.signOut([sid(1)]);
    expect(storage.account(sid(1)), isNull);
    expect(storage.pendingUnregistrations, [sid(1)]);

    auth.online = true;
    auth.log.clear();
    await removal.retryPending();
    expect(auth.log, contains('unregister ${sid(1)}'));
    expect(storage.pendingUnregistrations, isEmpty);
  });

  test('keeps the identity while a retry needs it: the device record is its own', () async {
    auth.online = false;
    await removal.signOut([sid(1), sid(2)]);
    expect(auth.log, isNot(contains('signOut')));

    auth.online = true;
    await removal.retryPending();
    expect(auth.log.last, 'signOut');
  });

  test('retries when a registration may still land after the unregister', () async {
    await removal.signOut([sid(1)], retire: (_) async => false);
    expect(storage.pendingUnregistrations, [sid(1)]);
  });

  test('does not take a re-added account off the line', () async {
    auth.online = false;
    await removal.signOut([sid(1)]);
    await storage.addAccount(sid(1), 'tok1');
    auth.log.clear();
    auth.online = true;
    await removal.retryPending();
    expect(auth.log, isEmpty);
    expect(storage.pendingUnregistrations, isEmpty);
  });

  test('app closed mid sign-out: the account is still signed in, so it stays on the line', () async {
    // What a sign-out leaves behind when it doesn't get to removing the account.
    await storage.addPendingUnregistration(sid(1));
    final relaunched = StorageService(secureStorage: secure);
    await relaunched.init();
    await AccountRemoval(storage: relaunched, auth: auth).retryPending();
    expect(relaunched.account(sid(1)), isNotNull);
    expect(auth.log, isEmpty);
    expect(relaunched.pendingUnregistrations, isEmpty);
  });

  test('waits while the accounts are unreadable: it cannot tell whether the identity is in use', () async {
    auth.online = false;
    await removal.signOut([sid(1)]);
    secure.failingReads = 1;
    final relaunched = StorageService(secureStorage: secure);
    await relaunched.init();
    auth.online = true;
    auth.log.clear();
    final retry = AccountRemoval(storage: relaunched, auth: auth);
    await retry.retryPending();
    expect(auth.log, isEmpty);

    await relaunched.recoverAccounts();
    await retry.retryPending();
    expect(auth.log, ['unregister ${sid(1)}', 'unlink ${sid(1)}']);
  });

  test('a credential store that refuses still finishes the other accounts', () async {
    secure.failWrites = true;
    await expectLater(removal.signOut([sid(1), sid(2)]), throwsException);
    expect(auth.log, containsAll(['unregister ${sid(1)}', 'unregister ${sid(2)}', 'signOut']));
  });

  test('signing out rejected accounts at startup never throws', () async {
    secure.failWrites = true;
    await removal.signOutRejected([sid(1)]);
    expect(storage.account(sid(1)), isNull);
  });
}
