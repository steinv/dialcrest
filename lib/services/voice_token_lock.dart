import 'dart:async';
import 'dart:io';

import 'package:twilio_voice/twilio_voice.dart';

/// Guards twilio_voice's single, app-wide access token. Every account
/// registers with its own token and a call uses whichever was set last, so
/// without this an account registering while another one dials could make the
/// call go out on the wrong Twilio account.
class VoiceTokenLock {
  VoiceTokenLock({
    TwilioVoicePlatform Function()? platform,
    bool? callReadsTokenLate,
    this.timeout = const Duration(seconds: 15),
  })  : _platform = platform ?? (() => TwilioVoicePlatform.instance),
        _callReadsTokenLate = callReadsTokenLate ?? Platform.isIOS;

  static final VoiceTokenLock instance = VoiceTokenLock();

  final TwilioVoicePlatform Function() _platform;

  /// iOS: the plugin reads the token when CallKit starts the call, after
  /// place() has already returned. Android passes it along right away.
  final bool _callReadsTokenLate;

  /// The plugin doesn't answer every call in every state; nothing may hold the
  /// token longer than this.
  final Duration timeout;

  Future<void> _tail = Future.value();

  Future<T> _locked<T>(Future<T> Function(void Function(Future<void>) hold) job) {
    Future<void>? held;
    final result = _tail.then((_) => job((until) => held = until));
    _tail = result.then<void>((_) => held, onError: (_) {});
    return result;
  }

  /// Registers this device for calls with [accessToken]'s account.
  Future<void> register({required String accessToken, String? deviceToken}) =>
      _locked((_) => _setTokens(accessToken, deviceToken));

  /// Places a call on [accessToken]'s account.
  Future<bool?> place({
    required String accessToken,
    String? deviceToken,
    required String from,
    required String to,
  }) =>
      _locked((hold) async {
        await _setTokens(accessToken, deviceToken);
        // Listen first: the call can start before place() returns.
        final started = _callReadsTokenLate ? _callStarted() : null;
        final placed = await _platform().call.place(from: from, to: to);
        if (started != null && placed != false) hold(started);
        return placed;
      });

  Future<void> _setTokens(String accessToken, String? deviceToken) =>
      _platform().setTokens(accessToken: accessToken, deviceToken: deviceToken).timeout(timeout);

  /// Completes on the first event that can only follow the token being read.
  Future<void> _callStarted() {
    final done = Completer<void>();
    final subscription = _platform().callEventsListener.listen((event) {
      switch (event) {
        case CallEvent.ringing:
        case CallEvent.connected:
        case CallEvent.reconnected:
        case CallEvent.callEnded:
        case CallEvent.declined:
          if (!done.isCompleted) done.complete();
        default:
      }
    }, onError: (_) {});
    return done.future
        .timeout(timeout, onTimeout: () {})
        .whenComplete(() => unawaited(subscription.cancel()));
  }
}
