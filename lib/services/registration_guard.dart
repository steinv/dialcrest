import 'dart:async';

/// Keeps an account's registrations from landing after the account was
/// removed: each one (re)creates the device's record on the backend, which
/// would put this phone back on a line it just left.
class RegistrationGuard {
  final Set<Future<void>> _running = {};
  bool _closed = false;

  bool get isClosed => _closed;

  /// Runs [registration], unless the guard is closed.
  Future<void> run(Future<void> Function() registration) async {
    if (_closed) return;
    final future = registration();
    final settled = future.then<void>((_) {}, onError: (_) {});
    _running.add(settled);
    unawaited(settled.whenComplete(() => _running.remove(settled)));
    await future;
  }

  /// Refuses further registrations and waits for the running ones. Returns
  /// false if one is still running after [timeout], so it may yet land.
  Future<bool> close({Duration timeout = const Duration(seconds: 10)}) async {
    _closed = true;
    if (_running.isEmpty) return true;
    return Future.wait(_running.toList()).then((_) => true).timeout(timeout, onTimeout: () => false);
  }
}
