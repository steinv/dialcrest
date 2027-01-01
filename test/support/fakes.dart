import 'package:dialcrest/services/account_auth_service.dart';
import 'package:dialcrest/services/twilio_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

String sid(int n) => 'AC${n.toRadixString(16).padLeft(32, '0')}';

/// Secure storage whose reads and writes can be made to fail, like a keychain
/// on a locked phone.
class FlakySecureStorage extends Fake implements FlutterSecureStorage {
  FlakySecureStorage([Map<String, String>? values]) : values = {...?values};

  final Map<String, String> values;

  /// How many of the next reads throw.
  int failingReads = 0;
  bool failWrites = false;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final key = invocation.namedArguments[#key] as String?;
    switch (invocation.memberName) {
      case #read:
        if (failingReads > 0) {
          failingReads--;
          return Future<String?>.error(Exception('keychain locked'));
        }
        return Future<String?>.value(values[key]);
      case #write:
        if (failWrites) return Future<void>.error(Exception('keychain locked'));
        values[key!] = invocation.namedArguments[#value] as String;
        return Future<void>.value();
      case #delete:
        values.remove(key);
        return Future<void>.value();
    }
    return super.noSuchMethod(invocation);
  }
}

/// Records what is asked of the identity; [online] decides whether taking the
/// device off a line succeeds.
class FakeAuth extends Fake implements AccountAuthService {
  bool online = true;
  final List<String> log = [];

  @override
  Future<bool> unregisterDevice(String accountSid) async {
    log.add('unregister $accountSid');
    return online;
  }

  @override
  Future<void> unlink(String accountSid) async => log.add('unlink $accountSid');

  @override
  Future<void> signOut() async => log.add('signOut');

  @override
  Future<void> ensureLinked(String accountSid, [String? authToken]) async {}
}

class FakeTwilioService extends Fake implements TwilioService {
  FakeTwilioService(this.accountSid, {this.onRetire});

  @override
  final String accountSid;

  final Future<bool> Function()? onRetire;
  bool disposed = false;

  @override
  Future<bool> retire() async => await onRetire?.call() ?? true;

  @override
  Future<String?> fetchAccountName() async => null;

  @override
  void dispose() => disposed = true;
}
