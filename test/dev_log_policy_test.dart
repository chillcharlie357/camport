import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('devLog is only referenced directly inside an assert', () {
    final violations = <String>[];
    var calls = 0;
    for (final entity in Directory('lib').listSync(recursive: true)) {
      if (entity is! File ||
          !entity.path.endsWith('.dart') ||
          entity.path.endsWith('dev_log.dart')) {
        continue;
      }
      final source = entity.readAsStringSync();
      for (final match in RegExp(r'\bdevLog\s*\(').allMatches(source)) {
        calls++;
        final before = source.substring(0, match.start).trimRight();
        if (!before.endsWith('assert(')) {
          final line = '\n'.allMatches(source.substring(0, match.start)).length;
          violations.add('${entity.path}:${line + 1}');
        }
      }
    }
    expect(calls, greaterThan(0));
    expect(
      violations,
      isEmpty,
      reason:
          'Call devLog only as assert(devLog(...)) so release builds strip it.',
    );
  });
}
