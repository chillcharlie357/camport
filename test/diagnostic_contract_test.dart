import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:camport/data/dev_log.dart';

void main() {
  test('encoded events have the required machine-readable envelope', () {
    final event = DiagnosticEvent(
      event: DiagnosticEvents.galleryScanStarted,
      context: const DiagnosticContext(
        operationId: 'op-1',
        sessionId: 'session-1',
        scanId: 'scan-1',
        jobId: 'job-1',
      ),
      fields: const {'page_size': 20, 'newest_first': true},
    );
    final line = event.encode(
      sequence: 7,
      timestamp: DateTime.utc(2026, 12, 13, 12),
      verbose: false,
    );

    expect(line, startsWith(DiagnosticEvent.prefix));
    final record = jsonDecode(
      line.substring(DiagnosticEvent.prefix.length),
    ) as Map<String, Object?>;
    expect(record, containsPair('v', 1));
    expect(record, containsPair('seq', 7));
    expect(record, containsPair('ts', '2026-12-13T12:00:00.000Z'));
    expect(record, containsPair('level', 'info'));
    expect(record, containsPair('event', 'gallery.scan.started'));
    expect(record, containsPair('status', 'ok'));
    expect(record, containsPair('op_id', 'op-1'));
    expect(record, containsPair('session_id', 'session-1'));
    expect(record, containsPair('scan_id', 'scan-1'));
    expect(record, containsPair('job_id', 'job-1'));
    expect(record['fields'], containsPair('page_size', 20));
  });

  test('oversized events are clipped below the record limit', () {
    final event = DiagnosticEvent(
      event: DiagnosticEvents.ptpStorageListLoaded,
      fields: {
        'storage_ids': [
          for (var index = 0; index < 200; index++)
            'storage-$index-${'x' * 300}',
        ],
      },
    );
    final line = event.encode(
      sequence: 1,
      timestamp: DateTime.utc(2026),
      verbose: true,
    );

    expect(utf8.encode(line).length, lessThanOrEqualTo(16 * 1024));
    final record = jsonDecode(
      line.substring(DiagnosticEvent.prefix.length),
    ) as Map<String, Object?>;
    expect(record, containsPair('truncated', true));
    expect(record['event'], DiagnosticEvents.ptpStorageListLoaded);
    expect(record, contains('level'));
    expect(record, contains('status'));
  });

  test('credentials, URLs, QR payloads, IPs and paths are redacted', () {
    expect(
      DiagnosticRedactor.text('password=hunter2 token: abc123'),
      isNot(contains('hunter2')),
    );
    expect(
      DiagnosticRedactor.text('password=hunter2 token: abc123'),
      isNot(contains('abc123')),
    );
    expect(
      DiagnosticRedactor.text('https://camera.example/secret?token=abc'),
      '[url]',
    );
    expect(
      DiagnosticRedactor.text('failed to parse W1:S:abcd:C:ZV-E10:P:secret:'),
      'failed to parse [qr]',
    );
    expect(
      DiagnosticRedactor.text('camera at 192.168.122.1'),
      'camera at 192.168.*.*',
    );
    expect(
      DiagnosticRedactor.text('/Users/heleyang/Pictures/DSC_0001.JPG'),
      '[path]',
    );
    expect(
      DiagnosticRedactor.text(r'C:\Users\heleyang\Pictures\DSC_0001.JPG'),
      '[path]',
    );
    expect(DiagnosticRedactor.host('192.168.122.1'), '192.168.*.*');
  });

  test('error messages and stacks are emitted only in verbose mode', () {
    final event = DiagnosticEvent(
      event: DiagnosticEvents.connectionFailed,
      status: DiagnosticStatus.error,
      level: DiagnosticLogLevel.error,
      error: DiagnosticError.from(
        StateError('password=secret failed at https://camera.example'),
        StackTrace.current,
        stage: 'test',
      ),
    );
    final concise =
        event.toJson(
              sequence: 1,
              timestamp: DateTime.utc(2026),
              verbose: false,
            )['error']
            as Map<String, Object?>;
    final verbose =
        event.toJson(
              sequence: 1,
              timestamp: DateTime.utc(2026),
              verbose: true,
            )['error']
            as Map<String, Object?>;

    expect(concise, isNot(contains('message')));
    expect(concise, isNot(contains('stack')));
    expect(verbose, contains('message'));
    expect(verbose, contains('stack'));
    expect(jsonEncode(concise), isNot(contains('secret')));
    expect(jsonEncode(verbose), isNot(contains('secret')));
    expect(jsonEncode(verbose), isNot(contains('camera.example')));
  });
}
