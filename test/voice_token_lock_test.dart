import 'dart:async';

import 'package:dialcrest/services/voice_token_lock.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:twilio_voice/_internal/platform_interface/twilio_call_platform_interface.dart';
import 'package:twilio_voice/twilio_voice.dart';

/// Like the plugin: one global access token, which a call reads when it
/// starts — on iOS only after place() has already returned.
class FakeVoice extends Fake implements TwilioVoicePlatform {
  final events = StreamController<CallEvent>.broadcast(sync: true);
  String? token;
  Future<void> Function()? onSetTokens;
  late final FakeCall fakeCall = FakeCall(this);

  @override
  TwilioCallPlatform get call => fakeCall;

  @override
  Stream<CallEvent> get callEventsListener => events.stream;

  @override
  Future<bool?> setTokens({required String accessToken, String? deviceToken}) async {
    token = accessToken;
    await onSetTokens?.call();
    return true;
  }
}

class FakeCall extends Fake implements TwilioCallPlatform {
  FakeCall(this.voice);
  final FakeVoice voice;
  String? tokenAtPlace;
  bool throws = false;

  @override
  Future<bool?> place({required String from, required String to, Map<String, dynamic>? extraOptions}) async {
    await Future<void>.delayed(Duration.zero);
    if (throws) throw Exception('no call');
    tokenAtPlace = voice.token;
    return true;
  }
}

void main() {
  late FakeVoice voice;
  setUp(() => voice = FakeVoice());

  VoiceTokenLock lock({bool ios = false, Duration timeout = const Duration(seconds: 5)}) => VoiceTokenLock(
        platform: () => voice,
        callReadsTokenLate: ios,
        timeout: timeout,
      );

  Future<bool?> placeA(VoiceTokenLock l) =>
      l.place(accessToken: 'A', deviceToken: 'd', from: '+1', to: '+2');

  test('another account registering meanwhile cannot swap the call\'s token', () async {
    final l = lock();
    final placed = placeA(l);
    final registered = l.register(accessToken: 'B', deviceToken: 'd');
    expect(await placed, isTrue);
    await registered;
    expect(voice.fakeCall.tokenAtPlace, 'A');
    expect(voice.token, 'B');
  });

  test('on iOS the token stays until the call has started', () async {
    final l = lock(ios: true);
    await placeA(l);
    final registered = l.register(accessToken: 'B', deviceToken: 'd');
    voice.events.add(CallEvent.log);
    await pumpEventQueue();
    expect(voice.token, 'A');
    voice.events.add(CallEvent.ringing);
    await registered;
    expect(voice.token, 'B');
  });

  test('a call that never starts does not block registering forever', () async {
    final l = lock(ios: true, timeout: const Duration(milliseconds: 20));
    await placeA(l);
    await l.register(accessToken: 'B', deviceToken: 'd');
    expect(voice.token, 'B');
  });

  test('a plugin that never answers does not block calling', () async {
    final l = lock(timeout: const Duration(milliseconds: 20));
    voice.onSetTokens = () => Completer<void>().future;
    await expectLater(l.register(accessToken: 'B', deviceToken: 'd'), throwsA(isA<TimeoutException>()));
    voice.onSetTokens = null;
    expect(await placeA(l), isTrue);
    expect(voice.fakeCall.tokenAtPlace, 'A');
  });

  test('a failed call frees the token at once, and reports the failure', () async {
    final l = lock(ios: true);
    voice.fakeCall.throws = true;
    await expectLater(placeA(l), throwsException);
    await l.register(accessToken: 'B', deviceToken: 'd');
    expect(voice.token, 'B');
  });
}
