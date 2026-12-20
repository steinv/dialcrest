import 'dart:convert';

import 'package:dialcrest/models/call.dart';
import 'package:dialcrest/models/twilio_account.dart';
import 'package:dialcrest/services/account_auth_service.dart';
import 'package:dialcrest/services/storage_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

String sid(int n) => 'AC${n.toRadixString(16).padLeft(32, '0')}';

PhoneCall call(String id) => PhoneCall(
      id: id,
      phoneNumber: '+3210000000',
      timestamp: DateTime.fromMillisecondsSinceEpoch(1000),
      isIncoming: true,
    );

Future<StorageService> storage({
  Map<String, String> secure = const {},
  Map<String, Object> prefs = const {},
}) async {
  FlutterSecureStorage.setMockInitialValues(Map.of(secure));
  SharedPreferences.setMockInitialValues(Map.of(prefs));
  final service = StorageService();
  await service.init();
  return service;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('migration from a single account', () {
    test('moves the legacy credentials into the account list', () async {
      final service = await storage(secure: {
        'twilio_account_sid': sid(1),
        'twilio_auth_token': 'tok1',
      });
      expect(service.accounts.map((a) => a.sid), [sid(1)]);
      expect(service.primaryAccount!.authToken, 'tok1');
      const secure = FlutterSecureStorage();
      expect(await secure.read(key: 'twilio_account_sid'), isNull);
      expect(await secure.read(key: 'twilio_accounts'), contains(sid(1)));
    });

    test('gives the global history caches to that account', () async {
      final service = await storage(
        secure: {'twilio_account_sid': sid(1), 'twilio_auth_token': 'tok1'},
        prefs: {'calls': [jsonEncode(call('c1').toJson())]},
      );
      expect(service.callsFor(sid(1)).map((c) => c.id), ['c1']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('calls'), isNull);
    });

    test('starts with no account when nothing was stored', () async {
      final service = await storage();
      expect(service.hasCredentials(), isFalse);
      expect(service.primaryAccount, isNull);
    });
  });

  group('several accounts', () {
    test('adds accounts in order, and updates a token in place', () async {
      final service = await storage();
      await service.addAccount(sid(1), 'tok1');
      await service.addAccount(sid(2), 'tok2');
      await service.addAccount(sid(1), 'tok1b');
      expect(service.accounts.map((a) => a.sid), [sid(1), sid(2)]);
      expect(service.account(sid(1))!.authToken, 'tok1b');
    });

    test('refuses more than the backend links', () async {
      final service = await storage();
      for (var n = 1; n <= TwilioAccount.maxAccounts; n++) {
        await service.addAccount(sid(n), 'tok');
      }
      expect(() => service.addAccount(sid(99), 'tok'), throwsA(isA<TooManyAccountsException>()));
    });

    test('keeps each account\'s history apart', () async {
      final service = await storage();
      await service.addAccount(sid(1), 'tok1');
      await service.addAccount(sid(2), 'tok2');
      await service.addCall(sid(1), call('a'));
      await service.addCall(sid(2), call('b'));
      expect(service.callsFor(sid(1)).map((c) => c.id), ['a']);
      expect(service.callsFor(sid(2)).map((c) => c.id), ['b']);
    });

    test('removing an account forgets its history and keeps the others', () async {
      final service = await storage();
      await service.addAccount(sid(1), 'tok1');
      await service.addAccount(sid(2), 'tok2');
      await service.addCall(sid(1), call('a'));
      await service.removeAccount(sid(1));
      expect(service.accounts.map((a) => a.sid), [sid(2)]);
      expect(service.primaryAccount!.sid, sid(2));
      expect(service.callsFor(sid(1)), isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('calls_${sid(1)}'), isNull);
    });

    test('ignores history for an account no longer signed in', () async {
      final service = await storage();
      await service.addCall(sid(1), call('late'));
      expect(service.callsFor(sid(1)), isEmpty);
    });

    test('reloads every account and its history', () async {
      final first = await storage();
      await first.addAccount(sid(1), 'tok1');
      await first.addAccount(sid(2), 'tok2');
      await first.addCall(sid(2), call('b'));
      final prefs = await SharedPreferences.getInstance();
      final secure = await const FlutterSecureStorage().readAll();

      final reloaded = await storage(
        secure: secure,
        prefs: {for (final key in prefs.getKeys()) key: prefs.get(key)!},
      );
      expect(reloaded.accounts.map((a) => a.sid), [sid(1), sid(2)]);
      expect(reloaded.callsFor(sid(2)).map((c) => c.id), ['b']);
    });
  });

  group('account names and the shown account', () {
    test('keeps a fetched name across a token update and a reload', () async {
      final service = await storage();
      await service.addAccount(sid(1), 'tok1');
      await service.setAccountName(sid(1), 'Office');
      await service.addAccount(sid(1), 'tok1b');
      expect(service.account(sid(1))!.name, 'Office');

      final secure = await const FlutterSecureStorage().readAll();
      final reloaded = await storage(secure: secure);
      expect(reloaded.account(sid(1))!.displayName, 'Office');
      expect(reloaded.account(sid(1))!.authToken, 'tok1b');
    });

    test('shows the end of the SID while no name is known', () {
      expect(TwilioAccount(sid: sid(0x1234), authToken: 't').displayName, 'AC…1234');
      expect(TwilioAccount(sid: sid(1), authToken: 't', name: '  ').displayName, 'AC…0001');
    });

    test('remembers the shown account', () async {
      final service = await storage();
      await service.addAccount(sid(1), 'tok1');
      await service.addAccount(sid(2), 'tok2');
      await service.setActiveAccountSid(sid(2));
      expect(service.activeAccountSid, sid(2));
    });
  });

  group('AccountAuthService.claimsInclude', () {
    test('finds an account in accountSids', () {
      final claims = {'accountSid': sid(2), 'accountSids': '|${sid(1)}|${sid(2)}|'};
      expect(AccountAuthService.claimsInclude(claims, sid(1)), isTrue);
      expect(AccountAuthService.claimsInclude(claims, sid(3)), isFalse);
    });

    test('accepts the single claim of a backend from before several accounts', () {
      expect(AccountAuthService.claimsInclude({'accountSid': sid(1)}, sid(1)), isTrue);
    });

    test('does not match part of a SID', () {
      final claims = {'accountSids': '|${sid(1)}|'};
      expect(AccountAuthService.claimsInclude(claims, sid(1).substring(0, 20)), isFalse);
      expect(AccountAuthService.claimsInclude(null, sid(1)), isFalse);
    });
  });
}
