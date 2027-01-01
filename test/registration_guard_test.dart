import 'dart:async';

import 'package:dialcrest/services/registration_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('closing waits for a registration still running', () async {
    final guard = RegistrationGuard();
    final backend = Completer<void>();
    unawaited(guard.run(() => backend.future));
    var closed = false;
    final closing = guard.close().then((settled) {
      closed = true;
      return settled;
    });
    await pumpEventQueue();
    expect(closed, isFalse);
    backend.complete();
    expect(await closing, isTrue);
  });

  test('nothing registers once closed', () async {
    final guard = RegistrationGuard();
    await guard.close();
    var ran = false;
    await guard.run(() async => ran = true);
    expect(ran, isFalse);
    expect(guard.isClosed, isTrue);
  });

  test('reports a registration that outlasts the wait', () async {
    final guard = RegistrationGuard();
    unawaited(guard.run(() => Completer<void>().future));
    expect(await guard.close(timeout: const Duration(milliseconds: 10)), isFalse);
  });

  test('a failed registration counts as settled', () async {
    final guard = RegistrationGuard();
    final backend = Completer<void>();
    final run = guard.run(() => backend.future);
    final expectation = expectLater(run, throwsException);
    final closing = guard.close();
    backend.completeError(Exception('offline'));
    await expectation;
    expect(await closing, isTrue);
  });
}
