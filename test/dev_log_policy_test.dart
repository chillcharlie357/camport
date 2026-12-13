import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:camport/data/dev_log.dart';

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

  test('debugPrint is confined to the diagnostic sink', () {
    final violations = [
      for (final entity in Directory('lib').listSync(recursive: true))
        if (entity is File &&
            entity.path.endsWith('.dart') &&
            !entity.path.endsWith('dev_log.dart') &&
            entity.readAsStringSync().contains('debugPrint('))
          entity.path,
    ];
    expect(violations, isEmpty);
  });

  test('raw event records are confined to the diagnostic implementation', () {
    final violations = [
      for (final entity in Directory('lib').listSync(recursive: true))
        if (entity is File &&
            entity.path.endsWith('.dart') &&
            !entity.path.endsWith(
              'data/diagnostics/diagnostic_contract.dart',
            ) &&
            entity.readAsStringSync().contains(DiagnosticEvent.prefix))
          entity.path,
    ];
    expect(violations, isEmpty);
  });

  test('event and field catalogs exactly match the checked-in schema', () {
    final schema = jsonDecode(
      File('docs/observability/log-schema.json').readAsStringSync(),
    ) as Map<String, Object?>;
    expect((schema['events']! as List<Object?>).toSet(), DiagnosticEvents.all);
    expect(
      (schema['fields']! as List<Object?>).toSet(),
      DiagnosticFieldNames.all,
    );
    expect(schema['prefix'], DiagnosticEvent.prefix);
    expect(schema['max_record_bytes'], DiagnosticEvent.maxRecordBytes);
    expect(
      (schema['levels']! as List<Object?>).toSet(),
      DiagnosticLogLevel.values.map((value) => value.name).toSet(),
    );
    expect(
      (schema['statuses']! as List<Object?>).toSet(),
      DiagnosticStatus.values.map((value) => value.name).toSet(),
    );
  });
}
