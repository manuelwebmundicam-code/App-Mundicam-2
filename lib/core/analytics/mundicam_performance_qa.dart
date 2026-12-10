import 'package:flutter/foundation.dart';

/// Opt-in local QA measurements only. No HTTP, storage or commercial data.
/// Release builds cannot enable this flag.
class MundicamPerformanceQa {
  MundicamPerformanceQa._();
  static const bool enabled = !kReleaseMode && bool.fromEnvironment(
    'MUNDICAM_PERF_QA', defaultValue: false,
  );
  static Stopwatch? start() => enabled ? (Stopwatch()..start()) : null;

  static void finish(Stopwatch? clock, String operation, String outcome) {
    if (clock == null) return;
    try {
      clock.stop();
      debugPrint('MUNDICAM_PERF_QA op=$operation outcome=$outcome '
          'elapsed_ms=${clock.elapsedMilliseconds}');
    } catch (_) {
      // Diagnostic output must never interfere with the operation.
    }
  }

  static void signal(String operation, String outcome) {
    if (!enabled) return;
    try {
      debugPrint('MUNDICAM_PERF_QA op=$operation outcome=$outcome elapsed_ms=0');
    } catch (_) {}
  }
}
