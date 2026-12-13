import 'package:flutter/foundation.dart';

import 'diagnostics/diagnostic_contract.dart';

export 'diagnostics/diagnostic_contract.dart';

/// Emits a structured diagnostic event only when called inside an `assert`:
///
/// ```dart
/// assert(devLog(() => DiagnosticEvent(
///   event: DiagnosticEvents.connectionStarted,
///   context: diagnostic,
/// )));
/// ```
///
/// `verboseOnly` events are suppressed unless the debug build was started with
/// `--dart-define=CAMPORT_VERBOSE_LOG=true`. Release builds compile asserts out,
/// which removes the call, the closure and all event strings from the binary.
bool devLog(DiagnosticEvent Function() build, {bool verboseOnly = false}) {
  if (verboseOnly && !DiagnosticConfig.verbose) return true;
  final event = build();
  debugPrint(
    event.encode(
      sequence: DiagnosticEmitter.nextSequence(),
      timestamp: DateTime.now(),
      verbose: DiagnosticConfig.verbose,
    ),
    wrapWidth: null,
  );
  return true;
}

abstract final class DiagnosticConfig {
  static const bool verbose = bool.fromEnvironment('CAMPORT_VERBOSE_LOG');
}

abstract final class DiagnosticEmitter {
  static int _sequence = 0;

  static int nextSequence() => ++_sequence;
}
