import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:camport/app/app_runtime.dart';
import 'package:camport/data/local/shared_storage.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/ports/import_destination.dart';
import 'package:camport/features/import_queue/import_queue_screen.dart';
import 'package:camport/platform/transfer_background.dart';

class ReverifyBackground extends TransferBackground {
  ReverifyBackground()
    : super(channel: const MethodChannel('test/reverify-background'));

  @override
  Future<void> start({required int pendingFiles}) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> update({
    required String filename,
    required int bytes,
    int? total,
  }) async {}
}

class ReverifySource implements CameraAdapter {
  final bytes = List<int>.generate(4096, (i) => i % 256);
  int downloads = 0;

  @override
  Stream<TransferProgress> downloadOriginal(
    String id,
    String destination,
  ) async* {
    downloads++;
    await File(destination).writeAsBytes(bytes, flush: true);
    yield TransferProgress(
      bytesTransferred: bytes.length,
      totalBytes: bytes.length,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeSharedStorage implements SharedStorageBackend {
  FakeSharedStorage(this.root) {
    Directory(root).createSync(recursive: true);
  }

  final String root;
  final entries = <String, String>{};
  bool unavailable = false;
  bool loseAcknowledgement = false;

  String _path(String displayName, String relativePath) =>
      '$root/$relativePath/$displayName';

  String? _uriForPath(String path) {
    for (final entry in entries.entries) {
      if (entry.value == path) return entry.key;
    }
    return null;
  }

  @override
  Future<Uint8List> readPhoto(String mediaStoreUri, int expectedSize) async {
    final path = entries[mediaStoreUri];
    if (path == null) {
      throw const FileSystemException('Unknown MediaStore URI');
    }
    final bytes = await File(path).readAsBytes();
    if (bytes.length != expectedSize) {
      throw const FormatException('Shared photo length mismatch');
    }
    return bytes;
  }

  @override
  Future<String> storageRoot() async => root;

  @override
  Future<Publication?> publish({
    required String sourcePath,
    required String displayName,
    required String relativePath,
    required String mimeType,
    required bool isImage,
  }) async {
    final path = _path(displayName, relativePath);
    if (File(path).existsSync() || _uriForPath(path) != null) return null;
    File(path).parent.createSync(recursive: true);
    await File(sourcePath).copy(path);
    final uri = 'content://fake/${entries.length + 1}';
    entries[uri] = path;
    if (loseAcknowledgement) {
      unavailable = true;
      throw PlatformException(
        code: 'shared_storage_error',
        message: 'lost acknowledgement',
      );
    }
    return Publication(mediaStoreUri: uri);
  }

  @override
  Future<SharedStorageEntry?> find({
    String? mediaStoreUri,
    required String displayName,
    required String relativePath,
  }) async {
    if (unavailable) {
      throw PlatformException(
        code: 'shared_storage_error',
        message: 'storage unavailable',
      );
    }
    final path = entries[mediaStoreUri] ?? _path(displayName, relativePath);
    if (!File(path).existsSync()) return null;
    return (size: File(path).lengthSync(), mediaStoreUri: _uriForPath(path));
  }

  @override
  Future<Set<String>> listNames({required String relativePath}) async {
    final directory = Directory('$root/$relativePath');
    if (!directory.existsSync()) return const {};
    return directory
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .toSet();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late ReverifySource source;
  late AppRuntime runtime;

  final raw = CameraFile(
    id: '1:raw',
    name: 'DSC_0001.ARW',
    extension: 'ARW',
    format: CameraFileFormat.raw,
    byteLength: 4096,
    thumbnailKey: 'raw-v1',
  );
  final jpeg = CameraFile(
    id: '1:jpeg',
    name: 'DSC_0001.JPG',
    extension: 'JPG',
    format: CameraFileFormat.jpeg,
    byteLength: 4096,
    thumbnailKey: 'jpeg-v1',
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('reverify-');
    source = ReverifySource();
    runtime = AppRuntime(
      supportDirectory: Directory('${root.path}/state'),
      cacheDirectory: Directory('${root.path}/cache'),
      importDirectory: Directory('${root.path}/imports'),
      background: ReverifyBackground(),
      resolveAdapter: (_) async => source,
    );
    await runtime.ready;
  });

  tearDown(() async {
    await runtime.close();
    await root.delete(recursive: true);
  });

  Future<void> reopen(
    ImportDestination? target, {
    bool offline = false,
    FakeSharedStorage? storage,
  }) async {
    await runtime.close();
    runtime = AppRuntime(
      supportDirectory: Directory('${root.path}/state'),
      cacheDirectory: Directory('${root.path}/cache'),
      importDirectory: Directory('${root.path}/imports'),
      sharedStorageRoot: storage?.root,
      sharedStorageBackend: storage,
      background: ReverifyBackground(),
      resolveAdapter: (_) async {
        if (offline) throw const SocketException('camera offline');
        return source;
      },
      resolveDestination: target == null ? null : (_) => target,
    );
    await runtime.ready;
  }

  Future<void> waitFor(bool Function() condition) async {
    for (var i = 0; i < 2000; i++) {
      if (condition()) return;
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    fail('Condition did not become true');
  }

  Future<void> waitCompleted() async {
    await waitFor(
      () => runtime.queue.jobs.every((j) => j.state == TransferState.completed),
    );
  }

  test(
    'temporary storage failure keeps completed and reverify restores match',
    () async {
      final storage = FakeSharedStorage('${root.path}/shared');
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [raw]);
      await waitCompleted();
      final job = runtime.queue.jobs.single;
      expect(job.verification, PublicationStatus.matched);

      storage.unavailable = true;
      await runtime.queue.reverify(job.id);
      final unconfirmed = runtime.queue.jobs.single;
      expect(unconfirmed.state, TransferState.completed);
      expect(unconfirmed.publishState, PublishState.published);
      expect(unconfirmed.verification, PublicationStatus.unknown);
      expect(unconfirmed.lastError, contains('无法访问'));
      expect(await File(job.destinationPath).readAsBytes(), source.bytes);
      expect(source.downloads, 1);

      storage.unavailable = false;
      await runtime.queue.reverify(job.id);
      final restored = runtime.queue.jobs.single;
      expect(restored.state, TransferState.completed);
      expect(restored.verification, PublicationStatus.matched);
      expect(restored.lastError, isNull);
      expect(source.downloads, 1);
    },
  );

  test(
    'reverify after real deletion reports missing without retransmitting',
    () async {
      final storage = FakeSharedStorage('${root.path}/shared');
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [raw]);
      await waitCompleted();
      final job = runtime.queue.jobs.single;
      await File(job.destinationPath).delete();

      await runtime.queue.reverify(job.id);
      final checked = runtime.queue.jobs.single;
      expect(checked.state, TransferState.failed);
      expect(checked.verification, PublicationStatus.missing);
      expect(checked.lastError, contains('找不到'));
      expect(await File(job.destinationPath).exists(), isFalse);
      expect(source.downloads, 1);
    },
  );

  test(
    'length change reports a concrete failure and keeps downloaded bytes',
    () async {
      final storage = FakeSharedStorage('${root.path}/shared');
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [raw]);
      await waitCompleted();
      final job = runtime.queue.jobs.single;
      await File(job.destinationPath).writeAsBytes([1, 2, 3]);

      await runtime.queue.reverify(job.id);
      final checked = runtime.queue.jobs.single;
      expect(checked.state, TransferState.failed);
      expect(checked.verification, PublicationStatus.lengthMismatch);
      expect(checked.lastError, contains('大小'));
      expect(await File(job.destinationPath).readAsBytes(), [1, 2, 3]);
      expect(source.downloads, 1);
    },
  );

  test(
    'legacy false failure recovers from matching content without redownloading',
    () async {
      final storage = FakeSharedStorage('${root.path}/shared');
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [raw]);
      await waitCompleted();
      final original = runtime.queue.jobs.single;
      final stateFile = File('${runtime.queue.directory.path}/queue.json');
      await runtime.close();
      final json =
          jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      final saved = (json['jobs'] as List).single as Map<String, dynamic>;
      saved['state'] = 'failed';
      saved['publishState'] = 'pending';
      saved['verification'] = 'missing';
      saved.remove('mediaStoreUri');
      await stateFile.writeAsString(jsonEncode(json));

      await reopen(null, storage: storage, offline: true);
      final recovered = runtime.queue.jobs.single;
      expect(recovered.state, TransferState.completed);
      expect(recovered.publishState, PublishState.published);
      expect(recovered.verification, PublicationStatus.matched);
      expect(recovered.mediaStoreUri, isNotNull);
      expect(await File(recovered.destinationPath).readAsBytes(), source.bytes);
      expect(await File(original.destinationPath).readAsBytes(), source.bytes);
      expect(source.downloads, 1);
    },
  );

