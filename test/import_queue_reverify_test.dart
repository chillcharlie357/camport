import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:camport/app/app_runtime.dart';
import 'package:camport/app/app_theme.dart';
import 'package:camport/app/prototype_widgets.dart';
import 'package:camport/data/local/shared_storage.dart';
import 'package:camport/data/local/thumbnail_disk_cache.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/ports/import_destination.dart';
import 'package:camport/features/gallery/gallery_import_dialog.dart';
import 'package:camport/features/import_queue/import_queue_screen.dart';
import 'package:camport/platform/transfer_background.dart';

import 'orientation_fixtures.dart';

class ReverifyBackground extends TransferBackground {
  ReverifyBackground()
    : super(channel: const MethodChannel('test/reverify-background'));

  @override
  Future<Map<String, Object?>?> setCameraRouteActive(bool active) async => null;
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
  bool fail = false;
  bool hold = false;

  @override
  Stream<TransferProgress> downloadOriginal(String id, String destination) {
    downloads++;
    if (fail) return Stream.error(StateError('相机暂不可用'));
    final controller = StreamController<TransferProgress>();
    var cancelled = false;
    controller.onCancel = () => cancelled = true;
    controller.onListen = () {
      unawaited(() async {
        if (hold) {
          await File(destination)
              .writeAsBytes(bytes.sublist(0, 1024), flush: true);
          if (cancelled) return;
          controller.add(
            TransferProgress(bytesTransferred: 1024, totalBytes: bytes.length),
          );
          return;
        }
        await File(destination).writeAsBytes(bytes, flush: true);
        if (cancelled) return;
        controller.add(
          TransferProgress(
            bytesTransferred: bytes.length,
            totalBytes: bytes.length,
          ),
        );
        await controller.close();
      }());
    };
    return controller.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeSharedStorage
    implements SharedStorageBackend, PublishedThumbnailSource {
  FakeSharedStorage(this.root) {
    Directory(root).createSync(recursive: true);
  }

  final String root;
  final entries = <String, String>{};
  bool unavailable = false;
  bool loseAcknowledgement = false;
  Uint8List? thumbnailBytes;
  bool thumbnailFails = false;
  int thumbnailReads = 0;

  @override
  Future<Uint8List?> readThumbnail(
    String mediaStoreUri,
    int expectedSize,
  ) async {
    thumbnailReads++;
    if (thumbnailFails) {
      throw PlatformException(
        code: 'shared_storage_error',
        message: 'thumbnail unavailable',
      );
    }
    final path = entries[mediaStoreUri];
    if (path == null || File(path).lengthSync() != expectedSize) return null;
    return thumbnailBytes;
  }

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
  Future<String> hashPhoto(String mediaStoreUri, int expectedSize) async {
    final path = entries[mediaStoreUri];
    if (path == null) {
      throw const FileSystemException('Unknown MediaStore URI');
    }
    final file = File(path);
    if (await file.length() != expectedSize) {
      throw const FormatException('Shared photo length mismatch');
    }
    return (await sha256.bind(file.openRead()).first).toString();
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

  Future<void> pumpUntil(
    WidgetTester tester,
    bool Function() condition, {
    int iterations = 400,
  }) async {
    for (var i = 0; i < iterations && !condition(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
  }

  Future<void> closeWithPump(WidgetTester tester) async {
    var closed = false;
    unawaited(runtime.close().whenComplete(() => closed = true));
    await pumpUntil(tester, () => closed);
    expect(closed, isTrue);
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
    'restart detects a same-length content change in shared storage',
    () async {
      final storage = FakeSharedStorage('${root.path}/shared');
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [raw]);
      await waitCompleted();
      final original = runtime.queue.jobs.single;
      await File(original.destinationPath)
          .writeAsBytes(List<int>.filled(source.bytes.length, 0), flush: true);

      await reopen(null, storage: storage, offline: true);
      final checked = runtime.queue.jobs.single;
      expect(checked.state, TransferState.failed);
      expect(checked.verification, PublicationStatus.contentMismatch);
      expect(checked.lastError, contains('内容'));
      expect(
        await File(original.destinationPath).readAsBytes(),
        List<int>.filled(source.bytes.length, 0),
      );
      expect(source.downloads, 1);
    },
  );

  test(
    'permission loss while reading shared content never reports success',
    () async {
      final storage = FakeSharedStorage('${root.path}/shared');
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [jpeg]);
      await waitCompleted();
      final job = runtime.queue.jobs.single;
      storage.unavailable = true;

      await expectLater(runtime.readLocalPhoto(job), throwsA(isA<Exception>()));
      await runtime.queue.reverify(job.id);
      final checked = runtime.queue.jobs.single;
      expect(checked.state, TransferState.completed);
      expect(checked.verification, PublicationStatus.unknown);
      expect(checked.lastError, contains('无法访问'));
      expect(source.downloads, 1);
    },
  );

  test('readLocalPhoto verifies shared bytes before opening', () async {
    final storage = FakeSharedStorage('${root.path}/shared');
    await reopen(null, storage: storage);
    await runtime.importFiles('camera-1', [jpeg]);
    await waitCompleted();
    final job = runtime.queue.jobs.single;
    await File(job.destinationPath)
        .writeAsBytes(List<int>.filled(source.bytes.length, 9), flush: true);

    await expectLater(runtime.readLocalPhoto(job), throwsA(isA<Exception>()));
    expect(
      await File(job.destinationPath).readAsBytes(),
      List<int>.filled(source.bytes.length, 9),
    );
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

  testWidgets(
    'offline restart restores only valid thumbnails and supports zoom',
    (tester) async {
      const namespace = 'camera-1/card-a';
      String keyFor(CameraFile file) => ThumbnailDiskCache.keyFor(
        namespace,
        file.id,
        file.thumbnailKey,
        file.byteLength,
        file.capturedAt,
      );
      await tester.runAsync(() async {
        await runtime.cache.write(keyFor(raw), portraitJpeg());
        await runtime.cache.write(keyFor(jpeg), Uint8List.fromList([1, 2, 3]));
        await runtime.queue.add(
          cameraId: 'camera-1',
          thumbnailNamespace: namespace,
          files: [raw, jpeg],
          destination: runtime.importDirectory,
        );
        await reopen(null, offline: true);
      });
      final jobs = runtime.queue.jobs;
      expect(jobs.first.thumbnailCacheKey, keyFor(raw));
      expect(runtime.thumbnailNamespace, isNull);
      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      Finder thumb(TransferJob job) =>
          find.byKey(Key('job-thumbnail-${job.id}'));
      final folder = find.byWidgetPredicate(
        (widget) => widget is PrototypeIcon && widget.name == 'folder',
      );
      final valid = find.descendant(
        of: thumb(jobs.first),
        matching: find.byType(RawImage),
      );
      await pumpUntil(
        tester,
        () =>
            valid.evaluate().isNotEmpty &&
            tester.widget<RawImage>(valid).image != null,
      );
      expect(valid, findsOneWidget);
      expect(
        find.descendant(of: thumb(jobs.last), matching: folder),
        findsOneWidget,
      );
      await tester.tap(thumb(jobs.first));
      await tester.pumpAndSettle();
      final hint = find.text('点击查看大图');
      await pumpUntil(tester, () => hint.evaluate().isNotEmpty);
      expect(hint, findsOneWidget);
      await tester.tap(find.byKey(const Key('detail-photo')));
      await tester.pumpAndSettle();
      final image = find.byKey(const Key('photo-viewer-image'));
      await pumpUntil(
        tester,
        () => image.evaluate().isNotEmpty && tester.getSize(image).width > 0,
      );
      final controller = tester
          .widget<InteractiveViewer>(find.byType(InteractiveViewer))
          .transformationController!;
      final backdrop = tester.getRect(
        find.byKey(const Key('photo-viewer-backdrop')),
      );
      final focal = tester.getCenter(image) - backdrop.topLeft;
      for (final scale in [2.0, 1.0]) {
        await tester.tap(image);
        await tester.pumpAndSettle();
        expect(controller.value.getMaxScaleOnAxis(), scale);
        expect(controller.toScene(focal), focal);
      }
      await tester.tapAt(backdrop.topLeft + const Offset(5, 5));
      await tester.pumpAndSettle();
      expect(find.text('导入详情'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(thumb(jobs.last));
      await tester.pumpAndSettle();
      await pumpUntil(
        tester,
        () =>
            find
                .byKey(const Key('detail-photo-fallback'))
                .evaluate()
                .isNotEmpty &&
            hint.evaluate().isEmpty,
      );
      expect(find.byKey(const Key('detail-photo-fallback')), findsOneWidget);
      expect(source.downloads, 0);
      await closeWithPump(tester);
    },
  );

  testWidgets(
    'upgraded completed job shows a verified local thumbnail without cache key',
    (tester) async {
      final storage = FakeSharedStorage('${root.path}/shared');
      await tester.runAsync(() async {
        await reopen(null, storage: storage);
        await runtime.importFiles('camera-1', [jpeg]);
        await waitCompleted();
        final job = runtime.queue.jobs.single;
        expect(job.thumbnailCacheKey, isNull);
        expect(job.verification, PublicationStatus.matched);
        expect(job.isSharedStorage, isTrue);
        storage.thumbnailBytes = portraitJpeg();
        await reopen(null, storage: storage, offline: true);
      });
      final job = runtime.queue.jobs.single;
      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      final thumb = find.byKey(Key('job-thumbnail-${job.id}'));
      final image = find.descendant(of: thumb, matching: find.byType(RawImage));
      Finder folder() => find.descendant(
        of: thumb,
        matching: find.byWidgetPredicate(
          (widget) => widget is PrototypeIcon && widget.name == 'folder',
        ),
      );
      await pumpUntil(tester, () => image.evaluate().isNotEmpty);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(image, findsOneWidget);
      expect(folder(), findsNothing);
      expect(storage.thumbnailReads, 1);
      expect(source.downloads, 1);
      await closeWithPump(tester);
    },
  );

  testWidgets(
    'unavailable local thumbnail falls back to folder without camera traffic',
    (tester) async {
      final storage = FakeSharedStorage('${root.path}/shared');
      await tester.runAsync(() async {
        await reopen(null, storage: storage);
        await runtime.importFiles('camera-1', [jpeg]);
        await waitCompleted();
        storage.thumbnailFails = true;
        await reopen(null, storage: storage, offline: true);
      });
      final job = runtime.queue.jobs.single;
      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      final thumb = find.byKey(Key('job-thumbnail-${job.id}'));
      final folder = find.descendant(
        of: thumb,
        matching: find.byWidgetPredicate(
          (widget) => widget is PrototypeIcon && widget.name == 'folder',
        ),
      );
      await pumpUntil(
        tester,
        () => folder.evaluate().isNotEmpty && storage.thumbnailReads == 1,
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(folder, findsOneWidget);
      expect(
        find.descendant(of: thumb, matching: find.byType(RawImage)),
        findsNothing,
      );
      expect(storage.thumbnailReads, 1);
      expect(source.downloads, 1);
      await closeWithPump(tester);
    },
  );

  testWidgets(
    'completed RAW uses a shared thumbnail when its cache is unavailable',
    (tester) async {
      final storage = FakeSharedStorage('${root.path}/shared-raw');
      await tester.runAsync(() async {
        await reopen(null, storage: storage);
        await runtime.importFiles('camera-1', [raw]);
        await waitCompleted();
        final job = runtime.queue.jobs.single;
        expect(job.fileName, endsWith('.ARW'));
        expect(job.verification, PublicationStatus.matched);
        expect(job.isSharedStorage, isTrue);
        storage.thumbnailBytes = portraitJpeg();
        await reopen(null, storage: storage, offline: true);
      });
      final job = runtime.queue.jobs.single;
      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      final thumb = find.byKey(Key('job-thumbnail-${job.id}'));
      final image = find.descendant(of: thumb, matching: find.byType(RawImage));
      await pumpUntil(tester, () => image.evaluate().isNotEmpty);
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      expect(image, findsOneWidget);
      expect(storage.thumbnailReads, 1);
      expect(
        find.descendant(
          of: thumb,
          matching: find.byWidgetPredicate(
            (widget) => widget is PrototypeIcon && widget.name == 'folder',
          ),
        ),
        findsNothing,
      );
      await tester.tap(thumb);
      await tester.pumpAndSettle();
      final hint = find.text('点击查看大图');
      await pumpUntil(tester, () => hint.evaluate().isNotEmpty);
      expect(hint, findsOneWidget);
      expect(find.byKey(const Key('detail-photo-fallback')), findsNothing);
      expect(source.downloads, 1);
      await closeWithPump(tester);
    },
  );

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
    expect(find.textContaining('待核实'), findsOneWidget);
    await tester.tap(find.text(raw.name));
    await tester.pumpAndSettle();
    expect(find.textContaining('无法访问'), findsOneWidget);

    storage.unavailable = false;
    final reverify = find.byKey(const Key('detail-reverify'));
    await tester.ensureVisible(reverify);
    await tester.tap(reverify);
    await pumpUntil(
      tester,
      () => runtime.queue.jobs.single.verification == PublicationStatus.matched,
    );
    expect(find.text('已完成'), findsNWidgets(2));
    expect(runtime.queue.jobs.single.verification, PublicationStatus.matched);
    expect(source.downloads, 1);
    await closeWithPump(tester);
  });

  testWidgets(
    'queue summary reports completed count, total size, and overall progress',
    (tester) async {
      final storage = FakeSharedStorage('${root.path}/shared-summary');
      await tester.runAsync(() async {
        await reopen(null, storage: storage);
        await runtime.importFiles('camera-1', [raw]);
        await waitCompleted();
        await runtime.queue.add(
          cameraId: 'camera-1',
          files: [jpeg],
          destination: runtime.importDirectory,
        );
      });

      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      await tester.pump();

      expect(find.text('已完成 1 / 2'), findsOneWidget);
      expect(find.text('8.0 KB'), findsNWidgets(2));
      expect(find.text('等待相机重新连接'), findsOneWidget);
      final overall = tester.widget<LinearProgressIndicator>(
        find.byKey(const Key('queue-overall-progress')),
      );
      expect(overall.value, closeTo(0.5, 0.001));
    },
  );

  testWidgets(
    'detail shows the system save location, verification result, and retries',
    (tester) async {
      final storage = FakeSharedStorage('${root.path}/shared-detail');
      await tester.runAsync(() async {
        await reopen(null, storage: storage);
        await runtime.importFiles('camera-1', [jpeg]);
        await waitCompleted();
      });
      final job = runtime.queue.jobs.single;
      expect(job.mediaStoreUri, isNotNull);

      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      await tester.pump();
      await tester.tap(find.text(job.fileName));
      await tester.pumpAndSettle();

      expect(find.text('保存位置'), findsOneWidget);
      expect(find.text(job.mediaStoreUri!), findsOneWidget);
      expect(find.text(job.destinationPath), findsNothing);
      expect(find.text('本机校验'), findsOneWidget);
      expect(find.text('已通过'), findsOneWidget);
      expect(find.text('发布状态'), findsOneWidget);
      expect(find.text('已发布'), findsOneWidget);
      expect(find.text('重试次数'), findsOneWidget);
      expect(find.text('0'), findsOneWidget);
    },
  );

  testWidgets(
    'detail reports content mismatch after reverify and keeps modified bytes',
    (tester) async {
      final storage = FakeSharedStorage('${root.path}/shared-detail-bad');
      final changed = List<int>.filled(source.bytes.length, 0);
      await tester.runAsync(() async {
        await reopen(null, storage: storage);
        await runtime.importFiles('camera-1', [jpeg]);
        await waitCompleted();
        final job = runtime.queue.jobs.single;
        await File(job.destinationPath).writeAsBytes(changed, flush: true);
        await runtime.queue.reverify(job.id);
      });
      final job = runtime.queue.jobs.single;
      expect(job.verification, PublicationStatus.contentMismatch);

      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      await tester.pump();
      await tester.tap(find.text(job.fileName));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('detail-reverify')), findsOneWidget);
      expect(find.text('内容不一致'), findsOneWidget);
      expect(find.text('最近错误'), findsOneWidget);
      expect(find.textContaining('内容'), findsWidgets);
      expect(find.text('查看本机照片'), findsNothing);
      expect(
        await tester.runAsync(() => File(job.destinationPath).readAsBytes()),
        changed,
      );
      expect(source.downloads, 1);
    },
  );

  testWidgets(
    'cancel asks for confirmation and keeps the job until confirmed',
    (tester) async {
      await tester.runAsync(() async {
        await reopen(null);
        await runtime.queue.add(
          cameraId: 'camera-1',
          files: [raw],
          destination: runtime.importDirectory,
        );
      });
      final job = runtime.queue.jobs.single;
      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      await tester.pump();

      await tester.tap(find.text(job.fileName));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(Key('cancel-${job.id}')));
      await tester.tap(find.byKey(Key('cancel-${job.id}')));
      await tester.pumpAndSettle();
      expect(find.text('取消导入？'), findsOneWidget);
      expect(find.text('相机中的原片不会被删除。'), findsOneWidget);

      await tester.tap(find.text('返回'));
      await tester.pumpAndSettle();
      expect(runtime.queue.jobs.single.state, TransferState.queued);

      await tester.tap(find.byKey(Key('cancel-${job.id}')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('confirm-cancel')));
      await tester.pumpAndSettle();
      await pumpUntil(
        tester,
        () => runtime.queue.jobs.single.state == TransferState.cancelled,
      );
      await tester.pump();
      expect(runtime.queue.jobs.single.state, TransferState.cancelled);
      expect(find.text('已取消'), findsNWidgets(2));
      // The button-triggered write runs in the widget test's fake-async zone,
      // so drain close() while frames can still be pumped.
      await closeWithPump(tester);
    },
  );

  testWidgets('failed job retries from the queue and records the retry count', (
    tester,
  ) async {
    source.fail = true;
    await tester.runAsync(() async {
      await reopen(null);
      await runtime.importFiles('camera-1', [raw]);
      await waitFor(
        () =>
            runtime.queue.jobs.single.state == TransferState.failed &&
            !runtime.queue.isRunning,
      );
    });
    final job = runtime.queue.jobs.single;
    expect(job.attemptCount, 1);
    await tester.pumpWidget(
      MaterialApp(home: ImportQueueScreen(runtime: runtime)),
    );
    await tester.pump();
    expect(find.textContaining('失败'), findsOneWidget);
    expect(find.text('相机暂不可用'), findsOneWidget);
    await tester.tap(find.text(raw.name));
    await tester.pumpAndSettle();
    expect(find.text('相机暂不可用'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    source.fail = false;
    await tester.tap(find.byKey(Key('retry-${job.id}')));
    await pumpUntil(
      tester,
      () =>
          runtime.queue.jobs.single.state == TransferState.completed &&
          !runtime.queue.isRunning,
    );
    await tester.pump();

    expect(find.text('已完成'), findsOneWidget);
    expect(runtime.queue.jobs.single.attemptCount, 2);
    await tester.tap(find.text(raw.name));
    await tester.pumpAndSettle();
    expect(find.text('重试次数'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('未校验'), findsOneWidget);
    expect(find.text(raw.name), findsOneWidget);
    await closeWithPump(tester);
  });

  testWidgets('per-job retry only starts the selected failed job', (
    tester,
  ) async {
    source.fail = true;
    await tester.runAsync(() async {
      await reopen(null);
      await runtime.importFiles('camera-1', [raw]);
      await waitFor(
        () =>
            runtime.queue.jobs.single.state == TransferState.failed &&
            !runtime.queue.isRunning,
      );
    });
    await tester.runAsync(
      () => runtime.queue.add(
        cameraId: 'camera-1',
        files: [jpeg],
        destination: runtime.importDirectory,
      ),
    );
    final failed = runtime.queue.jobs.first;
    final other = runtime.queue.jobs.last;
    expect(failed.state, TransferState.failed);
    expect(other.state, TransferState.queued);
    await tester.pumpWidget(
      MaterialApp(home: ImportQueueScreen(runtime: runtime)),
    );
    await tester.pump();
    source.fail = false;
    await tester.tap(find.byKey(Key('retry-${failed.id}')));
    await pumpUntil(
      tester,
      () =>
          runtime.queue.jobs.first.state == TransferState.completed &&
          !runtime.queue.isRunning,
    );
    await tester.pump();
    expect(runtime.queue.jobs.last.state, TransferState.queued);
    expect(source.downloads, 2);
    await closeWithPump(tester);
  });

  testWidgets('per-job pause and resume leave another job queued', (
    tester,
  ) async {
    source.hold = true;
    await tester.runAsync(() async {
      await reopen(null);
      await runtime.queue.add(
        cameraId: 'camera-1',
        files: [raw, jpeg],
        destination: runtime.importDirectory,
      );
      await runtime.resumeTransfers();
    });
    await tester.pumpWidget(
      MaterialApp(home: ImportQueueScreen(runtime: runtime)),
    );
    await pumpUntil(
      tester,
      () => runtime.queue.jobs.first.state == TransferState.copying,
    );
    final first = runtime.queue.jobs.first;
    await tester.tap(find.byKey(Key('pause-${first.id}')));
    await pumpUntil(
      tester,
      () =>
          runtime.queue.jobs.first.state == TransferState.interrupted &&
          !runtime.queue.isRunning,
    );
    await tester.pump();
    expect(runtime.queue.jobs.last.state, TransferState.queued);
    expect(source.downloads, 1);
    source.hold = false;
    await tester.tap(find.byKey(Key('resume-${first.id}')));
    await pumpUntil(
      tester,
      () =>
          runtime.queue.jobs.first.state == TransferState.completed &&
          !runtime.queue.isRunning,
    );
    await tester.pump();
    expect(runtime.queue.jobs.last.state, TransferState.queued);
    expect(source.downloads, 2);
    await closeWithPump(tester);
  });

  testWidgets('queue pause and resume stop and restart a transfer', (
    tester,
  ) async {
    source.hold = true;
    await tester.runAsync(() async {
      await reopen(null);
      await runtime.queue.add(
        cameraId: 'camera-1',
        files: [raw],
        destination: runtime.importDirectory,
      );
    });
    await tester.pumpWidget(
      MaterialApp(home: ImportQueueScreen(runtime: runtime)),
    );
    await tester.pump();
    final resume = find.byTooltip('继续全部任务');
    final pause = find.byTooltip('暂停全部任务');
    expect(resume, findsOneWidget);
    expect(find.text('等待相机重新连接'), findsOneWidget);
    expect(find.text('重连相机'), findsOneWidget);

    await tester.tap(resume);
    await pumpUntil(
      tester,
      () =>
          runtime.queue.isRunning &&
          runtime.queue.jobs.single.state == TransferState.copying,
    );
    await tester.pump();
    expect(pause, findsOneWidget);

    await tester.tap(pause);
    await pumpUntil(
      tester,
      () =>
          !runtime.queue.isRunning &&
          runtime.queue.jobs.single.state == TransferState.interrupted,
    );
    await tester.pump();
    expect(find.textContaining('已暂停'), findsOneWidget);
    expect(resume, findsOneWidget);
    expect(runtime.autoResume, isFalse);

    source.hold = false;
    await tester.tap(resume);
    await pumpUntil(
      tester,
      () =>
          runtime.queue.jobs.single.state == TransferState.completed &&
          !runtime.queue.isRunning,
    );
    await tester.pump();
    expect(find.text('已完成 1 / 1'), findsOneWidget);
    expect(runtime.queue.jobs.single.bytesTransferred, source.bytes.length);
    await closeWithPump(tester);
  });

  testWidgets(
    'queue and detail render in light and dark, portrait and landscape',
    (tester) async {
      final storage = FakeSharedStorage('${root.path}/shared');
      await tester.runAsync(() async {
        await reopen(null, storage: storage);
        await runtime.importFiles('camera-1', [jpeg, raw]);
        await waitCompleted();
      });
      final job = runtime.queue.jobs.firstWhere(
        (item) => item.fileName == jpeg.name,
      );
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final theme in [AppTheme.light, AppTheme.dark]) {
        for (final size in const [
          Size(320, 568),
          Size(568, 320),
          Size(390, 844),
          Size(844, 390),
          Size(668, 1069),
          Size(1069, 668),
          Size(800, 1280),
          Size(1280, 800),
        ]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1;
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: ImportQueueScreen(runtime: runtime),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('已完成 2 / 2'), findsOneWidget);
          expect(find.text('已完成'), findsNWidgets(2));
          final wide = size.width > size.height;
          final tablet = size.shortestSide >= 600;
          final summary = tester.getRect(
            find.byKey(const Key('queue-summary')),
          );
          final list = tester.getRect(
            wide
                ? find.byKey(const Key('queue-list'))
                : find.byKey(ValueKey(job.id)),
          );
          if (wide && !tablet) {
            expect(summary.width, 200);
            expect(list.left, greaterThan(summary.right));
          } else {
            expect(list.top, greaterThanOrEqualTo(summary.bottom));
          }
          if (wide) {
            expect(list.bottom, closeTo(size.height - (tablet ? 12 : 8), 1));
          }
          expect(
            find.byKey(const Key('queue-overall-progress')),
            findsOneWidget,
          );

          await tester.tap(find.text(jpeg.name));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('保存目标'), findsOneWidget);
          final photo = tester.getRect(find.byKey(const Key('detail-photo')));
          if (wide) {
            expect(size.width - photo.right, tablet ? 320 : 236);
            expect(photo.bottom, size.height);
          } else {
            expect(photo.left, tablet ? 24 : 16);
            expect(
              photo.height,
              closeTo(
                (photo.width * (tablet ? 2 / 3 : 3 / 4)).clamp(
                  0,
                  tablet ? 430 : 300,
                ),
                1,
              ),
            );
          }
          expect(find.text('保存位置'), findsOneWidget);
          expect(find.text(job.mediaStoreUri!), findsOneWidget);
          expect(find.text('查看本机照片'), findsOneWidget);
          expect(find.byKey(const Key('detail-reverify')), findsOneWidget);
          expect(find.text('本机 SHA-256'), findsOneWidget);
          expect(find.text(job.checksum!), findsOneWidget);
          await tester.pageBack();
          await tester.pumpAndSettle();
        }
      }
    },
  );

  testWidgets('large text keeps confirmation and job actions reachable', (
    tester,
  ) async {
    final storage = FakeSharedStorage('${root.path}/shared-readable');
    await tester.runAsync(() async {
      await reopen(null, storage: storage);
      await runtime.importFiles('camera-1', [jpeg]);
      await waitCompleted();
    });
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.view.devicePixelRatio = 1;

    for (final size in [const Size(320, 640), const Size(640, 320)]) {
      tester.view.physicalSize = size;
      GalleryImportChoice? choice;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  choice = await showGalleryImportDialog(
                    context,
                    files: [raw],
                    jobs: const [],
                    hasSharedStorage: true,
                  );
                },
                child: const Text('确认导入'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('确认导入'));
      await tester.pumpAndSettle();
      final dismiss = find.byTooltip('取消');
      expect(dismiss.hitTestable(), findsOneWidget);
      await tester.tap(dismiss);
      await tester.pumpAndSettle();
      expect(choice, isNull);
      expect(dismiss, findsNothing);

      await tester.tap(find.text('确认导入'));
      await tester.pumpAndSettle();
      final downloads = find.byKey(
        const ValueKey('import-destination-downloads'),
      );
      await tester.ensureVisible(downloads);
      await tester.pumpAndSettle();
      await tester.tap(downloads);
      await tester.pumpAndSettle();
      final submit = find.text('加入导入队列');
      await tester.ensureVisible(submit);
      await tester.pumpAndSettle();
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(choice?.kind, SharedStorageImportDestination.downloads);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: ImportQueueScreen(runtime: runtime),
        ),
      );
      await tester.pumpAndSettle();
      final job = find.text(jpeg.name);
      await tester.ensureVisible(job);
      await tester.tap(job);
      await tester.pumpAndSettle();
      final openPhoto = find.byKey(const Key('open-local-photo'));
      await tester.ensureVisible(openPhoto);
      await tester.pumpAndSettle();
      expect(openPhoto.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
  });
}
