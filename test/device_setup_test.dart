import 'package:dialcrest/services/device_setup.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twilio_voice/twilio_voice.dart';

/// Like the plugin on Android: a second request for a permission that is
/// already being asked for replaces the first, whose Future then never ends.
class FakeVoice extends Fake implements TwilioVoicePlatform {
  final List<String> log = [];
  bool state = false, numbers = false, enabled = false, busy = false;

  Future<bool?> _request(String name, void Function() grant) async {
    if (busy) fail('$name requested while another request was open');
    busy = true;
    log.add(name);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    grant();
    busy = false;
    return true;
  }

  @override
  Future<bool> hasReadPhoneStatePermission() async => state;
  @override
  Future<bool> hasReadPhoneNumbersPermission() async => numbers;
  @override
  Future<bool?> requestReadPhoneStatePermission() => _request('state', () => state = true);
  @override
  Future<bool?> requestReadPhoneNumbersPermission() => _request('numbers', () => numbers = true);
  @override
  Future<bool?> registerPhoneAccount() async {
    log.add('register');
    return true;
  }

  @override
  Future<bool> isPhoneAccountEnabled() async => enabled;
  @override
  Future<bool?> openPhoneAccountSettings() async {
    log.add('settings');
    return true;
  }
}

void main() {
  test('concurrent setups ask for everything once, notifications first', () async {
    final voice = FakeVoice();
    final setup = DeviceSetup(
      platform: () => voice,
      askNotifications: () async => await voice._request('notifications', () {}) ?? false,
    );
    await Future.wait([
      setup.requestNotifications(),
      setup.requestNotifications(),
      setup.runStartup(),
      setup.runStartup(),
      ]);
    expect(voice.log, ['notifications', 'state', 'numbers', 'register', 'settings']);
  });

  test('sets up calling even when asking for notifications fails', () async {
    final voice = FakeVoice()..enabled = true;
    final setup = DeviceSetup(platform: () => voice, askNotifications: () async => throw Exception('busy'));
    await setup.runStartup();
    expect(voice.log, ['state', 'numbers', 'register']);
  });
}
