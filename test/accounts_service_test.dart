import 'dart:async';

import 'package:dialcrest/services/account_removal.dart';
import 'package:dialcrest/services/accounts_service.dart';
import 'package:dialcrest/services/storage_service.dart';
import 'package:dialcrest/widgets/sign_out_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StorageService storage;
  late FakeAuth auth;
  late AccountsService accounts;
  late Map<String, FakeTwilioService> services;
  Future<bool> Function()? onRetire;

  setUp(() async {
    onRetire = null;
    services = {};
    SharedPreferences.setMockInitialValues({});
    storage = StorageService(secureStorage: FlakySecureStorage());
    await storage.init();
    auth = FakeAuth();
    accounts = AccountsService(
      storageService: storage,
      auth: auth,
      removal: AccountRemoval(storage: storage, auth: auth),
      serviceFactory: (account) =>
          services[account.sid] = FakeTwilioService(account.sid, onRetire: () async => await onRetire?.call() ?? true),
    );
    await accounts.addAccount(sid(1), 'tok1');
    await accounts.addAccount(sid(2), 'tok2');
  });

  test('stops an account\'s registrations before taking the device off its line', () async {
    onRetire = () async {
      auth.log.add('retired');
      return true;
    };
    await accounts.removeAccount(sid(2));
    expect(auth.log, ['retired', 'unregister ${sid(2)}', 'unlink ${sid(2)}']);
    expect(services[sid(2)]!.disposed, isTrue);
    expect(accounts.active!.accountSid, sid(1));
  });

  test('is signing out until every account is gone', () async {
    final states = <bool>[];
    accounts.addListener(() => states.add(accounts.signingOut));
    await accounts.removeAllAccounts();
    expect(states.first, isTrue);
    expect(states.last, isFalse);
    expect(accounts.services, isEmpty);
  });

  test('can finish signing out after the screen that owned it is gone', () async {
    final retired = Completer<bool>();
    onRetire = () => retired.future;
    final removing = accounts.removeAllAccounts();
    accounts.dispose();
    retired.complete(true);
    await removing;
    expect(storage.hasCredentials(), isFalse);
  });

  group('missed-call tap', () {
    test('finds the account in the called Voice identity', () {
      expect(accounts.accountForIdentity('client:${sid(1)}_uid-1')?.accountSid, sid(1));
      expect(accounts.accountForIdentity('${sid(2)}_uid-1')?.accountSid, sid(2));
    });

    test('knows no account for anything else', () {
      expect(accounts.accountForIdentity(null), isNull);
      expect(accounts.accountForIdentity('+3247000000'), isNull);
      expect(accounts.accountForIdentity('client:${sid(9)}_uid-1'), isNull);
    });
  });

  group('SignOutGate', () {
    Future<int Function()> pump(WidgetTester tester) async {
      var signedOut = 0;
      await tester.pumpWidget(MaterialApp(
        home: SignOutGate(accounts: accounts, onSignedOut: () => signedOut++, child: const Text('home')),
      ));
      return () => signedOut;
    }

    testWidgets('blocks the app while signing out, then leaves exactly once', (tester) async {
      final retired = Completer<bool>();
      onRetire = () => retired.future;
      final signedOut = await pump(tester);
      unawaited(accounts.removeAllAccounts());
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(signedOut(), 0);
      retired.complete(true);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
      expect(signedOut(), 1);
    });

    testWidgets('stays when an account is left', (tester) async {
      final signedOut = await pump(tester);
      await tester.runAsync(() => accounts.removeAccount(sid(1)));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(signedOut(), 0);
    });
  });
}
