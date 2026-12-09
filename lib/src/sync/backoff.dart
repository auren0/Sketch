import 'dart:math' as math;

import 'sync_models.dart';

typedef SleepFn = Future<void> Function(Duration duration);

/// Runs [action], retrying [SyncRetryableException] with exponential backoff
/// and jitter (1s, 2s, 4s ... capped at 60s). Other errors propagate at once.
Future<T> withBackoff<T>(
  Future<T> Function() action, {
  int maxAttempts = 5,
  SleepFn? sleep,
  math.Random? random,
  Duration baseDelay = const Duration(seconds: 1),
  Duration maxDelay = const Duration(seconds: 60),
}) async {
  final wait = sleep ?? (d) => Future<void>.delayed(d);
  final rnd = random ?? math.Random();
  var attempt = 0;
  while (true) {
    try {
      return await action();
    } on SyncRetryableException {
      attempt++;
      if (attempt >= maxAttempts) rethrow;
      final exp = baseDelay.inMilliseconds * math.pow(2, attempt - 1);
      final capped = math.min(
        exp.toDouble(),
        maxDelay.inMilliseconds.toDouble(),
      );
      final jitter = 0.5 + rnd.nextDouble() * 0.5;
      await wait(Duration(milliseconds: (capped * jitter).round()));
    }
  }
}
