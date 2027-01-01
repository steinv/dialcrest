import 'dart:convert';

import 'package:dialcrest/models/call.dart';
import 'package:dialcrest/models/message.dart';
import 'package:dialcrest/models/twilio_account.dart';
import 'package:dialcrest/services/account_auth_service.dart';
import 'package:dialcrest/services/storage_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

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

  group('when the credentials cannot be read', () {
    late FlakySecureStorage secure;

    Future<StorageService> locked(int failingReads) async {
      SharedPreferences.setMockInitialValues({'calls': [jsonEncode(call('old').toJson())]});
      secure = FlakySecureStorage({
        'twilio_accounts': jsonEncode([
          for (final n in [1, 2, 3]) {'sid': sid(n), 'authToken': 'tok$n'},
        ]),
      })
        ..failingReads = failingReads;
      final service = StorageService(secureStorage: secure);
      await service.init();
      return service;
    }

    test('signing in again keeps the accounts that could not be read', () async {
      final service = await locked(1);
      expect(service.hasCredentials(), isFalse);
      await service.addAccount(sid(1), 'tok1b');
      expect(service.accounts.map((a) => a.sid), [sid(1), sid(2), sid(3)]);
      expect(service.account(sid(1))!.authToken, 'tok1b');
      expect(secure.values['twilio_accounts'], contains(sid(3)));
    });

    test('brings the accounts and their history back once readable', () async {
      final service = await locked(1);
      expect(await service.recoverAccounts(), isTrue);
      expect(service.accounts, hasLength(3));
      expect(service.callsFor(sid(1)).map((c) => c.id), ['old']);
    });

    test('has nothing to recover after a normal start', () async {
      final service = await storage();
      expect(await service.recoverAccounts(), isFalse);
    });

    test('still lets the user sign in when they stay unreadable', () async {
      final service = await locked(100);
      await service.addAccount(sid(1), 'tok1');
      expect(service.accounts.map((a) => a.sid), [sid(1)]);
    });
  });

  group('signed-in accounts for the push handlers', () {
    test('follows accounts being added and removed', () async {
      final service = await storage();
      final prefs = await SharedPreferences.getInstance();
      await service.addAccount(sid(1), 'tok1');
      expect(StorageService.showsPushesFor(prefs, sid(1)), isTrue);
      await service.removeAccount(sid(1));
      expect(StorageService.showsPushesFor(prefs, sid(1)), isFalse);
    });

    test('shows everything until the app has recorded its accounts', () async {
      SharedPreferences.setMockInitialValues({});
      expect(StorageService.showsPushesFor(await SharedPreferences.getInstance(), sid(1)), isTrue);
    });
  });

  test('replacing a message keeps its place and adds nothing new', () async {
    final service = await storage();
    await service.addAccount(sid(1), 'tok1');
    Message message(String id, String text) => Message(
        id: id, phoneNumber: '+32', content: text, timestamp: DateTime(2026), isIncoming: true);
    await service.addMessage(sid(1), message('SM1', 'cut…'));
    await service.addMessage(sid(1), message('SM2', 'later'));
    await service.replaceMessage(sid(1), message('SM1', 'cut no more'));
    await service.replaceMessage(sid(1), message('SM3', 'unknown'));
    expect(service.messagesFor(sid(1)).map((m) => m.content), ['later', 'cut no more']);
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
