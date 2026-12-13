import 'package:flutter/foundation.dart';

/// Emits development-only diagnostics when called inside an `assert`:
///
/// ```dart
/// assert(devLog(() => 'connected to $host:$port'));
/// ```
///
/// Release builds compile asserts out, which removes the call, the closure and
/// its message string from the binary. Debug and profile builds keep the
/// detailed log. Never call this outside an `assert`.
bool devLog(String Function() message) {
  debugPrint(message());
  return true;
}
