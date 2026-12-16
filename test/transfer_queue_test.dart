import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/import_destination.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/features/import_queue/transfer_queue.dart';

CameraFile source({
  String id = 'one',
  String name = 'DSC.ARW',
  int size = 6,
  String? version,
  DateTime? capturedAt,
  String? directory,
  bool versioned = true,
}) => CameraFile(
  id: id,
  name: name,
  extension: 'ARW',
  format: CameraFileFormat.raw,
  byteLength: size,
  thumbnailKey: versioned ? (version ?? 'version:$id') : null,
  capturedAt: capturedAt ?? DateTime.utc(2026, 11, 10),
  directory: directory,
);

/// Writes real bytes in controlled chunks, resuming from the file's length.
class ControlledAdapter implements CameraAdapter {
  final List<int> bytes = [0, 1, 2, 3, 254, 255];
  final List<int> offsets = [];
  int calls = 0;
  int cancellations = 0;
  bool finish = true;
  Object? failure;
  Object? cancellationFailure;
  int? limit;
  int chunkSize = 2;
  Future<void> Function(String)? beforeWrite;
  final List<StreamController<TransferProgress>> streams = [];

  @override
  Stream<TransferProgress> downloadOriginal(String fileId, String path) {
    calls++;
    late StreamController<TransferProgress> controller;
    var cancelled = false;
    controller = StreamController<TransferProgress>(
      onListen: () async {
        await beforeWrite?.call(path);
        if (cancelled) return;
        final file = File(path);
        final offset = await file.exists() ? await file.length() : 0;
        offsets.add(offset);
        if (failure != null) {
          controller.addError(failure!);
          await controller.close();
          return;
        }
        final end = limit ?? bytes.length;
        for (var cursor = offset; cursor < end;) {
          if (cancelled) return;
          final next = (cursor + chunkSize).clamp(0, end);
          await file.writeAsBytes(
            bytes.sublist(cursor, next),
            mode: FileMode.append,
            flush: true,
          );
          if (cancelled) return;
          cursor = next;
          controller.add(
            TransferProgress(
              bytesTransferred: cursor,
              totalBytes: bytes.length,
            ),
          );
        }
        if (finish) await controller.close();
      },
      onCancel: () async {
        cancelled = true;
        cancellations++;
        if (cancellationFailure != null) throw cancellationFailure!;
      },
    );
    streams.add(controller);
    return controller.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class NamedTestDestination implements ImportDestination {
  NamedTestDestination(this.directory);

  @override
  final Directory directory;
  @override
  String get kind => 'testTarget';
  @override
  String get identity => 'test-target-1';
  @override
  Future<Set<String>> existingNames() =>
      PrivateImportDestination(directory).existingNames();
  @override
  Publication? publishReserved(File partial, TransferJob job) =>
      PrivateImportDestination(directory).publishReserved(partial, job);
  @override
  Future<bool> isPublished(TransferJob job) =>
      PrivateImportDestination(directory).isPublished(job);
  @override
  void releaseReservation(TransferJob job) =>
      PrivateImportDestination(directory).releaseReservation(job);
}

Future<void> until(bool Function() condition) async {
  for (var i = 0; i < 1000; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  fail('Condition did not become true');
}

void main() {
  late Directory root;
  late Directory state;
  late Directory destination;
  late ControlledAdapter adapter;
  final opened = <TransferQueue>[];

  TransferQueue queue({
    Future<void> Function(int)? onStart,
    Future<void> Function()? onStop,
    Future<void> Function(TransferJob)? onProgress,
  }) {
    final result = TransferQueue(
      directory: state,
      resolveAdapter: (job) async => adapter,
      onStart: onStart,
      onStop: onStop,
      onProgress: onProgress,
    );
    opened.add(result);
    return result;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('transfer-queue-');
    state = Directory('${root.path}/state');
    destination = Directory('${root.path}/originals');
    adapter = ControlledAdapter();
  });
  tearDown(() async {
    for (final q in opened.reversed) {
      await q.close();
    }
    opened.clear();
    await root.delete(recursive: true);
  });

  test(
    'add is durable without downloading; one batch is serial and hashed',
    () async {
      var starts = 0;
      var stops = 0;
      final q = queue(
        onStart: (pending) async {
          starts++;
          expect(pending, 2);
        },
        onStop: () async {
          stops++;
        },
      );
      await q.add(
        cameraId: 'camera',
        files: [
          source(),
          source(id: 'two'),
        ],
        destination: destination,
      );
      expect(adapter.calls, 0);
      adapter.beforeWrite = (path) async {
        final json = jsonDecode(
          await File('${state.path}/queue.json').readAsString(),
        ) as Map;
        expect(
          (json['jobs'] as List).where((j) => j['state'] == 'copying'),
          hasLength(1),
        );
        expect(path, endsWith('.part'));
      };
      final run = q.start();
      await Future.wait([run, q.start()]);
      expect(starts, 1);
      expect(stops, 1);
      expect(q.isRunning, false);
      for (final job in q.jobs) {
        expect(job.state, TransferState.completed);
        expect(job.checksum, sha256.convert(adapter.bytes).toString());
        expect(await File(job.destinationPath).readAsBytes(), adapter.bytes);
        expect(job.cameraId, 'camera');
        expect(job.sourceVersion, 'version:${job.cameraFileId}');
        expect(job.sourceCapturedAt, DateTime.utc(2026, 11, 10));
      }
      expect(q.jobs.map((j) => j.destinationPath).toSet(), hasLength(2));
      await q.close();
      final reopened = queue();
      await reopened.ready;
      expect(
        reopened.jobs.every((j) => j.state == TransferState.completed),
        true,
      );
    },
  );

  test('private target and publication survive a queue restart', () async {
    final q = queue();
    await q.add(
      cameraId: 'camera',
      files: [source()],
      target: PrivateImportDestination(destination),
    );
    expect(q.jobs.single.targetKind, 'appPrivate');
    expect(q.jobs.single.targetId, destination.absolute.path);
    expect(q.jobs.single.publishState, PublishState.pending);
    await q.start();
    expect(q.jobs.single.publishState, PublishState.published);
    expect(
      await File(q.jobs.single.destinationPath).readAsBytes(),
      adapter.bytes,
    );
    await q.close();
    final reopened = queue();
    await reopened.ready;
    expect(reopened.jobs.single.state, TransferState.completed);
    expect(reopened.jobs.single.publishState, PublishState.published);
    expect(reopened.jobs.single.targetId, destination.absolute.path);
    await reopened.start();
    expect(adapter.calls, 1);
  });

  test(
    'queue opens completed jobs saved before target fields existed',
    () async {
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.start();
      await q.close();
      final stateFile = File('${state.path}/queue.json');
      final stateJson =
          jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      final oldJob = (stateJson['jobs'] as List).single as Map<String, dynamic>;
      oldJob.remove('targetKind');
      oldJob.remove('targetId');
      oldJob.remove('publishState');
      await stateFile.writeAsString(jsonEncode(stateJson));
      final reopened = queue();
      await reopened.ready;
      expect(reopened.jobs.single.state, TransferState.completed);
      expect(reopened.jobs.single.targetId, destination.absolute.path);
      expect(reopened.jobs.single.publishState, PublishState.published);
      expect(
        await File(reopened.jobs.single.destinationPath).readAsBytes(),
        adapter.bytes,
      );
    },
  );

  test(
    'target implementation is resolved by durable identity after restart',
    () async {
      final named = NamedTestDestination(destination);
      final first = TransferQueue(
        directory: state,
        resolveAdapter: (_) async => adapter,
        resolveDestination: (_) => named,
      );
      opened.add(first);
      await first.add(cameraId: 'camera', files: [source()], target: named);
      await first.close();
      final reopened = TransferQueue(
        directory: state,
        resolveAdapter: (_) async => adapter,
        resolveDestination: (_) => named,
      );
      opened.add(reopened);
      await reopened.ready;
      await reopened.start();
      expect(reopened.jobs.single.targetId, 'test-target-1');
      expect(reopened.jobs.single.publishState, PublishState.published);
      expect(
        await File(reopened.jobs.single.destinationPath).readAsBytes(),
        adapter.bytes,
      );
    },
  );

  test('pause cancels a never-ending stream; restart resumes actual partial length', () async {
    adapter.finish = false;
    adapter.limit = 3;
    var stops = 0;
    final q = queue(
      onStop: () async {
        stops++;
      },
    );
    await q.add(
      cameraId: 'camera',
      files: [source()],
      destination: destination,
    );
    final run = q.start();
    await until(() => q.jobs.single.bytesTransferred == 3);
    await q.pause();
    await run;
    expect(stops, 1);
    expect(adapter.cancellations, 1);
    expect(q.jobs.single.state, TransferState.interrupted);
    await q.close();
    // The persisted progress is deliberately stale: actual file length wins.
    await File(q.jobs.single.temporaryPath!)
        .writeAsBytes([3], mode: FileMode.append);
    adapter = ControlledAdapter();
    final reopened = queue();
    await reopened.ready;
    expect(reopened.jobs.single.bytesTransferred, 4);
    await reopened.resume();
    expect(adapter.offsets, [4]);
    expect(reopened.jobs.single.state, TransferState.completed);
  });

  test('per-job pause and resume do not start unrelated queued jobs', () async {
    adapter.finish = false;
    adapter.limit = 2;
    final q = queue();
    await q.add(
      cameraId: 'camera',
      files: [
        source(id: 'one'),
        source(id: 'two'),
      ],
      destination: destination,
    );
    final run = q.start();
    await until(() => q.jobs.first.bytesTransferred == 2);
    final first = q.jobs.first;
    final second = q.jobs.last;
    await q.pauseJob(first.id);
    await run;
    expect(q.jobs.first.state, TransferState.interrupted);
    expect(q.jobs.last.state, TransferState.queued);
    expect(adapter.calls, 1);
    expect(q.isRunning, false);

    adapter.finish = true;
    adapter.limit = null;
    await q.resumeJob(first.id);
    expect(q.jobs.first.state, TransferState.completed);
    expect(q.jobs.last.state, TransferState.queued);
    expect(q.jobs.last.id, second.id);
    expect(adapter.calls, 2);
  });

  test('per-job retry starts only the target job', () async {
    final q = queue();
    adapter.failure = const FileSystemException(
      'No space left on device',
      '',
      OSError('full', 28),
    );
    await q.add(
      cameraId: 'camera',
      files: [source(id: 'one')],
      destination: destination,
    );
    await q.start();
    final target = q.jobs.single;
    expect(target.state, TransferState.failed);
    expect(adapter.calls, 1);

    await q.add(
      cameraId: 'camera',
      files: [source(id: 'two')],
      destination: destination,
    );
    final other = q.jobs.last;
    adapter.failure = null;
    await q.retryJob(target.id);
    expect(q.jobs.first.state, TransferState.completed);
    expect(q.jobs.last.state, TransferState.queued);
    expect(q.jobs.last.id, other.id);
    expect(adapter.calls, 2);
  });

  test('cancel aborts await and stale events cannot complete; explicit retry works', () async {
    adapter.finish = false;
    adapter.limit = 2;
    final q = queue();
    await q.add(
      cameraId: 'camera',
      files: [source()],
      destination: destination,
    );
    final run = q.start();
    await until(() => q.jobs.single.bytesTransferred == 2);
    await q.cancel(q.jobs.single.id);
    await run;
    expect(q.jobs.single.state, TransferState.cancelled);
    expect(adapter.cancellations, 1);
    adapter.streams.single.add(const TransferProgress(bytesTransferred: 6));
    await Future<void>.delayed(Duration.zero);
    expect(q.jobs.single.state, TransferState.cancelled);
    adapter = ControlledAdapter();
    await q.retry(q.jobs.single.id);
    await q.start();
    expect(adapter.offsets, [2]);
    expect(q.jobs.single.state, TransferState.completed);
  });

  test(
    'safe basenames and collisions preserve all preexisting bytes',
    () async {
      await destination.create();
      final existing = File('${destination.path}/DSC.ARW');
      await existing.writeAsString('keep me');
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [
          source(),
          source(id: 'escape', name: 'CON:<>.ARW'),
          source(id: 'reserved', name: 'AUX.ARW'),
          source(id: 'illegal', name: 'name:with?illegal*.ARW'),
        ],
        destination: destination,
      );
      await q.start();
      expect(await existing.readAsString(), 'keep me');
      for (final job in q.jobs) {
        expect(File(job.destinationPath).parent.path, destination.path);
        expect(job.fileName, isNot(matches(r'[<>:"/\\|?*]')));
        expect(job.fileName.toUpperCase(), isNot('CON.ARW'));
        expect(await File(job.destinationPath).readAsBytes(), adapter.bytes);
      }
    },
  );

  test('short stream and oversized partial never become completed', () async {
    adapter.limit = 3;
    final q = queue();
    await q.add(
      cameraId: 'camera',
      files: [source()],
      destination: destination,
    );
    await q.start();
    expect(q.jobs.single.state, TransferState.failed);
    expect(q.jobs.single.lastError, contains('length'));
    expect(await File(q.jobs.single.destinationPath).exists(), false);
    await File(q.jobs.single.temporaryPath!).writeAsBytes(List.filled(7, 0));
    final calls = adapter.calls;
    await q.retry(q.jobs.single.id);
    await q.start();
    expect(q.jobs.single.state, TransferState.failed);
    expect(adapter.calls, calls);
    expect(await File(q.jobs.single.temporaryPath!).length(), 7);
  });

  test(
    'transient failures are bounded; storage full fails without retrying',
    () async {
      adapter.failure = const SocketException('offline');
      var stops = 0;
      final q = queue(
        onStop: () async {
          stops++;
        },
      );
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.start();
      expect(adapter.calls, 3);
      expect(q.jobs.single.state, TransferState.interrupted);
      expect(stops, 1);
      adapter.failure = const FileSystemException(
        'No space left on device',
        '',
        OSError('full', 28),
      );
      await q.retry(q.jobs.single.id);
      await q.start();
      expect(adapter.calls, 4);
      expect(q.jobs.single.state, TransferState.failed);
      expect(q.jobs.single.lastError, contains('storage'));
    },
  );

  test(
    'corrupt primary reports backup recovery; both corrupt do not erase queue',
    () async {
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.close();
      await File('${state.path}/queue.json').writeAsString('{broken');
      final recovered = queue();
      await recovered.ready;
      expect(recovered.jobs, hasLength(1));
      expect(recovered.recoveryWarning, isNotNull);
      await recovered.close();
      await File('${state.path}/queue.json').writeAsString('{broken');
      await File('${state.path}/queue.json.bak').writeAsString('{broken');
      final broken = queue();
      await expectLater(broken.ready, throwsFormatException);
      expect(await File('${state.path}/queue.json').readAsString(), '{broken');
    },
  );

  test(
    'reopen restores interrupted and completes a persisted rename intent',
    () async {
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.start();
      await q.close();
      final file = File('${state.path}/queue.json');
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final job = (json['jobs'] as List).single as Map<String, dynamic>;
      job['state'] = 'copying'; // Crash after rename, before completed state.
      job['commitPending'] = true;
      job['publishState'] = 'publishing';
      await file.writeAsString(jsonEncode(json));
      final reopened = queue();
      await reopened.ready;
      expect(reopened.jobs.single.state, TransferState.completed);
      expect(adapter.calls, 1);
    },
  );

  test('rename intent never trusts a different local checksum', () async {
    final q = queue();
    await q.add(
      cameraId: 'camera',
      files: [source()],
      destination: destination,
    );
    await q.start();
    await q.close();
    await File(q.jobs.single.destinationPath).writeAsBytes([9, 9, 9, 9, 9, 9]);
    final file = File('${state.path}/queue.json');
    final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    final job = (json['jobs'] as List).single as Map<String, dynamic>;
    job['state'] = 'copying';
    job['commitPending'] = true;
    job['publishState'] = 'publishing';
    await file.writeAsString(jsonEncode(json));
    final reopened = queue();
    await reopened.ready;
    expect(reopened.jobs.single.state, TransferState.failed);
    expect(reopened.jobs.single.lastError, contains('checksum'));
  });

  test(
    'cancel while resolving releases batch and late resolution is inert',
    () async {
      final resolver = Completer<CameraAdapter>();
      var resolutions = 0;
      var stops = 0;
      final q = TransferQueue(
        directory: state,
        resolveAdapter: (job) {
          resolutions++;
          return resolver.future;
        },
        onStop: () async {
          stops++;
        },
      );
      opened.add(q);
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      final run = q.start();
      await until(() => resolutions == 1);
      await q.cancel(q.jobs.single.id);
      await run;
      resolver.complete(adapter);
      await Future<void>.delayed(Duration.zero);
      expect(adapter.calls, 0);
      expect(stops, 1);
      expect(q.jobs.single.state, TransferState.cancelled);
    },
  );

  test(
    'failed persistence publishes no job and starts no destination IO',
    () async {
      final q = queue();
      await q.ready;
      await Directory('${state.path}/queue.json.tmp').create();
      await expectLater(
        q.add(cameraId: 'camera', files: [source()], destination: destination),
        throwsA(isA<FileSystemException>()),
      );
      expect(q.jobs, isEmpty);
      expect(await destination.exists(), false);
      await q.start();
      expect(adapter.calls, 0);
    },
  );

  test(
    'reopen copying corrects stale byte count and does not start automatically',
    () async {
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.close();
      final partial = File(q.jobs.single.temporaryPath!);
      await partial.parent.create(recursive: true);
      await partial.writeAsBytes([0, 1]);
      final file = File('${state.path}/queue.json');
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      final job = (json['jobs'] as List).single as Map<String, dynamic>;
      job['state'] = 'copying';
      job['bytesTransferred'] = 5;
      await file.writeAsString(jsonEncode(json));
      final reopened = queue();
      await reopened.ready;
      expect(reopened.jobs.single.state, TransferState.interrupted);
      expect(reopened.jobs.single.bytesTransferred, 2);
      expect(adapter.calls, 0);
      await reopened.start();
      expect(adapter.offsets, [2]);
    },
  );

  test('a destination appearing during download is preserved', () async {
    final q = queue();
    await q.add(
      cameraId: 'camera',
      files: [source()],
      destination: destination,
    );
    final originalPath = q.jobs.single.destinationPath;
    adapter.beforeWrite = (path) async {
      await File(originalPath).writeAsString('concurrent file');
    };
    await q.start();
    expect(q.jobs.single.state, TransferState.completed);
    expect(q.jobs.single.destinationPath, isNot(originalPath));
    expect(await File(originalPath).readAsString(), 'concurrent file');
  });

  test(
    'background start failure always stops and keeps durable queued jobs',
    () async {
      var stops = 0;
      final q = queue(
        onStart: (_) async {
          throw StateError('background unavailable');
        },
        onStop: () async {
          stops++;
        },
      );
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await expectLater(q.start(), throwsStateError);
      expect(stops, 1);
      expect(q.isRunning, false);
      expect(q.jobs.single.state, TransferState.queued);
      expect(adapter.calls, 0);
    },
  );

  test('cancellation cleanup failure cannot hang pause or retain background resources', () async {
    adapter.finish = false;
    adapter.limit = 2;
    adapter.cancellationFailure = StateError('session close failed');
    var stops = 0;
    final q = queue(
      onStop: () async {
        stops++;
      },
    );
    await q.add(
      cameraId: 'camera',
      files: [
        source(),
        source(id: 'two'),
      ],
      destination: destination,
    );
    final run = q.start();
    await until(() => q.jobs.first.bytesTransferred == 2);
    await q.pause().timeout(const Duration(seconds: 2));
    await run;
    expect(q.jobs.first.state, TransferState.failed);
    expect(q.jobs.first.lastError, contains('cancellation'));
    expect(q.jobs.last.state, TransferState.queued);
    expect(stops, 1);
  });

  test(
    'a verified full partial commits without requesting bytes again',
    () async {
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.close();
      final partial = File(q.jobs.single.temporaryPath!);
      await partial.parent.create(recursive: true);
      await partial.writeAsBytes(adapter.bytes);
      final stateFile = File('${state.path}/queue.json');
      final json =
          jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      final job = (json['jobs'] as List).single as Map<String, dynamic>;
      job['state'] = 'copying';
      job['commitPending'] = true;
      job['checksum'] = sha256.convert(adapter.bytes).toString();
      await stateFile.writeAsString(jsonEncode(json));
      final reopened = queue();
      await reopened.ready;
      await reopened.start();
      expect(adapter.calls, 0);
      expect(reopened.jobs.single.state, TransferState.completed);
    },
  );

  test('a persisted checksum rejects a changed full partial', () async {
    final q = queue();
    await q.add(
      cameraId: 'camera',
      files: [source()],
      destination: destination,
    );
    await q.close();
    final partial = File(q.jobs.single.temporaryPath!);
    await partial.parent.create(recursive: true);
    await partial.writeAsBytes([9, 9, 9, 9, 9, 9]);
    final stateFile = File('${state.path}/queue.json');
    final json =
        jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
    final job = (json['jobs'] as List).single as Map<String, dynamic>;
    job['state'] = 'copying';
    job['commitPending'] = true;
    job['checksum'] = sha256.convert(adapter.bytes).toString();
    await stateFile.writeAsString(jsonEncode(json));
    final reopened = queue();
    await reopened.ready;
    await reopened.start();
    expect(adapter.calls, 0);
    expect(reopened.jobs.single.state, TransferState.failed);
    expect(reopened.jobs.single.lastError, contains('checksum'));
    expect(await File(reopened.jobs.single.destinationPath).exists(), false);
  });

  test(
    'reopen reclaims only its own commit reservation before atomic rename',
    () async {
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.close();
      final partial = File(q.jobs.single.temporaryPath!);
      await partial.parent.create(recursive: true);
      await partial.writeAsBytes(adapter.bytes);
      final checksum = sha256.convert(adapter.bytes).toString();
      final stateFile = File('${state.path}/queue.json');
      final json =
          jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      final job = (json['jobs'] as List).single as Map<String, dynamic>;
      job['state'] = 'copying';
      job['commitPending'] = true;
      job['checksum'] = checksum;
      await stateFile.writeAsString(jsonEncode(json));
      final originalPath = q.jobs.single.destinationPath;
      await File(originalPath).writeAsString(
        'camport-reservation-v1\n${q.jobs.single.id}\n$checksum\n',
      );
      final reopened = queue();
      await reopened.ready;
      await reopened.start();
      expect(reopened.jobs.single.destinationPath, originalPath);
      expect(await File(originalPath).readAsBytes(), adapter.bytes);
    },
  );

  test(
    'same-length binary collision is never interpreted as a reservation',
    () async {
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.close();
      final partial = File(q.jobs.single.temporaryPath!);
      await partial.parent.create(recursive: true);
      await partial.writeAsBytes(adapter.bytes);
      final checksum = sha256.convert(adapter.bytes).toString();
      final stateFile = File('${state.path}/queue.json');
      final json =
          jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      final job = (json['jobs'] as List).single as Map<String, dynamic>;
      job['state'] = 'copying';
      job['commitPending'] = true;
      job['checksum'] = checksum;
      await stateFile.writeAsString(jsonEncode(json));
      final originalPath = q.jobs.single.destinationPath;
      final length = utf8
          .encode('camport-reservation-v1\n${q.jobs.single.id}\n$checksum\n')
          .length;
      final existing = List<int>.filled(length, 255);
      await File(originalPath).writeAsBytes(existing);
      final reopened = queue();
      await reopened.ready;
      await reopened.start();
      expect(reopened.jobs.single.state, TransferState.completed);
      expect(reopened.jobs.single.destinationPath, isNot(originalPath));
      expect(await File(originalPath).readAsBytes(), existing);
    },
  );

  test(
    'unsafe filename in valid JSON recovers backup instead of traversing',
    () async {
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.close();
      final stateFile = File('${state.path}/queue.json');
      final json =
          jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      ((json['jobs'] as List).single as Map)['fileName'] = '../escape.ARW';
      await stateFile.writeAsString(jsonEncode(json));
      final reopened = queue();
      await reopened.ready;
      expect(reopened.recoveryWarning, isNotNull);
      await reopened.start();
      expect(reopened.jobs.single.state, TransferState.completed);
      expect(
        File(reopened.jobs.single.destinationPath).parent.path,
        destination.path,
      );
      expect(await File('${root.path}/escape.ARW').exists(), false);
    },
  );

  test(
    'close aborts the active download and persists intent for next process',
    () async {
      adapter.finish = false;
      adapter.limit = 2;
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [
          source(),
          source(id: 'two'),
        ],
        destination: destination,
      );
      final run = q.start();
      await until(() => q.jobs.first.bytesTransferred == 2);
      await q.close();
      await run;
      expect(adapter.cancellations, 1);
      adapter = ControlledAdapter();
      final reopened = queue();
      await reopened.ready;
      expect(reopened.jobs.first.state, TransferState.interrupted);
      expect(reopened.jobs.last.state, TransferState.queued);
      await reopened.start();
      expect(adapter.offsets, [2, 0]);
      expect(
        reopened.jobs.every((j) => j.state == TransferState.completed),
        true,
      );
    },
  );