  test('a failed job never recovers from name or length alone', () async {
    final storage = FakeSharedStorage('${root.path}/shared');
    await reopen(null, storage: storage);
    await runtime.importFiles('camera-1', [raw]);
    await waitCompleted();
    final original = runtime.queue.jobs.single;
    final stateFile = File('${runtime.queue.directory.path}/queue.json');
    await runtime.close();
    await File(original.destinationPath)
        .writeAsBytes(List<int>.filled(source.bytes.length, 0), flush: true);
    final json =
        jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
    final saved = (json['jobs'] as List).single as Map<String, dynamic>;
    saved['state'] = 'failed';
    saved['publishState'] = 'pending';
    saved['verification'] = 'missing';
    await stateFile.writeAsString(jsonEncode(json));

    await reopen(null, storage: storage, offline: true);
    final checked = runtime.queue.jobs.single;
    expect(checked.state, TransferState.failed);
    expect(checked.verification, PublicationStatus.contentMismatch);
    expect(checked.lastError, contains('内容'));
    expect(source.downloads, 1);
  });

  test(
    'a real download failure with a matching file is never completed',
    () async {
      final storage = FakeSharedStorage('${root.path}/shared');
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [raw]);
      await waitCompleted();
      final original = runtime.queue.jobs.single;
      final stateFile = File('${runtime.queue.directory.path}/queue.json');
      await runtime.close();
      final json =
          jsonDecode(await stateFile.readAsString()) as Map<String, dynamic>;
      final saved = (json['jobs'] as List).single as Map<String, dynamic>;
      saved['state'] = 'failed';
      saved['publishState'] = 'pending';
      saved.remove('verification');
      saved.remove('checksum');
      await stateFile.writeAsString(jsonEncode(json));

      await reopen(null, storage: storage, offline: true);
      final checked = runtime.queue.jobs.single;
      expect(checked.state, TransferState.failed);
      expect(await File(original.destinationPath).readAsBytes(), source.bytes);
      expect(source.downloads, 1);
    },
  );

  test('unconfirmed publish stays uncompleted until verifiable', () async {
    final storage = FakeSharedStorage('${root.path}/shared')
      ..loseAcknowledgement = true;
    await reopen(null, storage: storage);
    await runtime.importFiles('camera-1', [raw]);
    await waitFor(
      () =>
          runtime.queue.jobs.single.state == TransferState.failed ||
          runtime.queue.jobs.single.state == TransferState.completed,
    );
    expect(runtime.queue.jobs.single.state, isNot(TransferState.completed));
    expect(runtime.queue.jobs.single.publishState, PublishState.publishing);

    await reopen(null, storage: storage, offline: true);
    expect(runtime.queue.jobs.single.state, isNot(TransferState.completed));
    expect(runtime.queue.jobs.single.verification, PublicationStatus.unknown);

    storage.unavailable = false;
    await runtime.queue.reverify(runtime.queue.jobs.single.id);
    final confirmed = runtime.queue.jobs.single;
    expect(confirmed.state, TransferState.completed);
    expect(confirmed.verification, PublicationStatus.matched);
    expect(source.downloads, 1);
  });

  test('JPEG and RAW keep independent save locations and results', () async {
    final storage = FakeSharedStorage('${root.path}/shared');
    await reopen(null, storage: storage);
    await runtime.importFiles('camera-1', [raw, jpeg]);
    await waitCompleted();
    final rawJob = runtime.queue.jobs.firstWhere(
      (j) => j.fileName.endsWith('.ARW'),
    );
    final jpegJob = runtime.queue.jobs.firstWhere(
      (j) => j.fileName.endsWith('.JPG'),
    );
    expect(rawJob.targetKind, SharedStorageImportDestination.downloads);
    expect(jpegJob.targetKind, SharedStorageImportDestination.pictures);
    expect(rawJob.destinationPath, isNot(jpegJob.destinationPath));

    await File(rawJob.destinationPath).delete();
    await reopen(null, storage: storage, offline: true);
    final restored = runtime.queue.jobs;
    final restoredRaw = restored.firstWhere((j) => j.fileName.endsWith('.ARW'));
    final restoredJpeg = restored.firstWhere(
      (j) => j.fileName.endsWith('.JPG'),
    );
    expect(restoredRaw.state, TransferState.failed);
    expect(restoredRaw.verification, PublicationStatus.missing);
    expect(restoredRaw.lastError, contains('找不到'));
    expect(restoredJpeg.state, TransferState.completed);
    expect(restoredJpeg.verification, PublicationStatus.matched);
    expect(
      await File(restoredJpeg.destinationPath).readAsBytes(),
      source.bytes,
    );
    expect(source.downloads, 2);
  });

  testWidgets('unconfirmed job shows 待核实 with reason and a reverify action', (
    tester,
  ) async {
    final storage = FakeSharedStorage('${root.path}/shared-widget');
    await tester.runAsync(() async {
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [raw]);
      await waitCompleted();
      storage.unavailable = true;
      await runtime.queue.reverify(runtime.queue.jobs.single.id);
    });

    await tester.pumpWidget(
      MaterialApp(home: ImportQueueScreen(runtime: runtime)),
    );
    await tester.pump();
    expect(find.text('待核实'), findsOneWidget);
    expect(find.textContaining('无法访问'), findsOneWidget);
    expect(find.text('重新核验'), findsOneWidget);

    await tester.runAsync(() async {
      storage.unavailable = false;
      await runtime.queue.reverify(runtime.queue.jobs.single.id);
    });
    await tester.pump();
    expect(find.text('已完成'), findsOneWidget);
    expect(runtime.queue.jobs.single.verification, PublicationStatus.matched);
    expect(source.downloads, 1);
  });
}
