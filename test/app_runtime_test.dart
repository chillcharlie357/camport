import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:camport/app/app_runtime.dart';
import 'package:camport/data/local/shared_storage.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/ports/import_destination.dart';
import 'package:camport/platform/transfer_background.dart';

class RuntimeBackground extends TransferBackground {
  RuntimeBackground()
    : super(channel: const MethodChannel('test/runtime-background'));
  var starts = 0;
  var protected = false;
  final routeChanges = <bool>[];
  @override
  Future<Map<String, Object?>?> setCameraRouteActive(bool active) async {
    routeChanges.add(active);
    return null;
  }

  @override
  Future<void> start({required int pendingFiles}) async {
    starts++;
    protected = true;
  }

  @override
  Future<void> stop() async {
    protected = false;
  }

  @override
  Future<void> update({
    required String filename,
    required int bytes,
    int? total,
  }) async {}
  @override
  Future<void> releaseNetwork() async {}
}

class RuntimeSource implements CameraAdapter {
  final bytes = List<int>.generate(4096, (i) => i % 256);
  var downloads = 0;
  final downloadedIds = <String>[];
  int failuresRemaining = 0;
  @override
  Stream<TransferProgress> downloadOriginal(
    String id,
    String destination,
  ) async* {
    downloads++;
    downloadedIds.add(id);
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw StateError('camera transfer interrupted');
    }
    await File(destination).writeAsBytes(bytes, flush: true);
    yield TransferProgress(
      bytesTransferred: bytes.length,
      totalBytes: bytes.length,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class PartialSource implements CameraAdapter {
  final jpegBytes = List<int>.generate(2048, (i) => i % 251);
  final rawBytes = List<int>.generate(4096, (i) => (i * 7) % 253);
  bool rawFails = false;
  final downloads = <String>[];

  @override
  Stream<TransferProgress> downloadOriginal(
    String id,
    String destination,
  ) async* {
    downloads.add(id);
    if (id.contains('raw') && rawFails) {
      throw StateError('RAW 来源不可用');
    }
    final bytes = id.contains('raw') ? rawBytes : jpegBytes;
    await File(destination).writeAsBytes(bytes, flush: true);
    yield TransferProgress(
      bytesTransferred: bytes.length,
      totalBytes: bytes.length,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class InterruptedPublishDestination implements ImportDestination {
  InterruptedPublishDestination(this.directory);

  @override
  final Directory directory;
  bool throwAfterPublishing = true;
  bool throwBeforePublishing = false;
  bool publishByCopy = false;

  @override
  String get kind => 'simulatedTarget';
  @override
  String get identity => 'simulated-target-1';

  @override
  Future<Set<String>> existingNames() =>
      PrivateImportDestination(directory).existingNames();

  @override
  Future<Publication?> publishReserved(File partial, TransferJob job) async {
    if (throwBeforePublishing) {
      throwBeforePublishing = false;
      throw const FileSystemException(
        'No space left on device',
        '',
        OSError('full', 28),
      );
    }
    if (publishByCopy) {
      await directory.create(recursive: true);
      await partial.copy(job.destinationPath);
      publishedId = job.id;
      throw const FileSystemException('lost target acknowledgement');
    }
    final published = PrivateImportDestination(directory)
        .publishReserved(partial, job);
    if (published != null && throwAfterPublishing) {
      throwAfterPublishing = false;
      throw const FileSystemException('process stopped after publication');
    }
    return published;
  }

  String? publishedId;
  @override
  Future<bool> isPublished(TransferJob job) async {
    if (publishByCopy && publishedId != job.id) return false;
    return PrivateImportDestination(directory).isPublished(
      publishByCopy ? job.copyWith(publishState: PublishState.published) : job,
    );
  }

  @override
  void releaseReservation(TransferJob job) =>
      PrivateImportDestination(directory).releaseReservation(job);
}

class FakeSharedStorageBackend implements SharedStorageBackend {
  FakeSharedStorageBackend(this.root) {
    Directory(root).createSync(recursive: true);
  }

  final String root;
  final entries = <String, String>{};
  int readPhotoCalls = 0;
  int hashPhotoCalls = 0;
  @override
  Future<Uint8List> readPhoto(String mediaStoreUri, int expectedSize) async {
    readPhotoCalls++;
    final bytes = await File(entries[mediaStoreUri]!).readAsBytes();
    if (bytes.length != expectedSize) {
      throw const FormatException('Shared photo length mismatch');
    }
    return bytes;
  }

  @override
  Future<String> hashPhoto(String mediaStoreUri, int expectedSize) async {
    hashPhotoCalls++;
    final file = File(entries[mediaStoreUri]!);
    if (await file.length() != expectedSize) {
      throw const FormatException('Shared photo length mismatch');
    }
    return (await sha256.bind(file.openRead()).first).toString();
  }

  bool unavailable = false;
  bool loseAcknowledgement = false;

  String _path(String displayName, String relativePath) =>
      '$root/$relativePath/$displayName';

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
    if (File(path).existsSync()) return null;
    File(path).parent.createSync(recursive: true);
    File(sourcePath).copySync(path);
    final collection = relativePath.startsWith('Download/')
        ? 'downloads'
        : 'images/media';
    final uri =
        'content://media/external_primary/$collection/${entries.length + 1}';
    entries[uri] = path;
    if (loseAcknowledgement) {
      unavailable = true;
      throw PlatformException(code: 'shared_storage_error');
    }
    return Publication(mediaStoreUri: uri);
  }

  @override
  Future<SharedStorageEntry?> find({
    String? mediaStoreUri,
    required String displayName,
    required String relativePath,
  }) async {
    if (unavailable) throw PlatformException(code: 'shared_storage_error');
    final path = entries[mediaStoreUri] ?? _path(displayName, relativePath);
    if (!File(path).existsSync()) return null;
    final uri = entries.keys.where((key) => entries[key] == path).firstOrNull;
    return (size: File(path).lengthSync(), mediaStoreUri: uri);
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
  late RuntimeSource source;
  late RuntimeBackground background;
  late AppRuntime runtime;
  final file = CameraFile(
    id: '1:2',
    name: 'DSC_0001.ARW',
    extension: 'ARW',
    format: CameraFileFormat.raw,
    byteLength: 4096,
    thumbnailKey: 'source-v1',
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('camera-runtime');
    source = RuntimeSource();
    background = RuntimeBackground();
    runtime = AppRuntime(
      supportDirectory: Directory('${root.path}/state'),
      cacheDirectory: Directory('${root.path}/cache'),
      importDirectory: Directory('${root.path}/imports'),
      background: background,
      resolveAdapter: (_) async => source,
    );
    await runtime.ready;
  });
  tearDown(() async {
    await runtime.close();
    await root.delete(recursive: true);
  });

  test(
    'real queue copies untouched bytes under the platform background lease',
    () async {
      await runtime.queue.add(
        cameraId: 'camera-1',
        files: [file],
        destination: runtime.importDirectory,
      );
      await runtime.resumeTransfers();
      for (
        var i = 0;
        i < 1000 && runtime.queue.jobs.first.state != TransferState.completed;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(runtime.queue.jobs.first.state, TransferState.completed);
      expect(
        await File(runtime.queue.jobs.first.destinationPath).readAsBytes(),
        source.bytes,
      );
      await runtime.queue.pause();
      expect(source.downloads, 1);
      expect(background.starts, 1);
      expect(background.protected, isFalse);
    },
  );

  Future<void> reopen(
    ImportDestination? target, {
    bool offline = false,
    FakeSharedStorageBackend? storage,
  }) async {
    await runtime.close();
    runtime = AppRuntime(
      supportDirectory: Directory('${root.path}/state'),
      cacheDirectory: Directory('${root.path}/cache'),
      importDirectory: Directory('${root.path}/imports'),
      sharedStorageRoot: storage?.root,
      sharedStorageBackend: storage,
      background: RuntimeBackground(),
      resolveAdapter: (_) async {
        if (offline) throw const SocketException('camera offline');
        return source;
      },
      resolveDestination: target == null ? null : (_) => target,
    );
    await runtime.ready;
  }

  test('runtime import publishes to its durable private target', () async {
    await runtime.importFiles('camera-1', [file]);
    await runtime.queue.start();
    final job = runtime.queue.jobs.single;
    expect(job.targetKind, 'appPrivate');
    expect(job.targetId, runtime.importDirectory.absolute.path);
    expect(job.state, TransferState.completed);
    expect(job.publishState, PublishState.published);
    expect(await File(job.destinationPath).readAsBytes(), source.bytes);
    await reopen(null);
    expect(runtime.queue.jobs.single.publishState, PublishState.published);
    expect(source.downloads, 1);
  });

  test(
    'importForPreview returns the completed viewable path and keeps RAW queued',
    () async {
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
      final result = await runtime.importForPreview('camera-1', [raw, jpeg]);
      final path = result.pathFor('1:jpeg');
      expect(path, isNotNull);
      expect(path, endsWith('.JPG'));
      expect(await File(path!).readAsBytes(), source.bytes);
      expect(result.completed, isNot(contains('1:raw')));
      for (
        var i = 0;
        i < 1000 &&
            runtime.queue.jobs.any((j) => j.state != TransferState.completed);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(runtime.queue.jobs, hasLength(2));
      expect(
        runtime.queue.jobs.every((j) => j.state == TransferState.completed),
        isTrue,
      );
      expect(source.downloads, 2);
    },
  );

  test(
    'repeated importForPreview reuses the completed JPEG without downloading',
    () async {
      final jpeg = CameraFile(
        id: '1:jpeg-reuse',
        name: 'DSC_0003.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
        thumbnailKey: 'jpeg-reuse-v1',
      );
      final first = await runtime.importForPreview('camera-1', [jpeg]);
      final path = first.pathFor('1:jpeg-reuse');
      expect(path, isNotNull);
      expect(source.downloads, 1);

      final second = await runtime.importForPreview('camera-1', [jpeg]);
      expect(second.pathFor('1:jpeg-reuse'), path);
      expect(second.queued, isEmpty);
      expect(second.failed, isEmpty);
      expect(runtime.queue.jobs, hasLength(1));
      expect(source.downloads, 1);
    },
  );

  test('preview download requests only the shown original with exact target and bytes', () async {
    final jpeg = CameraFile(
      id: '1:single-jpeg',
      name: 'DSC_0002.JPG',
      extension: 'JPG',
      format: CameraFileFormat.jpeg,
      byteLength: 4096,
      thumbnailKey: 'single-jpeg-v1',
    );
    final raw = CameraFile(
      id: '1:single-raw',
      name: 'DSC_0002.ARW',
      extension: 'ARW',
      format: CameraFileFormat.raw,
      byteLength: 4096,
      thumbnailKey: 'single-raw-v1',
    );
    final result = await runtime.importForPreview('camera-1', [jpeg]);
    expect(source.downloadedIds, [jpeg.id]);
    expect(runtime.queue.jobs, hasLength(1));
    final job = runtime.queue.jobs.single;
    expect(job.cameraFileId, jpeg.id);
    expect(job.targetKind, 'appPrivate');
    expect(job.targetId, runtime.importDirectory.absolute.path);
    expect(job.totalBytes, jpeg.byteLength);
    expect(job.bytesTransferred, source.bytes.length);
    expect(job.state, TransferState.completed);
    expect(job.publishState, PublishState.published);
    expect(job.checksum, sha256.convert(source.bytes).toString());
    expect(result.completed[jpeg.id], job.destinationPath);
    expect(result.completed, isNot(contains(raw.id)));
    expect(result.queued, isEmpty);
    expect(result.failed, isEmpty);
    expect(result.unverified, isEmpty);
    expect(await File(job.destinationPath).readAsBytes(), source.bytes);
  });

  test('failed preview transfer retries the same single job without other originals', () async {
    source.failuresRemaining = 1;
    final jpeg = CameraFile(
      id: '1:retry-jpeg',
      name: 'DSC_0006.JPG',
      extension: 'JPG',
      format: CameraFileFormat.jpeg,
      byteLength: 4096,
      thumbnailKey: 'retry-jpeg-v1',
    );
    final first = await runtime.importForPreview('camera-1', [jpeg]);
    expect(first.completed, isEmpty);
    expect(first.failed, contains(jpeg.id));
    expect(runtime.queue.jobs, hasLength(1));
    final failedJob = runtime.queue.jobs.single;
    expect(failedJob.state, TransferState.failed);
    expect(source.downloadedIds, [jpeg.id]);

    final retried = await runtime.retryPreviewDownload(
      'camera-1',
      jpeg,
      failedJob,
    );
    expect(retried.completed[jpeg.id], failedJob.destinationPath);
    expect(retried.failed, isEmpty);
    expect(retried.queued, isEmpty);
    expect(runtime.queue.jobs, hasLength(1));
    expect(source.downloadedIds, [jpeg.id, jpeg.id]);
    final retriedJob = runtime.queue.jobs.single;
    expect(retriedJob.state, TransferState.completed);
    expect(retriedJob.publishState, PublishState.published);
    expect(await File(retriedJob.destinationPath).readAsBytes(), source.bytes);
  });

  test(
    'unverified shared preview never reports saved until reverify confirms it',
    () async {
      final storage = FakeSharedStorageBackend('${root.path}/shared-preview');
      await reopen(null, storage: storage);
      final jpeg = CameraFile(
        id: '1:shared-preview',
        name: 'DSC_0007.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
        thumbnailKey: 'shared-preview-v1',
      );
      final first = await runtime.importForPreview('camera-1', [jpeg]);
      final path = first.completed[jpeg.id];
      expect(path, isNotNull);
      expect(source.downloadedIds, [jpeg.id]);

      storage.unavailable = true;
      final checked = await runtime.queue.reverify(
        runtime.queue.jobs.single.id,
      );
      expect(checked.verification, PublicationStatus.unknown);
      final unverified = await runtime.retryPreviewDownload(
        'camera-1',
        jpeg,
        runtime.queue.jobs.single,
      );
      expect(unverified.completed, isEmpty);
      expect(unverified.failed, contains(jpeg.id));
      expect(unverified.unverified, contains(jpeg.id));
      expect(runtime.queue.jobs.single.verification, PublicationStatus.unknown);
      expect(runtime.queue.jobs, hasLength(1));
      expect(source.downloadedIds, [jpeg.id]);

      storage.unavailable = false;
      final recovered = await runtime.retryPreviewDownload(
        'camera-1',
        jpeg,
        runtime.queue.jobs.single,
      );
      expect(recovered.completed[jpeg.id], path);
      expect(recovered.failed, isEmpty);
      expect(recovered.unverified, isEmpty);
      expect(runtime.queue.jobs.single.verification, PublicationStatus.matched);
      expect(source.downloadedIds, [jpeg.id]);
    },
  );

  test(
    'repeated preview import maps a changed camera handle to the reused path',
    () async {
      final firstFile = CameraFile(
        id: 'old-handle',
        name: 'DSC_0010.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
        capturedAt: DateTime.utc(2026, 11, 10),
        thumbnailKey: 'reconnect-stable-v1',
        directory: 'camera/storage/dcim',
      );
      final first = await runtime.importForPreview('camera-1', [firstFile]);
      final path = first.pathFor('old-handle');
      expect(path, isNotNull);
      expect(source.downloads, 1);

      await reopen(null);
      final secondFile = CameraFile(
        id: 'new-handle',
        name: firstFile.name,
        extension: firstFile.extension,
        format: firstFile.format,
        byteLength: firstFile.byteLength,
        capturedAt: firstFile.capturedAt,
        thumbnailKey: firstFile.thumbnailKey,
        directory: firstFile.directory,
      );
      final second = await runtime.importForPreview('camera-1', [secondFile]);
      expect(second.pathFor('new-handle'), path);
      expect(second.completed, contains('new-handle'));
      expect(second.queued, isEmpty);
      expect(second.failed, isEmpty);
      expect(runtime.queue.jobs, hasLength(1));
      expect(source.downloads, 1);
    },
  );

  test('repeated merged preview import returns both completed members without downloading', () async {
    final raw = CameraFile(
      id: '1:raw-reuse',
      name: 'DSC_0004.ARW',
      extension: 'ARW',
      format: CameraFileFormat.raw,
      byteLength: 4096,
      thumbnailKey: 'raw-reuse-v1',
    );
    final jpeg = CameraFile(
      id: '1:jpeg-reuse-pair',
      name: 'DSC_0004.JPG',
      extension: 'JPG',
      format: CameraFileFormat.jpeg,
      byteLength: 4096,
      thumbnailKey: 'jpeg-reuse-pair-v1',
    );
    final first = await runtime.importForPreview('camera-1', [raw, jpeg]);
    for (
      var i = 0;
      i < 1000 &&
          runtime.queue.jobs.any((j) => j.state != TransferState.completed);
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(source.downloads, 2);

    final second = await runtime.importForPreview('camera-1', [raw, jpeg]);
    expect(
      second.pathFor('1:jpeg-reuse-pair'),
      first.pathFor('1:jpeg-reuse-pair'),
    );
    expect(second.completed, contains('1:raw-reuse'));
    expect(second.queued, isEmpty);
    expect(second.failed, isEmpty);
    expect(runtime.queue.jobs, hasLength(2));
    expect(source.downloads, 2);
  });

  test(
    'changed source version imports a new copy instead of reusing the old path',
    () async {
      final firstFile = CameraFile(
        id: '1:jpeg-versioned',
        name: 'DSC_0005.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
        thumbnailKey: 'version-1',
      );
      final first = await runtime.importForPreview('camera-1', [firstFile]);
      final changedFile = CameraFile(
        id: '1:jpeg-versioned',
        name: 'DSC_0005.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
        thumbnailKey: 'version-2',
      );
      final second = await runtime.importForPreview('camera-1', [changedFile]);
      expect(
        second.pathFor('1:jpeg-versioned'),
        isNot(first.pathFor('1:jpeg-versioned')),
      );
      expect(second.pathFor('1:jpeg-versioned'), contains('DSC_0005 (1).JPG'));
      expect(runtime.queue.jobs, hasLength(2));
      expect(source.downloads, 2);
    },
  );

  test(
    'a changed length at the valid URI takes priority over the old name',
    () async {
      final storage = FakeSharedStorageBackend('${root.path}/shared');
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [file]);
      await runtime.queue.start();
      final original = runtime.queue.jobs.single;
      final changed = File('${storage.root}/short.ARW');
      await changed.writeAsBytes([1, 2]);
      storage.entries[original.mediaStoreUri!] = changed.path;
      await reopen(null, storage: storage, offline: true);
      final checked = runtime.queue.jobs.single;
      expect(checked.state, TransferState.failed);
      expect(checked.verification, PublicationStatus.lengthMismatch);
      expect(checked.lastError, contains('大小'));
      expect(await File(original.destinationPath).readAsBytes(), source.bytes);
      expect(await changed.readAsBytes(), [1, 2]);
      expect(source.downloads, 1);
    },
  );

  test(
    'legacy lookup ignores an identical name outside the saved directory',
    () async {
      final storage = FakeSharedStorageBackend('${root.path}/shared');
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [file]);
      await runtime.queue.start();
      final original = runtime.queue.jobs.single;
      final snapshot = File('${runtime.queue.directory.path}/queue.json');
      await runtime.close();
      await snapshot.writeAsString(
        jsonEncode({
          'version': 1,
          'jobs': [original.toJson()..remove('mediaStoreUri')],
        }),
      );
      await reopen(null, storage: storage, offline: true);
      expect(runtime.queue.jobs.single.mediaStoreUri, original.mediaStoreUri);
      expect(runtime.queue.jobs.single.verification, PublicationStatus.matched);
      final other = File(
        '${storage.root}/Pictures/CamPort/${original.fileName}',
      );
      await other.parent.create(recursive: true);
      await File(original.destinationPath).rename(other.path);
      storage.entries.clear();
      await reopen(null, storage: storage, offline: true);
      expect(runtime.queue.jobs.single.state, TransferState.failed);
      expect(runtime.queue.jobs.single.verification, PublicationStatus.missing);
      await reopen(null, storage: storage, offline: true);
      expect(runtime.queue.jobs.single.verification, PublicationStatus.missing);
      expect(await other.readAsBytes(), source.bytes);
      expect(source.downloads, 1);
    },
  );

  test('restart recovers an unacknowledged shared copy with its URI', () async {
    final storage = FakeSharedStorageBackend('${root.path}/shared')
      ..loseAcknowledgement = true;
    await reopen(null, storage: storage);
    await runtime.importFiles('camera-1', [file]);
    await runtime.queue.start();
    expect(runtime.queue.jobs.single.publishState, PublishState.publishing);
    storage.unavailable = false;
    await reopen(null, storage: storage, offline: true);
    await runtime.queue.start();
    final job = runtime.queue.jobs.single;
    expect(job.state, TransferState.completed);
    expect(job.mediaStoreUri, storage.entries.keys.single);
    expect(await File(job.temporaryPath!).exists(), isFalse);
    expect(await File(job.destinationPath).readAsBytes(), source.bytes);
    expect(await File(job.destinationPath).parent.list().length, 1);
    expect(source.downloads, 1);
  });

  test(
    'a failed storage query keeps a completed original on restart',
    () async {
      final storage = FakeSharedStorageBackend('${root.path}/shared');
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [file]);
      await runtime.queue.start();
      storage.unavailable = true;
      await reopen(null, storage: storage);
      final job = runtime.queue.jobs.single;
      expect(job.state, TransferState.completed);
      expect(job.verification, PublicationStatus.unknown);
      expect(job.publishState, PublishState.published);
      expect(await File(job.destinationPath).readAsBytes(), source.bytes);
      expect(source.downloads, 1);
    },
  );

  test(
    'restart verifies the moved JPEG even when its old path is reused',
    () async {
      final storage = FakeSharedStorageBackend('${root.path}/shared');
      await reopen(null, storage: storage);
      final jpeg = CameraFile(
        id: 'jpeg',
        name: 'DSC_0001.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
      );
      final result = await runtime.importForPreview('camera-1', [jpeg]);
      final path = result.pathFor('jpeg')!;
      final moved = await File(path).rename('${storage.root}/renamed.jpg');
      storage.entries[storage.entries.keys.single] = moved.path;
      await File(path).writeAsBytes([7]);
      await reopen(null, storage: storage, offline: true);
      final job = runtime.queue.jobs.single;
      expect(job.state, TransferState.completed);
      expect(await runtime.readLocalPhoto(job), source.bytes);
      expect(await moved.readAsBytes(), source.bytes);
      expect(await File(path).readAsBytes(), [7]);
      expect(source.downloads, 1);
    },
  );

  test('readLocalPhoto reads a saved shared original exactly once', () async {
    final storage = FakeSharedStorageBackend('${root.path}/shared');
    await reopen(null, storage: storage);
    final jpeg = CameraFile(
      id: 'jpeg',
      name: 'DSC_0003.JPG',
      extension: 'JPG',
      format: CameraFileFormat.jpeg,
      byteLength: 4096,
    );
    await runtime.importForPreview('camera-1', [jpeg]);
    final job = runtime.queue.jobs.single;
    storage.readPhotoCalls = 0;
    storage.hashPhotoCalls = 0;

    expect(await runtime.readLocalPhoto(job), source.bytes);
    expect(storage.readPhotoCalls, 1);
    expect(storage.hashPhotoCalls, 0);

    final stored = File(storage.entries[job.mediaStoreUri]!);
    await stored.writeAsBytes(List<int>.filled(source.bytes.length, 7));
    storage.readPhotoCalls = 0;
    await expectLater(
      runtime.readLocalPhoto(job),
      throwsA(isA<FileSystemException>()),
    );
    expect(storage.readPhotoCalls, 1);
  });

  test(
    'shared Pictures target keeps JPEG in Pictures and routes RAW to Downloads',
    () async {
      final jpeg = CameraFile(
        id: '1:jpeg',
        name: 'DSC_0001.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
        thumbnailKey: 'jpeg-v1',
      );
      final storage = FakeSharedStorageBackend('${root.path}/shared');
      AppRuntime openShared() => AppRuntime(
        supportDirectory: Directory('${root.path}/state-shared'),
        cacheDirectory: Directory('${root.path}/cache-shared'),
        importDirectory: Directory('${root.path}/imports-shared'),
        sharedStorageRoot: storage.root,
        sharedStorageBackend: storage,
        background: RuntimeBackground(),
        resolveAdapter: (_) async => source,
      );
      final shared = openShared();
      await shared.ready;
      addTearDown(shared.close);
      await shared.importFiles('camera-1', [file, jpeg]);
      await shared.queue.start();
      for (
        var i = 0;
        i < 1000 &&
            shared.queue.jobs.any((j) => j.state != TransferState.completed);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      final jobs = shared.queue.jobs;
      expect(jobs, hasLength(2));
      final rawJob = jobs.firstWhere((j) => j.fileName.endsWith('.ARW'));
      final jpegJob = jobs.firstWhere((j) => j.fileName.endsWith('.JPG'));
      expect(rawJob.targetKind, SharedStorageImportDestination.downloads);
      expect(rawJob.destinationPath, contains('/Download/CamPort/'));
      expect(jpegJob.targetKind, SharedStorageImportDestination.pictures);
      expect(jpegJob.destinationPath, contains('/Pictures/CamPort/'));
      expect(await File(rawJob.destinationPath).readAsBytes(), source.bytes);
      expect(await File(jpegJob.destinationPath).readAsBytes(), source.bytes);
      await shared.close();
      final restarted = openShared();
      addTearDown(restarted.close);
      await restarted.ready;
      final saved = restarted.queue.jobs;
      expect(
        saved.map((job) => job.state),
        everyElement(TransferState.completed),
      );
      expect(saved.map((job) => job.toJson()['mediaStoreUri']), [
        'content://media/external_primary/images/media/1',
        'content://media/external_primary/downloads/2',
      ]);
      expect(source.downloads, 2);
      expect(
        await File('${storage.root}/Download/CamPort/DSC_0001.ARW').exists(),
        isTrue,
      );
      expect(
        await File('${storage.root}/Pictures/CamPort/DSC_0001.JPG').exists(),
        isTrue,
      );
    },
  );

  test(
    'shared Pictures target routes PNG to Pictures and MP4 to Downloads',
    () async {
      final png = CameraFile(
        id: '1:png',
        name: 'DSC_0002.PNG',
        extension: 'PNG',
        format: CameraFileFormat.png,
        byteLength: 4096,
        thumbnailKey: 'png-v1',
      );
      final mp4 = CameraFile(
        id: '1:mp4',
        name: 'CLIP_0002.MP4',
        extension: 'MP4',
        format: CameraFileFormat.mp4,
        byteLength: 4096,
        thumbnailKey: 'mp4-v1',
      );
      final storage = FakeSharedStorageBackend('${root.path}/shared-media');
      final shared = AppRuntime(
        supportDirectory: Directory('${root.path}/state-media'),
        cacheDirectory: Directory('${root.path}/cache-media'),
        importDirectory: Directory('${root.path}/imports-media'),
        sharedStorageRoot: storage.root,
        sharedStorageBackend: storage,
        background: RuntimeBackground(),
        resolveAdapter: (_) async => source,
      );
      await shared.ready;
      addTearDown(shared.close);
      await shared.importFiles(
        'camera-1',
        [png, mp4],
        target: shared.importDestination(
          SharedStorageImportDestination.pictures,
        ),
      );
      for (
        var i = 0;
        i < 1000 &&
            shared.queue.jobs.any((j) => j.state != TransferState.completed);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      final jobs = shared.queue.jobs;
      expect(jobs.every((j) => j.state == TransferState.completed), isTrue);
      final pngJob = jobs.firstWhere((j) => j.fileName.endsWith('.PNG'));
      final mp4Job = jobs.firstWhere((j) => j.fileName.endsWith('.MP4'));
      expect(pngJob.targetKind, SharedStorageImportDestination.pictures);
      expect(pngJob.destinationPath, contains('/Pictures/CamPort/'));
      expect(mp4Job.targetKind, SharedStorageImportDestination.downloads);
      expect(mp4Job.destinationPath, contains('/Download/CamPort/'));
      expect(await File(pngJob.destinationPath).readAsBytes(), source.bytes);
      expect(await File(mp4Job.destinationPath).readAsBytes(), source.bytes);
      expect(pngJob.mediaStoreUri, isNotNull);
      expect(mp4Job.mediaStoreUri, isNotNull);
    },
  );

  test(
    'shared Downloads target stores JPEG and RAW in one destination',
    () async {
      final jpeg = CameraFile(
        id: '1:jpeg-downloads',
        name: 'DSC_0003.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
        thumbnailKey: 'jpeg-downloads-v1',
      );
      final storage = FakeSharedStorageBackend('${root.path}/shared-downloads');
      final shared = AppRuntime(
        supportDirectory: Directory('${root.path}/state-downloads'),
        cacheDirectory: Directory('${root.path}/cache-downloads'),
        importDirectory: Directory('${root.path}/imports-downloads'),
        sharedStorageRoot: storage.root,
        sharedStorageBackend: storage,
        background: RuntimeBackground(),
        resolveAdapter: (_) async => source,
      );
      await shared.ready;
      addTearDown(shared.close);
      await shared.importFiles(
        'camera-1',
        [file, jpeg],
        target: shared.importDestination(
          SharedStorageImportDestination.downloads,
        ),
      );
      for (
        var i = 0;
        i < 1000 &&
            shared.queue.jobs.any((j) => j.state != TransferState.completed);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      final jobs = shared.queue.jobs;
      expect(jobs.every((j) => j.state == TransferState.completed), isTrue);
      expect(
        jobs.every(
          (j) =>
              j.targetKind == SharedStorageImportDestination.downloads &&
              j.destinationPath.contains('/Download/CamPort/'),
        ),
        isTrue,
      );
      expect(jobs, hasLength(2));
    },
  );

  test(
    'same JPEG imported into Downloads and Pictures creates two jobs',
    () async {
      final jpeg = CameraFile(
        id: '1:jpeg-two-targets',
        name: 'DSC_0005.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
        thumbnailKey: 'jpeg-two-targets-v1',
      );
      final storage = FakeSharedStorageBackend(
        '${root.path}/shared-two-targets',
      );
      final shared = AppRuntime(
        supportDirectory: Directory('${root.path}/state-two-targets'),
        cacheDirectory: Directory('${root.path}/cache-two-targets'),
        importDirectory: Directory('${root.path}/imports-two-targets'),
        sharedStorageRoot: storage.root,
        sharedStorageBackend: storage,
        background: RuntimeBackground(),
        resolveAdapter: (_) async => source,
      );
      await shared.ready;
      addTearDown(shared.close);

      await shared.importFiles(
        'camera-1',
        [jpeg],
        target: shared.importDestination(
          SharedStorageImportDestination.downloads,
        ),
      );
      await shared.importFiles(
        'camera-1',
        [jpeg],
        target: shared.importDestination(
          SharedStorageImportDestination.pictures,
        ),
      );
      for (
        var i = 0;
        i < 1000 &&
            shared.queue.jobs.any((j) => j.state != TransferState.completed);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      expect(shared.queue.jobs, hasLength(2));
      expect(shared.queue.jobs.map((job) => job.targetKind).toSet(), {
        SharedStorageImportDestination.downloads,
        SharedStorageImportDestination.pictures,
      });
      expect(source.downloads, 2);

      await shared.importFiles(
        'camera-1',
        [jpeg],
        target: shared.importDestination(
          SharedStorageImportDestination.downloads,
        ),
      );
      expect(shared.queue.jobs, hasLength(2));
      expect(source.downloads, 2);
    },
  );

  test(
    'readLocalPhoto returns original bytes and rejects same-length changes',
    () async {
      final jpeg = CameraFile(
        id: '1:read-jpeg',
        name: 'DSC_0004.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
        thumbnailKey: 'read-jpeg-v1',
      );
      await runtime.importFiles('camera-1', [jpeg]);
      await runtime.queue.start();
      final job = runtime.queue.jobs.single;
      expect(job.state, TransferState.completed);
      expect(await runtime.readLocalPhoto(job), source.bytes);
      expect(await File(job.destinationPath).readAsBytes(), source.bytes);

      final changed = List<int>.filled(source.bytes.length, 7);
      await File(job.destinationPath).writeAsBytes(changed, flush: true);
      await expectLater(
        runtime.readLocalPhoto(job),
        throwsA(isA<FileSystemException>()),
      );
      expect(await File(job.destinationPath).readAsBytes(), changed);
    },
  );

  test('readLocalPhoto refuses completed RAW and MP4 originals', () async {
    await runtime.importFiles('camera-1', [file]);
    await runtime.queue.start();
    final job = runtime.queue.jobs.single;
    expect(job.state, TransferState.completed);
    await expectLater(runtime.readLocalPhoto(job), throwsA(isA<StateError>()));
  });

  test(
    'importForPreview with shared Pictures target opens the saved JPEG',
    () async {
      final jpeg = CameraFile(
        id: '1:jpeg2',
        name: 'DSC_0002.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
        thumbnailKey: 'jpeg-v2',
      );
      final storage = FakeSharedStorageBackend('${root.path}/shared-preview');
      final shared = AppRuntime(
        supportDirectory: Directory('${root.path}/state-preview'),
        cacheDirectory: Directory('${root.path}/cache-preview'),
        importDirectory: Directory('${root.path}/imports-preview'),
        sharedStorageRoot: storage.root,
        sharedStorageBackend: storage,
        background: RuntimeBackground(),
        resolveAdapter: (_) async => source,
      );
      await shared.ready;
      addTearDown(shared.close);
      final result = await shared.importForPreview('camera-1', [file, jpeg]);
      final path = result.pathFor('1:jpeg2');
      expect(path, isNotNull);
      expect(path, contains('/Pictures/CamPort/'));
      expect(path, endsWith('.JPG'));
      expect(await File(path!).readAsBytes(), source.bytes);
      for (
        var i = 0;
        i < 1000 &&
            shared.queue.jobs.any((j) => j.state != TransferState.completed);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(
        shared.queue.jobs.every((j) => j.state == TransferState.completed),
        isTrue,
      );
      expect(
        shared.queue.jobs
            .firstWhere((j) => j.fileName.endsWith('.ARW'))
            .destinationPath,
        contains('/Download/CamPort/'),
      );
    },
  );

  test('merged preview imports the whole group JPEG first and isolates a RAW failure', () async {
    final source = PartialSource()..rawFails = true;
    final partial = AppRuntime(
      supportDirectory: Directory('${root.path}/state-partial'),
      cacheDirectory: Directory('${root.path}/cache-partial'),
      importDirectory: Directory('${root.path}/imports-partial'),
      background: RuntimeBackground(),
      resolveAdapter: (_) async => source,
    );
    await partial.ready;
    addTearDown(partial.close);
    final raw = CameraFile(
      id: '1:raw',
      name: 'DSC_0001.ARW',
      extension: 'ARW',
      format: CameraFileFormat.raw,
      byteLength: source.rawBytes.length,
      thumbnailKey: 'raw-v1',
    );
    final jpeg = CameraFile(
      id: '1:jpeg',
      name: 'DSC_0001.JPG',
      extension: 'JPG',
      format: CameraFileFormat.jpeg,
      byteLength: source.jpegBytes.length,
      thumbnailKey: 'jpeg-v1',
    );
    final result = await partial.importForPreview('camera-1', [raw, jpeg]);
    final path = result.pathFor('1:jpeg');
    expect(path, isNotNull);
    expect(await File(path!).readAsBytes(), source.jpegBytes);
    expect(result.completed, isNot(contains('1:raw')));
    expect(result.queued, contains('1:raw'));

    for (
      var i = 0;
      i < 1000 &&
          partial.queue.jobs.any(
            (j) =>
                j.state != TransferState.completed &&
                j.state != TransferState.failed,
          );
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    final jobs = partial.queue.jobs;
    final jpegJob = jobs.firstWhere((j) => j.fileName.endsWith('.JPG'));
    final rawJob = jobs.firstWhere((j) => j.fileName.endsWith('.ARW'));
    expect(jpegJob.state, TransferState.completed);
    expect(rawJob.state, TransferState.failed);
    expect(rawJob.lastError, contains('RAW 来源不可用'));
    expect(await File(jpegJob.destinationPath).readAsBytes(), source.jpegBytes);
    expect(source.downloads, ['1:jpeg', '1:raw']);
  });

  test('published bytes remain completed when the target reports an error after publication', () async {
    final target = InterruptedPublishDestination(
      Directory('${root.path}/simulated'),
    );
    await reopen(target);
    await runtime.importFiles('camera-1', [file], target: target);
    await runtime.queue.start();
    final job = runtime.queue.jobs.single;
    expect(job.state, TransferState.completed);
    expect(job.publishState, PublishState.published);
    expect(await File(job.destinationPath).readAsBytes(), source.bytes);
    await reopen(target);
    await runtime.resumeTransfers();
    await runtime.queue.start();
    expect(runtime.queue.jobs.single.state, TransferState.completed);
    expect(source.downloads, 1);
  });

  test('verified bytes await target publication across restart without redownloading', () async {
    final target =
        InterruptedPublishDestination(Directory('${root.path}/simulated'))
          ..throwAfterPublishing = false
          ..throwBeforePublishing = true;
    await reopen(target);
    await runtime.queue.add(
      cameraId: 'camera-1',
      files: [file],
      target: target,
    );
    await runtime.queue.start();
    final failed = runtime.queue.jobs.single;
    expect(failed.state, TransferState.failed);
    expect(failed.publishState, PublishState.verified);
    expect(failed.lastError, contains('Insufficient storage'));
    expect(await File(failed.destinationPath).exists(), isFalse);
    expect(await File(failed.temporaryPath!).readAsBytes(), source.bytes);
    expect(
      File(failed.temporaryPath!).parent.path,
      isNot(target.directory.path),
    );
    expect(
      await target.directory.exists() && !await target.directory.list().isEmpty,
      isFalse,
    );
    await reopen(target, offline: true);
    expect(runtime.queue.jobs.single.state, TransferState.failed);
    expect(
      runtime.queue.jobs.single.lastError,
      contains('Insufficient storage'),
    );
    expect(runtime.queue.jobs.single.publishState, PublishState.verified);
    await runtime.queue.retry(failed.id);
    await runtime.queue.start();
    final completed = runtime.queue.jobs.single;
    expect(completed.state, TransferState.completed);
    expect(completed.publishState, PublishState.published);
    expect(completed.targetId, 'simulated-target-1');
    expect(await File(completed.destinationPath).readAsBytes(), source.bytes);
    expect(source.downloads, 1);
  });

  test('missing verified staging requires a fresh import on retry', () async {
    final target =
        InterruptedPublishDestination(Directory('${root.path}/simulated'))
          ..throwBeforePublishing = true
          ..throwAfterPublishing = false;
    await reopen(target);
    await runtime.importFiles('camera-1', [file], target: target);
    await runtime.queue.start();
    final failed = runtime.queue.jobs.single;
    await File(failed.temporaryPath!).delete();
    await reopen(target);
    expect(runtime.queue.jobs.single.state, TransferState.failed);
    expect(runtime.queue.jobs.single.publishState, PublishState.pending);
    await runtime.queue.retry(failed.id);
    await runtime.queue.start();
    final completed = runtime.queue.jobs.single;
    expect(completed.state, TransferState.completed);
    expect(await File(completed.destinationPath).readAsBytes(), source.bytes);
    expect(source.downloads, 2);
  });

  test(
    'a published copy survives lost acknowledgement with staging still present',
    () async {
      final target = InterruptedPublishDestination(
        Directory('${root.path}/copies'),
      )..publishByCopy = true;
      await reopen(target);
      await runtime.importFiles('camera-1', [file], target: target);
      await runtime.queue.start();
      await reopen(target);
      await runtime.queue.start();
      final job = runtime.queue.jobs.single;
      expect(job.state, TransferState.completed);
      expect(job.publishState, PublishState.published);
      expect(await File(job.destinationPath).readAsBytes(), source.bytes);
      expect(await File(job.temporaryPath!).exists(), isFalse);
      expect(await target.directory.list().length, 1);
      expect(source.downloads, 1);
    },
  );

  test(
    'an unavailable target does not block private jobs or redirect a retry',
    () async {
      final target = InterruptedPublishDestination(
        Directory('${root.path}/simulated'),
      );
      await reopen(target);
      await runtime.queue.add(
        cameraId: 'camera-1',
        files: [file],
        target: target,
      );
      await runtime.importFiles('camera-1', [file]);
      await runtime.queue.start();

      await reopen(null);
      final unavailable = runtime.queue.jobs.first;
      expect(unavailable.state, TransferState.failed);
      expect(unavailable.targetId, target.identity);
      expect(unavailable.lastError, contains('simulatedTarget'));
      expect(runtime.queue.jobs.last.state, TransferState.completed);

      await reopen(target);
      await runtime.queue.retry(unavailable.id);
      await runtime.queue.start();
      expect(runtime.queue.jobs.first.state, TransferState.completed);
      expect(source.downloads, 2);
      expect(await target.directory.list().length, 1);
    },
  );

  test(
    'manual pause and client identity survive reopening; resume is not forced',
    () async {
      await runtime.queue.add(
        cameraId: 'camera-1',
        files: [file],
        destination: runtime.importDirectory,
      );
      await runtime.pauseTransfers();
      final before = jsonDecode(
        await File('${root.path}/state/runtime.json').readAsString(),
      ) as Map;
      await runtime.close();
      final nextBackground = RuntimeBackground();
      runtime = AppRuntime(
        supportDirectory: Directory('${root.path}/state'),
        cacheDirectory: Directory('${root.path}/cache'),
        importDirectory: Directory('${root.path}/imports'),
        background: nextBackground,
        resolveAdapter: (_) async => source,
      );
      await runtime.ready;
      runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final after = jsonDecode(
        await File('${root.path}/state/runtime.json').readAsString(),
      ) as Map;
      expect(after['guid'], before['guid']);
      expect(runtime.queue.jobs, hasLength(1));
      expect(runtime.autoResume, isFalse);
      expect(nextBackground.starts, 0);
      expect(source.downloads, 0);
    },
  );
}