  test('completed source is reused without downloading again', () async {
    final q = queue();
    final first = await q.addOrReuse(
      cameraId: 'camera',
      files: [source()],
      destination: destination,
    );
    expect(first.added, hasLength(1));
    await q.start();
    final original = q.jobs.single;
    expect(original.state, TransferState.completed);
    expect(adapter.calls, 1);

    final second = await q.addOrReuse(
      cameraId: 'camera',
      files: [source()],
      destination: destination,
    );
    expect(second.added, isEmpty);
    expect(second.reused.single.id, original.id);
    expect(second.jobs.single.destinationPath, original.destinationPath);
    expect(q.jobs, hasLength(1));
    expect(adapter.calls, 1);
    await q.start();
    expect(adapter.calls, 1);
  });

  test(
    'completed source reuses its path after the camera handle changes',
    () async {
      final q = queue();
      final first = await q.addOrReuse(
        cameraId: 'camera',
        files: [source(id: 'old-handle')],
        destination: destination,
      );
      await q.start();
      final original = q.jobs.single;

      final second = await q.addOrReuse(
        cameraId: 'camera',
        files: [source(id: 'new-handle', version: 'version:old-handle')],
        destination: destination,
      );
      expect(second.added, isEmpty);
      expect(second.reused.single.id, original.id);
      expect(second.byFileId['new-handle']?.id, original.id);
      expect(second.jobs, hasLength(first.added.length));
      expect(second.jobs.single.destinationPath, original.destinationPath);
      expect(q.jobs, hasLength(1));
      expect(adapter.calls, 1);
    },
  );

