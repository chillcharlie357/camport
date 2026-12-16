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
    DateTime Function()? now,
  }) {
    final result = TransferQueue(
      directory: state,
      resolveAdapter: (job) async => adapter,
      onStart: onStart,
      onStop: onStop,
      onProgress: onProgress,
      now: now,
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

  test(
    'stop hooks observe a stopped queue and later runs can restart',
    () async {
      late TransferQueue q;
      final runningDuringStop = <bool>[];
      q = queue(
        onStop: () async {
          runningDuringStop.add(q.isRunning);
        },
      );
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      await q.start();
      expect(runningDuringStop, [false]);
      await q.add(
        cameraId: 'camera',
        files: [source(id: 'two')],
        destination: destination,
      );
      await q.start();
      expect(runningDuringStop, [false, false]);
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

  test('temporary summary and manual cleanup remove only managed cleanable partials', () async {
    var now = DateTime.utc(2026, 12, 1, 8);
    final q = queue(now: () => now);
    await destination.create(recursive: true);
    final originalLooking = File('${destination.path}/keep.part')
      ..writeAsStringSync('keep me');
    final notes = File('${destination.path}/notes.txt')
      ..writeAsStringSync('notes');
    adapter.finish = false;
    adapter.limit = 2;
    await q.add(
      cameraId: 'camera',
      files: [source()],
      destination: destination,
    );
    final job = q.jobs.single;
    final run = q.start();
    await until(() => q.jobs.single.bytesTransferred == 2);
    now = now.add(const Duration(hours: 1));
    await q.pauseJob(job.id);
    await run;
    expect(q.jobs.single.state, TransferState.interrupted);

    final staging = Directory('${state.path}/staging')
      ..createSync(recursive: true);
    final appOrphan = File('${destination.path}/.camera-orphan.part')
      ..writeAsBytesSync([1, 2, 3, 4, 5]);
    final sharedOrphan = File('${staging.path}/.camera-shared-orphan.part')
      ..writeAsBytesSync([1, 2, 3, 4, 5, 6]);
    final unrelated = File('${staging.path}/keep.tmp')
      ..writeAsStringSync('keep');

    final summary = await q.temporarySummary();
    expect(summary.trackedFileCount, 1);
    expect(summary.cleanableJobCount, 1);
    expect(summary.orphanFileCount, 2);
    expect(summary.orphanBytes, 11);
    expect(summary.cleanableBytes, 13);
    expect(summary.totalBytes, 13);
    expect(summary.protectedBytes, 0);

    final result = await q.cleanupTemporaryFiles();
    expect(result.hasFailures, isFalse);
    expect(result.removedFiles, 3);
    expect(result.removedJobPartials, 1);
    expect(result.removedOrphans, 2);
    expect(result.freedBytes, 13);
    expect(await File(job.temporaryPath!).exists(), isFalse);
    expect(await appOrphan.exists(), isFalse);
    expect(await sharedOrphan.exists(), isFalse);
    expect(await originalLooking.readAsString(), 'keep me');
    expect(await notes.readAsString(), 'notes');
    expect(await unrelated.readAsString(), 'keep');

    final cleaned = q.jobs.single;
    expect(cleaned.temporaryPath, isNull);
    expect(cleaned.bytesTransferred, 0);
    expect(cleaned.checksum, isNull);
    expect(cleaned.verification, isNull);
    expect(cleaned.state, TransferState.interrupted);
    expect(cleaned.lastActivityAt, now);
    expect(cleaned.lastError, contains('临时文件已清理'));
    final persisted = jsonDecode(
      await File('${state.path}/queue.json').readAsString(),
    ) as Map<String, dynamic>;
    final saved = (persisted['jobs'] as List).single as Map<String, dynamic>;
    expect(saved['temporaryPath'], isNull);
    expect(saved['lastActivityAt'], now.millisecondsSinceEpoch);
    expect((await q.temporarySummary()).hasFiles, isFalse);

    adapter = ControlledAdapter();
    await q.retryJob(job.id);
    expect(q.jobs.single.state, TransferState.completed);
    expect(q.jobs.single.temporaryPath, job.temporaryPath);
    expect(
      await File(q.jobs.single.destinationPath).readAsBytes(),
      adapter.bytes,
    );
    expect(await originalLooking.readAsString(), 'keep me');
  });

  test('seven-day boundary auto-cleans tracked partials but leaves orphans for manual cleanup', () async {
    var now = DateTime.utc(2026, 12, 1);
    final first = queue(now: () => now);
    adapter.finish = false;
    adapter.limit = 2;
    await first.add(
      cameraId: 'camera',
      files: [source()],
      destination: destination,
    );
    final partial = first.jobs.single.temporaryPath!;
    final run = first.start();
    await until(() => first.jobs.single.bytesTransferred == 2);
    await first.pauseJob(first.jobs.single.id);
    await run;
    await first.close();

    final staging = Directory('${state.path}/staging')
      ..createSync(recursive: true);
    final orphan = File('${staging.path}/.camera-old-orphan.part')
      ..writeAsBytesSync([1, 2, 3]);

    now = DateTime.utc(2026, 12, 8).subtract(const Duration(seconds: 1));
    final early = queue(now: () => now);
    await early.ready;
    expect(await File(partial).exists(), isTrue);
    expect(early.jobs.single.temporaryPath, partial);
    await early.close();

    now = DateTime.utc(2026, 12, 8);
    final boundary = queue(now: () => now);
    await boundary.ready;
    final cleaned = boundary.jobs.single;
    expect(await File(partial).exists(), isFalse);
    expect(cleaned.temporaryPath, isNull);
    expect(cleaned.bytesTransferred, 0);
    expect(cleaned.state, TransferState.interrupted);
    expect(cleaned.lastError, contains('临时文件已清理'));
    expect(await orphan.exists(), isTrue);

    final summary = await boundary.temporarySummary();
    expect(summary.orphanFileCount, 1);
    expect(summary.orphanBytes, 3);
    expect(summary.cleanableBytes, 3);
    final result = await boundary.cleanupTemporaryFiles();
    expect(result.removedOrphans, 1);
    expect(await orphan.exists(), isFalse);
  });

  test(
    'legacy records without lastActivityAt fall back to the partial mtime',
    () async {
      var now = DateTime.utc(2026, 12, 20);
      final first = queue(now: () => now);
      adapter.finish = false;
      adapter.limit = 2;
      await first.add(
        cameraId: 'camera',
        files: [
          source(id: 'old'),
          source(id: 'fresh'),
        ],
        destination: destination,
      );
      final run = first.start();
      await until(() => first.jobs.first.bytesTransferred == 2);
      await first.pauseJob(first.jobs.first.id);
      await run;
      final oldJob = first.jobs.first;
      final freshJob = first.jobs.last;
      await first.close();

      final stateFile = File('${state.path}/queue.json');
      final json =
          jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      for (final entry in json['jobs'] as List) {
        (entry as Map<String, dynamic>).remove('lastActivityAt');
      }
      await stateFile.writeAsString(jsonEncode(json));
      await File(oldJob.temporaryPath!)
          .setLastModified(now.subtract(const Duration(days: 8)));
      await File(freshJob.temporaryPath!).writeAsBytes([1, 2]);
      await File(freshJob.temporaryPath!)
          .setLastModified(now.subtract(const Duration(days: 2)));

      final reopened = queue(now: () => now);
      await reopened.ready;
      final old = reopened.jobs.firstWhere((job) => job.id == oldJob.id);
      final fresh = reopened.jobs.firstWhere((job) => job.id == freshJob.id);
      expect(await File(oldJob.temporaryPath!).exists(), isFalse);
      expect(old.temporaryPath, isNull);
      expect(await File(freshJob.temporaryPath!).exists(), isTrue);
      expect(fresh.lastActivityAt, isNotNull);
      expect(fresh.lastActivityAt, now.subtract(const Duration(days: 2)));
    },
  );

  test('protected states, publish intents, and completed leftovers are never cleaned', () async {
    var now = DateTime.utc(2026, 12, 1);
    final q = queue(now: () => now);
    await q.add(
      cameraId: 'camera',
      files: [source(id: 'done')],
      destination: destination,
    );
    await q.start();
    final completed = q.jobs.single;
    await q.close();

    final second = queue(now: () => now);
    await second.add(
      cameraId: 'camera',
      files: [
        source(id: 'queued'),
        source(id: 'failed'),
        source(id: 'verified'),
        source(id: 'publishing'),
      ],
      destination: destination,
    );
    final queued = second.jobs.firstWhere(
      (job) => job.cameraFileId == 'queued',
    );
    final failed = second.jobs.firstWhere(
      (job) => job.cameraFileId == 'failed',
    );
    final verified = second.jobs.firstWhere(
      (job) => job.cameraFileId == 'verified',
    );
    final publishing = second.jobs.firstWhere(
      (job) => job.cameraFileId == 'publishing',
    );
    await second.close();

    final old = now.subtract(const Duration(days: 10)).millisecondsSinceEpoch;
    final stateFile = File('${state.path}/queue.json');
    final json =
        jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
    final jobs = {
      for (final entry in json['jobs'] as List)
        (entry as Map<String, dynamic>)['id'] as String: entry,
    };
    jobs[queued.id]!['lastActivityAt'] = old;
    jobs[failed.id]!['state'] = 'failed';
    jobs[failed.id]!['lastActivityAt'] = old;
    jobs[verified.id]!['state'] = 'failed';
    jobs[verified.id]!['publishState'] = 'verified';
    jobs[verified.id]!['checksum'] = sha256.convert(adapter.bytes).toString();
    jobs[verified.id]!['lastActivityAt'] = old;
    jobs[publishing.id]!['state'] = 'failed';
    jobs[publishing.id]!['publishState'] = 'publishing';
    jobs[publishing.id]!['commitPending'] = true;
    jobs[publishing.id]!['checksum'] = sha256.convert(adapter.bytes).toString();
    jobs[publishing.id]!['lastActivityAt'] = old;
    await stateFile.writeAsString(jsonEncode(json));

    for (final job in [queued, failed, verified, publishing]) {
      await File(job.temporaryPath!).parent.create(recursive: true);
      await File(job.temporaryPath!)
          .writeAsBytes(job == queued ? [1, 2] : adapter.bytes);
    }
    await File(completed.temporaryPath!).writeAsBytes([7, 8]);

    final reopened = queue(now: () => now);
    await reopened.ready;
    expect(await File(queued.temporaryPath!).exists(), isTrue);
    expect(await File(verified.temporaryPath!).exists(), isTrue);
    expect(await File(publishing.temporaryPath!).exists(), isTrue);
    expect(await File(completed.temporaryPath!).exists(), isTrue);
    expect(await File(failed.temporaryPath!).exists(), isFalse);
    final cleanedFailed = reopened.jobs.firstWhere(
      (job) => job.id == failed.id,
    );
    expect(cleanedFailed.temporaryPath, isNull);

    final summary = await reopened.temporarySummary();
    expect(summary.cleanableJobCount, 0);
    expect(summary.orphanFileCount, 0);
    expect(summary.protectedBytes, 2 + 6 + 6 + 2);
    final result = await reopened.cleanupTemporaryFiles();
    expect(result.removedFiles, 0);
    expect(await File(queued.temporaryPath!).exists(), isTrue);
    expect(await File(verified.temporaryPath!).exists(), isTrue);
    expect(await File(publishing.temporaryPath!).exists(), isTrue);
    expect(await File(completed.temporaryPath!).exists(), isTrue);
    expect(await File(completed.destinationPath).readAsBytes(), adapter.bytes);
  });

  test('an actively copying partial is protected from cleanup', () async {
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
    final summary = await q.temporarySummary();
    expect(summary.cleanableJobCount, 0);
    expect(summary.protectedBytes, 2);
    final result = await q.cleanupTemporaryFiles();
    expect(result.removedFiles, 0);
    expect(await File(q.jobs.single.temporaryPath!).exists(), isTrue);
    expect(q.jobs.single.state, TransferState.copying);
    await q.pauseJob(q.jobs.single.id);
    await run;
  });

  test(
    'cleanup deletion failure keeps the job record and reports the failure',
    () async {
      if (Platform.isWindows) return;
      adapter.finish = false;
      adapter.limit = 2;
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      final job = q.jobs.single;
      final run = q.start();
      await until(() => q.jobs.single.bytesTransferred == 2);
      await q.pauseJob(job.id);
      await run;
      final before = q.jobs.single;
      Process.runSync('chmod', ['555', destination.path]);
      TemporaryCleanupResult result;
      try {
        result = await q.cleanupTemporaryFiles();
      } finally {
        Process.runSync('chmod', ['755', destination.path]);
      }
      expect(result.hasFailures, isTrue);
      expect(result.removedFiles, 0);
      expect(result.errorMessage, contains('无法清理'));
      expect(q.jobs.single.temporaryPath, before.temporaryPath);
      expect(q.jobs.single.bytesTransferred, before.bytesTransferred);
      expect(q.jobs.single.lastActivityAt, before.lastActivityAt);
      expect(await File(job.temporaryPath!).exists(), isTrue);
      expect(q.temporaryCleanupWarning, contains('无法清理'));

      final retried = await q.cleanupTemporaryFiles();
      expect(retried.hasFailures, isFalse);
      expect(retried.removedFiles, 1);
      expect(q.temporaryCleanupWarning, isNull);
    },
  );

  test(
    'recovery retains and verifies a complete pending partial past retention',
    () async {
      final now = DateTime.utc(2026, 12, 1);
      final q = queue(now: () => now);
      await q.add(
        cameraId: 'camera',
        files: [source()],
        destination: destination,
      );
      final job = q.jobs.single;
      final partial = File(job.temporaryPath!);
      await q.close();
      await partial.parent.create(recursive: true);
      await partial.writeAsBytes(adapter.bytes, flush: true);
      final stateFile = File('${state.path}/queue.json');
      final json =
          jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      final stored = (json['jobs'] as List).single as Map<String, dynamic>;
      stored['state'] = 'copying';
      stored['bytesTransferred'] = adapter.bytes.length;
      stored['lastActivityAt'] = now
          .subtract(const Duration(days: 10))
          .millisecondsSinceEpoch;
      await stateFile.writeAsString(jsonEncode(json));

      final reopened = queue(now: () => now);
      await reopened.ready;
      final recovered = reopened.jobs.single;
      expect(recovered.state, TransferState.interrupted);
      expect(recovered.unverifiedPartial, isTrue);
      expect(await partial.exists(), isTrue);
      final summary = await reopened.temporarySummary();
      expect(summary.cleanableJobCount, 0);
      expect(summary.protectedBytes, adapter.bytes.length);
      final protectedCleanup = await reopened.cleanupTemporaryFiles();
      expect(protectedCleanup.removedFiles, 0);
      expect(await partial.exists(), isTrue);

      await reopened.start();
      expect(adapter.calls, 0);
      expect(reopened.jobs.single.state, TransferState.completed);
      expect(reopened.jobs.single.unverifiedPartial, isFalse);
      expect(
        await File(reopened.jobs.single.destinationPath).readAsBytes(),
        adapter.bytes,
      );
    },
  );

  test('recovery protects a complete zero-byte pending partial before verification', () async {
    final now = DateTime.utc(2026, 12, 1);
    final q = queue(now: () => now);
    await q.add(
      cameraId: 'camera',
      files: [source(size: 0)],
      destination: destination,
    );
    final job = q.jobs.single;
    final partial = File(job.temporaryPath!);
    await q.close();
    await partial.parent.create(recursive: true);
    await partial.create(exclusive: true);
    final stateFile = File('${state.path}/queue.json');
    final json =
        jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
    final stored = (json['jobs'] as List).single as Map<String, dynamic>;
    stored['state'] = 'copying';
    stored['lastActivityAt'] = now
        .subtract(const Duration(days: 10))
        .millisecondsSinceEpoch;
    await stateFile.writeAsString(jsonEncode(json));

    final reopened = queue(now: () => now);
    await reopened.ready;
    expect(await partial.exists(), isTrue);
    expect(reopened.jobs.single.unverifiedPartial, isTrue);
    expect((await reopened.temporarySummary()).cleanableJobCount, 0);
    await reopened.start();
    expect(adapter.calls, 0);
    expect(reopened.jobs.single.state, TransferState.completed);
    expect(await File(reopened.jobs.single.destinationPath).length(), 0);
  });

  test(
    'destination aliases do not turn a queued partial into an orphan',
    () async {
      if (Platform.isWindows) return;
      final real = Directory('${root.path}/real')..createSync();
      final alias = Link('${root.path}/alias')..createSync(real.path);
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [source(id: 'one')],
        destination: real,
      );
      await q.add(
        cameraId: 'camera',
        files: [source(id: 'two')],
        destination: Directory(alias.path),
      );
      final queuedPartial = File(q.jobs.last.temporaryPath!);
      await queuedPartial.writeAsBytes([1, 2, 3], flush: true);
      final orphan = File('${real.path}/.camera-orphan.part');
      await orphan.writeAsBytes([4, 5], flush: true);

      final summary = await q.temporarySummary();
      expect(summary.cleanableJobCount, 0);
      expect(summary.protectedBytes, 3);
      expect(summary.orphanFileCount, 1);
      expect(summary.orphanBytes, 2);
      final result = await q.cleanupTemporaryFiles();
      expect(result.removedJobPartials, 0);
      expect(result.removedOrphans, 1);
      expect(await queuedPartial.exists(), isTrue);
      expect(q.jobs.last.temporaryPath, queuedPartial.path);
      expect(await orphan.exists(), isFalse);
    },
  );

  test(
    'manual cleanup preserves a cleanable path referenced by another task',
    () async {
      final now = DateTime.utc(2026, 12, 1);
      final q = queue(now: () => now);
      await q.add(
        cameraId: 'camera',
        files: [
          source(id: 'one'),
          source(id: 'two'),
        ],
        destination: destination,
      );
      final first = q.jobs.first;
      final second = q.jobs.last;
      final shared = File(first.temporaryPath!);
      await q.close();
      await shared.parent.create(recursive: true);
      await shared.writeAsBytes([1, 2], flush: true);
      final stateFile = File('${state.path}/queue.json');
      final json =
          jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      final stored = (json['jobs'] as List).cast<Map<String, dynamic>>();
      stored.first['state'] = 'interrupted';
      stored.first['bytesTransferred'] = 2;
      stored.first['lastActivityAt'] = now.millisecondsSinceEpoch;
      stored.last['temporaryPath'] = first.temporaryPath;
      await stateFile.writeAsString(jsonEncode(json));

      final reopened = queue(now: () => now);
      await reopened.ready;
      final summary = await reopened.temporarySummary();
      expect(summary.cleanableJobCount, 0);
      expect(summary.cleanableBytes, 0);
      expect((await reopened.cleanupTemporaryFiles()).removedFiles, 0);
      expect(await shared.exists(), isTrue);
      expect(
        reopened.jobs.firstWhere((job) => job.id == first.id).temporaryPath,
        first.temporaryPath,
      );
      expect(
        reopened.jobs.firstWhere((job) => job.id == second.id).temporaryPath,
        first.temporaryPath,
      );
    },
  );

  test(
    'manual cleanup never removes a completed destination named like a partial',
    () async {
      final q = queue();
      await q.add(
        cameraId: 'camera',
        files: [
          const CameraFile(
            id: 'done',
            name: '.camera-kept.part',
            extension: 'part',
            format: CameraFileFormat.other,
            byteLength: 6,
            thumbnailKey: 'version:done',
          ),
        ],
        destination: destination,
      );
      await q.start();
      final original = File(q.jobs.single.destinationPath);
      expect(q.jobs.single.state, TransferState.completed);
      expect(await original.readAsBytes(), adapter.bytes);
      final summary = await q.temporarySummary();
      expect(summary.orphanFileCount, 0);
      expect(summary.orphanBytes, 0);
      final result = await q.cleanupTemporaryFiles();
      expect(result.removedFiles, 0);
      expect(result.hasFailures, isFalse);
      expect(await original.readAsBytes(), adapter.bytes);
    },
  );
}