  test(
    'same source imported into two different targets creates two jobs',
    () async {
      final q = queue();
      final other = Directory('${root.path}/originals-other');
      final first = await q.addOrReuse(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      final second = await q.addOrReuse(
        cameraId: 'camera',
        files: [source()],
        destination: other,
      );
      expect(first.added, hasLength(1));
      expect(second.reused, isEmpty);
      expect(second.added, hasLength(1));
      expect(q.jobs, hasLength(2));
      expect(second.jobs.single.id, isNot(first.jobs.single.id));
      expect(
        second.jobs.single.destinationPath,
        startsWith(other.absolute.path),
      );

      await q.start();
      expect(adapter.calls, 2);
      expect(
        q.jobs.every((job) => job.state == TransferState.completed),
        isTrue,
      );
      expect(
        await File(first.jobs.single.destinationPath).readAsBytes(),
        adapter.bytes,
      );
      expect(
        await File(second.jobs.single.destinationPath).readAsBytes(),
        adapter.bytes,
      );
    },
  );

  test(
    'in-flight source is reused without creating duplicate pending work',
    () async {
      final q = queue();
      final first = await q.addOrReuse(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      final second = await q.addOrReuse(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      expect(second.added, isEmpty);
      expect(second.reused.single.id, first.added.single.id);
      expect(q.jobs, hasLength(1));
      expect(adapter.calls, 0);
    },
  );

  test(
    'changed source metadata creates a new path and preserves the original',
    () async {
      final q = queue();
      await q.addOrReuse(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.start();
      final original = q.jobs.single;

      final second = await q.addOrReuse(
        cameraId: 'camera',
        files: [source(version: 'version:changed')],
        destination: destination,
      );
      expect(second.reused, isEmpty);
      expect(second.added, hasLength(1));
      expect(second.jobs.single.destinationPath, endsWith('DSC (1).ARW'));
      expect(
        second.jobs.single.destinationPath,
        isNot(original.destinationPath),
      );
      await q.start();
      expect(adapter.calls, 2);
      expect(await File(original.destinationPath).readAsBytes(), adapter.bytes);
      expect(
        await File(second.jobs.single.destinationPath).readAsBytes(),
        adapter.bytes,
      );
    },
  );

  test(
    'directory or capture-time mismatch is not treated as the same source',
    () async {
      final q = queue();
      await q.addOrReuse(
        cameraId: 'camera',
        files: [source(directory: 'camera/100/200')],
        destination: destination,
      );
      await q.start();
      final original = q.jobs.single;

      final otherDirectory = await q.addOrReuse(
        cameraId: 'camera',
        files: [source(directory: 'camera/100/201')],
        destination: destination,
      );
      expect(otherDirectory.reused, isEmpty);
      expect(otherDirectory.added, hasLength(1));

      final otherTime = await q.addOrReuse(
        cameraId: 'camera',
        files: [
          source(
            directory: 'camera/100/200',
            capturedAt: DateTime.utc(2026, 11, 11),
          ),
        ],
        destination: destination,
      );
      expect(otherTime.reused, isEmpty);
      expect(otherTime.added, hasLength(1));
      expect(q.jobs, hasLength(3));
      expect(q.jobs.map((job) => job.destinationPath).toSet(), hasLength(3));
      expect(await File(original.destinationPath).exists(), isTrue);
    },
  );

  test(
    'missing or corrupted completed file is re-imported under a new name',
    () async {
      final q = queue();
      await q.addOrReuse(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.start();
      final original = q.jobs.single;
      await File(original.destinationPath).delete();

      final missing = await q.addOrReuse(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      expect(missing.reused, isEmpty);
      expect(missing.added, hasLength(1));
      await q.start();
      final replacement = q.jobs.last;
      expect(replacement.state, TransferState.completed);
      expect(replacement.destinationPath, isNot(original.destinationPath));
      expect(adapter.calls, 2);

      await File(replacement.destinationPath)
          .writeAsBytes(List<int>.filled(adapter.bytes.length, 9));
      final corrupted = await q.addOrReuse(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      expect(corrupted.reused, isEmpty);
      expect(corrupted.added, hasLength(1));
      expect(q.jobs, hasLength(3));
    },
  );

  test('completed source without a version is never reused', () async {
    final q = queue();
    await q.addOrReuse(
      cameraId: 'camera',
      files: [source(versioned: false)],
      destination: destination,
    );
    await q.start();
    final second = await q.addOrReuse(
      cameraId: 'camera',
      files: [source(versioned: false)],
      destination: destination,
    );
    expect(second.reused, isEmpty);
    expect(second.added, hasLength(1));
    await q.start();
    expect(adapter.calls, 2);
  });
}
