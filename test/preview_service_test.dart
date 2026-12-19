import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camport/data/dev_log.dart';
import 'package:camport/data/embedded_preview.dart';
import 'package:camport/data/local/thumbnail_disk_cache.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/ports/camera_preview_source.dart';
import 'package:camport/domain/ports/preview_range_source.dart';
import 'package:camport/domain/ports/raw_preview_source.dart';
import 'package:camport/features/gallery/preview_service.dart';
import 'package:camport/features/gallery/thumbnail_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'orientation_fixtures.dart';

CameraFile _file({
  String id = '42',
  String suffix = 'ARW',
  String revision = 'a',
  String storage = 'card',
  int length = 16 * 1024 * 1024,
}) => CameraFile(
  id: id,
  name: 'abc.$suffix',
  extension: suffix,
  format: CameraFileFormat.fromFileName('abc.$suffix'),
  byteLength: length,
  thumbnailKey: revision,
  directory: '$storage/DCIM',
  capturedAt: DateTime(2026, 12, 12),
);

TransferJob _job(CameraFile file, Uint8List bytes) => TransferJob(
  id: 'import',
  cameraId: 'body',
  cameraFileId: file.id,
  sourceVersion: file.thumbnailKey,
  sourceName: file.name,
  sourceDirectory: file.directory,
  sourceCapturedAt: file.capturedAt!.toUtc(),
  checksum: sha256.convert(bytes).toString(),
  destinationPath: 'saved',
  state: TransferState.completed,
  publishState: PublishState.published,
  bytesTransferred: bytes.length,
  totalBytes: bytes.length,
  attemptCount: 1,
);

Uint8List _jpeg({int width = 640, int height = 360}) =>
    img.encodeJpg(img.Image(width: width, height: height));

Uint8List _rawHead(int length, {int offset = 65536, int orientation = 6}) {
  final head = ByteData(8192)
    ..setUint16(0, 0x4949)
    ..setUint16(2, 42, Endian.little)
    ..setUint32(4, 8, Endian.little)
    ..setUint16(8, 3, Endian.little);
  void tag(int pos, int id, int type, int value) {
    head
      ..setUint16(pos, id, Endian.little)
      ..setUint16(pos + 2, type, Endian.little)
      ..setUint32(pos + 4, 1, Endian.little)
      ..setUint32(pos + 8, value, Endian.little);
  }

  tag(10, 0x0112, 3, orientation);
  tag(22, 0x0201, 4, offset);
  tag(34, 0x0202, 4, length);
  return head.buffer.asUint8List();
}

Uint8List _mpfHead(int length, {int kind = 0x010001}) {
  final head = ByteData(8192)
    ..setUint16(0, 0xffd8)
    ..setUint16(2, 0xffe2)
    ..setUint16(4, 64)
    ..setUint32(6, 0x4d504600)
    ..setUint32(10, 0x4d4d002a)
    ..setUint32(14, 8)
    ..setUint16(18, 1)
    ..setUint16(20, 0xb002)
    ..setUint16(22, 7)
    ..setUint32(24, 32)
    ..setUint32(28, 26)
    ..setUint32(52, kind)
    ..setUint32(56, length)
    ..setUint32(60, 65536 - 10);
  return head.buffer.asUint8List();
}

class _Camera implements CameraAdapter, PreviewRangeSource {
  final requests = <String>[];
  final rangedFiles = <String>[];
  final thumbnails = <String>[];
  Completer<void>? gate;
  final segments = <int, Uint8List>{};
  Uint8List? head;
  Uint8List? embedded;
  int received = 0;
  int originalRequests = 0;
  bool missing = false;

  @override
  PreviewRangeReader openPreviewRanges(
    CameraFile file, {
    bool Function()? isNeeded,
  }) => (offset, length) async {
    requests.add('$offset+$length');
    rangedFiles.add(file.id);
    if (gate != null) await gate!.future;
    if (missing) throw CameraFileMissingException(file.id);
    received += length;
    if (segments.containsKey(offset)) return segments[offset];
    if (offset == 0) return head;
    final start = offset - 65536;
    if (embedded == null || start < 0) return null;
    return Uint8List.sublistView(embedded!, start, start + length);
  };

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async {
    thumbnails.add(fileId);
    requests.add('thumbnail');
    return _jpeg(width: 160, height: 120);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #downloadOriginal) originalRequests++;
    return super.noSuchMethod(invocation);
  }
}

class _PrefixCamera extends _Camera implements PreviewPrefixCapability {
  @override
  bool get previewRequiresPrefixRead => true;
}

class _SecondBrand extends _Camera implements CameraPreviewSource {
  String firmware = '1.2';
  CameraFileFormat format = CameraFileFormat.raw;
  Uint8List? large;
  Future<Uint8List?> Function()? compressed;
  List<PreviewMethod> methods = [
    PreviewMethod.cameraJpeg,
    PreviewMethod.largeThumbnail,
  ];

  @override
  PreviewDevice previewDevice(CameraFile file) =>
      (model: 'B', firmware: firmware, mode: 'wifi', format: file.format);

  @override
  List<PreviewMethod> verifiedPreviewMethods(PreviewDevice device) =>
      device == (model: 'B', firmware: '1.2', mode: 'wifi', format: format)
      ? methods
      : [];

  @override
  Future<Uint8List?> requestPreview(
    CameraFile file,
    PreviewMethod method, {
    required int maxEdge,
    required int maxBytes,
  }) async {
    requests.add(method.name);
    if (method == PreviewMethod.cameraJpeg) return compressed?.call();
    return large;
  }
}

class _PrefixSecondBrand extends _SecondBrand
    implements PreviewPrefixCapability {
  @override
  bool get previewRequiresPrefixRead => true;
}

class _RawAndCamera extends _Camera
    implements CameraPreviewSource, RawPreviewSource {
  Uint8List? rawPreview;
  int cameraPreviewRequests = 0;

  @override
  PreviewDevice previewDevice(CameraFile file) =>
      (model: 'R', firmware: '1.0', mode: 'wifi', format: file.format);

  @override
  List<PreviewMethod> verifiedPreviewMethods(PreviewDevice device) => const [];

  @override
  Future<Uint8List?> requestPreview(
    CameraFile file,
    PreviewMethod method, {
    required int maxEdge,
    required int maxBytes,
  }) async {
    cameraPreviewRequests++;
    return null;
  }

  @override
  Future<RawPreview?> loadRawPreview(CameraFile file) async {
    final bytes = rawPreview;
    return bytes == null
        ? null
        : RawPreview(bytes: bytes, quality: RawPreviewQuality.thumbnail);
  }
}

PreviewService _service(
  _Camera camera, {
  ThumbnailDiskCache? disk,
  String namespace = 'storage-a',
  String cameraId = 'body',
  TransferJob? job,
  Future<Uint8List> Function(TransferJob)? read,
  void Function(CameraFile)? missing,
  PairedRawLookup? pairedRawFor,
  int memory = 8 * 1024 * 1024,
}) {
  final thumbnails = ThumbnailRepository(
    adapter: camera,
    namespace: namespace,
    diskCache: disk,
    onFileMissing: missing,
  );
  final service = PreviewService(
    thumbnails: thumbnails,
    cameraId: cameraId,
    pairedRawFor: pairedRawFor,
    jobs: () => [?job],
    readImported: read,
    maxMemoryBytes: memory,
  );
  addTearDown(() {
    service.dispose();
    thumbnails.dispose();
    expect(camera.originalRequests, 0);
  });
  return service;
}

void main() {
  test('embedded RAW preview seeds the queue thumbnail cache', () async {
    final root = await Directory.systemTemp.createTemp('preview-queue-thumb');
    addTearDown(() => root.delete(recursive: true));
    final disk = ThumbnailDiskCache(
      directory: Directory('${root.path}/thumbs'),
    );
    addTearDown(disk.close);
    final embedded = _jpeg(width: 1280, height: 720);
    final camera = _Camera()
      ..head = _rawHead(embedded.length)
      ..embedded = embedded;
    final service = _service(camera, disk: disk);
    final file = _file();
    final preview = await service.loadPreview(
      file,
      priority: PreviewPriority.current,
      isNeeded: () => true,
    );
    expect(preview?.source, PreviewOrigin.embedded);
    final key = ThumbnailDiskCache.keyFor(
      'storage-a',
      file.id,
      file.thumbnailKey,
      file.byteLength,
      file.capturedAt,
    );
    Uint8List? queued;
    for (var attempt = 0; attempt < 200 && queued == null; attempt++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      queued = await disk.read(key);
    }
    expect(queued, isNotNull);
    final decoded = img.decodeJpg(queued!);
    expect(decoded, isNotNull);
    expect(decoded!.width, lessThanOrEqualTo(CameraAdapter.maxThumbnailEdge));
    expect(decoded.height, lessThanOrEqualTo(CameraAdapter.maxThumbnailEdge));
    expect(camera.originalRequests, 0);
  });

  test(
    'rapid swipes discard queued pages and stop after the active header',
    () async {
      final gate = Completer<void>();
      final bytes = _jpeg();
      final camera = _Camera()
        ..gate = gate
        ..head = _rawHead(bytes.length)
        ..embedded = bytes;
      final service = _service(camera);
      var current = 0;
      Future<PreviewImage?> show(int index) => service.loadPreview(
        _file(id: '$index'),
        priority: PreviewPriority.current,
        isNeeded: () => current == index,
      );
      final requests = [show(0)];
      for (var index = 1; index <= 12; index++) {
        await Future<void>.delayed(Duration.zero);
        current = index;
        requests.add(show(index));
      }
      await Future<void>.delayed(Duration.zero);
      expect(camera.rangedFiles, ['0']);
      gate.complete();
      final results = await Future.wait(requests);
      expect(results.take(12), everyElement(isNull));
      expect(results.last?.source, PreviewOrigin.embedded);
      expect(camera.rangedFiles, ['0', '12', '12']);
      expect(camera.thumbnails, isEmpty);
    },
  );

  test('a promoted prefetch keeps the shared RAW in flight', () async {
    final gate = Completer<void>();
    final bytes = _jpeg();
    final raw = _file();
    final camera = _Camera()
      ..gate = gate
      ..head = _rawHead(bytes.length)
      ..embedded = bytes;
    final service = _service(camera, pairedRawFor: (_) => raw);
    var nearby = true;
    final prefetch = service.loadPreview(
      _file(id: 'jpeg', suffix: 'JPG'),
      priority: PreviewPriority.nearby,
      isNeeded: () => nearby,
    );
    await Future<void>.delayed(Duration.zero);
    expect(camera.rangedFiles, [raw.id]);
    nearby = false;
    final current = service.loadPreview(raw, priority: PreviewPriority.current);
    gate.complete();
    expect(await prefetch, isNull);
    expect((await current)?.source, PreviewOrigin.embedded);
    expect(camera.rangedFiles, [raw.id, raw.id]);
    expect(camera.thumbnails, isEmpty);
  });

  test('current photo overtakes other queued nearby previews', () async {
    final gate = Completer<void>();
    final camera = _Camera()..gate = gate;
    final service = _service(camera);
    final busy = service.loadPreview(
      _file(id: 'busy'),
      priority: PreviewPriority.nearby,
    );
    await Future<void>.delayed(Duration.zero);
    final nearby = service.loadPreview(
      _file(id: 'nearby'),
      priority: PreviewPriority.nearby,
    );
    final current = service.loadPreview(
      _file(id: 'current'),
      priority: PreviewPriority.current,
    );
    await Future<void>.delayed(Duration.zero);
    gate.complete();
    await Future.wait([busy, nearby, current]);
    expect(camera.rangedFiles, ['busy', 'current', 'nearby']);
  });

  test(
    'prefix-only JPEG skips MPF expansion and shows its thumbnail',
    () async {
      final bytes = _jpeg();
      final camera = _PrefixCamera()
        ..head = _mpfHead(bytes.length)
        ..embedded = bytes;
      final file = _file(suffix: 'JPG');
      final preview = await _service(camera).loadPreview(file);
      expect(preview?.source, PreviewOrigin.thumbnail);
      expect(preview?.quality, PreviewQuality.thumbnail);
      expect(camera.requests, ['thumbnail']);
      expect(camera.thumbnails, [file.id]);
      expect(camera.received, 0);
    },
  );

  test(
    'JPEG and RAW share one rotated preview in flight and on disk',
    () async {
      final directory = await Directory.systemTemp.createTemp('paired-preview');
      final disk = ThumbnailDiskCache(directory: directory);
      addTearDown(() async {
        await disk.close();
        await directory.delete(recursive: true);
      });
      final raw = _file();
      final jpeg = _file(id: 'jpg', suffix: 'JPG', length: 1024);
      final image = quadrants(width: 480, height: 320);
      final bytes = img.encodeJpg(image..exif.imageIfd.orientation = 6);
      final camera = _Camera()
        ..head = _rawHead(bytes.length)
        ..embedded = bytes;
      PreviewService open() =>
          _service(camera, disk: disk, pairedRawFor: (_) => raw);
      final service = open();
      final previews = await Future.wait([
        service.loadPreview(jpeg),
        service.loadPreview(raw),
        service.loadPreview(jpeg),
      ]);
      expect(previews.first?.source, PreviewOrigin.pairedRaw);
      expect(previews.first?.quality, PreviewQuality.embeddedPreview);
      expect(previews.first?.version, service.versionFor(jpeg));
      expect(previews[1]?.source, PreviewOrigin.embedded);
      expect(previews[1]?.version, previewFileVersion(raw));
      expect(previews.first?.bytes, same(previews[1]?.bytes));
      expect(previews.first, same(previews.last));
      expect((previews.first?.width, previews.first?.height), (320, 480));
      expect(service.cached(jpeg)?.source, PreviewOrigin.pairedRaw);
      expect(service.cached(raw)?.source, PreviewOrigin.embedded);
      expect((await open().loadPreview(jpeg))?.source, PreviewOrigin.pairedRaw);
      expect((await open().loadPreview(raw))?.source, PreviewOrigin.embedded);
      expect(camera.rangedFiles, [raw.id, raw.id]);
      expect(camera.received, 8192 + bytes.length);
      await service.loadPreview(jpeg, maxEdge: 240);
      expect(camera.rangedFiles, hasLength(4));
    },
  );

  test(
    'RAW miss, corruption and budget failure fall back to JPEG and retry',
    () async {
      final jpeg = _file(id: 'jpg', suffix: 'JPG');
      final raw = _file(length: 131072);
      final removed = <CameraFile>[];
      final camera = _Camera()..missing = true;
      final service = _service(
        camera,
        pairedRawFor: (_) => raw,
        missing: removed.add,
      );
      expect(
        (await service.loadPreview(jpeg))?.source,
        PreviewOrigin.thumbnail,
      );
      expect(removed, isEmpty);
      expect(camera.thumbnails, [jpeg.id]);
      camera
        ..missing = false
        ..head = _rawHead(40000);
      expect(
        (await service.loadPreview(jpeg))?.source,
        PreviewOrigin.thumbnail,
      );
      expect(camera.received, 8192);
      camera.head = Uint8List(8192);
      expect(
        (await service.loadPreview(jpeg))?.source,
        PreviewOrigin.thumbnail,
      );
      final bytes = _jpeg();
      camera
        ..head = _rawHead(bytes.length, orientation: 1)
        ..embedded = bytes;
      final recovered = await service.loadPreview(jpeg);
      expect(recovered?.source, PreviewOrigin.pairedRaw);
      expect((recovered?.width, recovered?.height), (640, 360));
      expect(camera.rangedFiles.toSet(), {raw.id});
    },
  );

  test('a late RAW cannot replace a newer pair or survive removal', () async {
    final jpeg = _file(id: 'jpg', suffix: 'JPG');
    CameraFile? raw = _file();
    final bytes = _jpeg();
    final gate = Completer<void>();
    final camera = _Camera()
      ..gate = gate
      ..head = _rawHead(bytes.length)
      ..embedded = bytes;
    final service = _service(camera, pairedRawFor: (_) => raw);
    final old = service.loadPreview(jpeg);
    await Future<void>.delayed(Duration.zero);
    expect(camera.requests, ['0+8192']);
    raw = _file(revision: 'b');
    camera.gate = null;
    final fresh = await service.loadPreview(jpeg);
    expect(fresh?.source, PreviewOrigin.pairedRaw);
    gate.complete();
    expect(await old, isNull);
    expect(service.cached(jpeg)?.version, fresh?.version);
    raw = null;
    expect(service.cached(jpeg), isNull);
    expect((await service.loadPreview(jpeg))?.source, PreviewOrigin.thumbnail);
    expect(camera.rangedFiles.last, jpeg.id);
  });

  test(
    'verified local PNG and JPEG rotate once without camera traffic',
    () async {
      for (final suffix in ['PNG', 'JPG']) {
        final bytes = suffix == 'PNG' ? portraitPng() : portraitJpeg();
        final file = _file(suffix: suffix, length: bytes.length);
        final camera = _Camera();
        final job = _job(file, bytes);
        var reads = 0;
        final service = _service(
          camera,
          job: job,
          read: (_) async {
            reads++;
            return bytes;
          },
        );
        final preview = (await service.loadPreview(file, maxEdge: 60))!;
        expect(preview.source, PreviewOrigin.imported);
        expect((preview.width, preview.height), (40, 60));
        expect(preview.format, CameraFileFormat.jpeg);
        expect(preview.version, previewFileVersion(file));
        expect(sha256.convert(bytes).toString(), job.checksum);
        expect(await service.loadPreview(file, maxEdge: 60), same(preview));
        expect(reads, 1);
        expect(camera.requests, isEmpty);
      }
    },
  );

  test('stale, missing and same-size modified imports fall through', () async {
    final bytes = portraitPng();
    final file = _file(suffix: 'PNG', length: bytes.length);
    final camera = _Camera();
    final job = _job(file, bytes);
    for (final read in <Future<Uint8List> Function(TransferJob)>[
      (_) async => throw const FileSystemException(),
      (_) async => Uint8List.fromList(bytes)..last = 0,
    ]) {
      final service = _service(camera, job: job, read: read);
      expect(
        (await service.loadPreview(file))?.source,
        PreviewOrigin.thumbnail,
      );
    }
    var reads = 0;
    final service = _service(
      camera,
      job: job,
      read: (_) async {
        reads++;
        return bytes;
      },
    );
    for (final other in [
      _file(suffix: 'PNG', length: bytes.length, revision: 'b'),
      _file(suffix: 'PNG', length: bytes.length, storage: 'swapped'),
    ]) {
      expect(
        (await service.loadPreview(other))?.source,
        PreviewOrigin.thumbnail,
      );
    }
    expect(reads, 0);
  });

  test('P2 requests coalesce, transient misses recover and resizing never upscales', () async {
    final gate = Completer<Uint8List?>();
    final camera = _SecondBrand()..compressed = () => gate.future;
    final service = _service(camera);
    final file = _file();
    final calls = List.generate(8, (_) => service.loadPreview(file));
    gate.complete(_jpeg(width: 3072, height: 1536));
    final results = await Future.wait(calls);
    expect(camera.requests, ['cameraJpeg']);
    expect(results.every((value) => identical(value, results.first)), isTrue);
    final photo = results.first!;
    expect(photo.source, PreviewOrigin.cameraJpeg);
    expect((photo.width, photo.height), (2048, 1024));
    expect(photo.bytes.length, lessThan(file.byteLength));
    camera.compressed = () async => throw TimeoutException('transient');
    final replaced = _file(revision: 'b');
    expect(
      (await service.loadPreview(replaced))?.source,
      PreviewOrigin.thumbnail,
    );
    camera.compressed = () async => _jpeg();
    expect((await service.loadPreview(replaced))?.width, 640);
    expect(camera.requests.where((name) => name == 'cameraJpeg'), hasLength(3));
  });

  test('verified camera JPEG preview loads directly without range reads or thumbnail', () async {
    final bytes = _jpeg(width: 800, height: 600);
    final camera = _SecondBrand()
      ..format = CameraFileFormat.jpeg
      ..compressed = () async => bytes;
    final file = _file(suffix: 'JPG');
    final service = _service(camera);
    final preview = (await service.loadPreview(file))!;

    expect(preview.source, PreviewOrigin.cameraJpeg);
    expect(preview.quality, PreviewQuality.compressed);
    expect((preview.width, preview.height), (800, 600));
    expect(camera.requests, ['cameraJpeg']);
    expect(camera.rangedFiles, isEmpty);
    expect(camera.thumbnails, isEmpty);
    expect(camera.received, 0);
    expect(await service.loadPreview(file), same(preview));
    expect(camera.requests, ['cameraJpeg']);
  });

  test('paired RAW preview wins over camera JPEG and failing RAW falls back to camera JPEG', () async {
    final raw = _file();
    final rawBytes = _jpeg();
    final camera = _SecondBrand()
      ..format = CameraFileFormat.jpeg
      ..head = _rawHead(rawBytes.length)
      ..embedded = rawBytes
      ..compressed = () async =>
          throw StateError('camera JPEG should not be requested');
    final preview = (await _service(
      camera,
      pairedRawFor: (_) => raw,
    ).loadPreview(_file(id: 'jpg', suffix: 'JPG')))!;

    expect(preview.source, PreviewOrigin.pairedRaw);
    expect(preview.quality, PreviewQuality.embeddedPreview);
    expect(camera.rangedFiles, [raw.id, raw.id]);
    expect(camera.requests, isNot(contains('cameraJpeg')));
    expect(camera.thumbnails, isEmpty);

    final fallbackBytes = _jpeg(width: 800, height: 600);
    final failing = _SecondBrand()
      ..format = CameraFileFormat.jpeg
      ..head = Uint8List(8192)
      ..compressed = () async => fallbackBytes;
    final fallback = (await _service(
      failing,
      pairedRawFor: (_) => raw,
    ).loadPreview(_file(id: 'jpg-fallback', suffix: 'JPG', revision: 'b')))!;

    expect(fallback.source, PreviewOrigin.cameraJpeg);
    expect(fallback.quality, PreviewQuality.compressed);
    expect((fallback.width, fallback.height), (800, 600));
    expect(failing.rangedFiles, [raw.id]);
    expect(
      failing.requests.where((name) => name == 'cameraJpeg'),
      hasLength(1),
    );
    expect(failing.thumbnails, isEmpty);
  });

  test('camera JPEG failure, timeout, corruption and over-budget fall back to thumbnail', () async {
    final cases = <(String, Future<Uint8List?> Function(), int)>[
      ('missing', () async => null, 16 * 1024 * 1024),
      (
        'error',
        () async => throw StateError('camera preview unavailable'),
        16 * 1024 * 1024,
      ),
      (
        'timeout',
        () async => throw TimeoutException('camera preview timed out'),
        16 * 1024 * 1024,
      ),
      (
        'corrupt',
        () async => Uint8List.fromList([0xff, 0xd8, 1, 2, 3]),
        16 * 1024 * 1024,
      ),
      ('over budget', () async => _jpeg(width: 640, height: 360), 64),
    ];
    for (final (label, compressed, length) in cases) {
      final camera = _SecondBrand()
        ..format = CameraFileFormat.jpeg
        ..methods = [PreviewMethod.cameraJpeg]
        ..compressed = compressed;
      final file = _file(suffix: 'JPG', length: length);
      final preview = await _service(camera).loadPreview(file);

      expect(preview?.source, PreviewOrigin.thumbnail, reason: label);
      expect(preview?.quality, PreviewQuality.thumbnail, reason: label);
      final expectedRequests = length < 512
          ? ['cameraJpeg', 'thumbnail']
          : ['cameraJpeg', '0+8192', 'thumbnail'];
      final expectedRangeFiles = length < 512 ? <String>[] : [file.id];
      expect(camera.requests, expectedRequests, reason: label);
      expect(camera.rangedFiles, expectedRangeFiles, reason: label);
    }
  });

  test('prefix-only JPEG with failing camera preview skips MPF and shows thumbnail', () async {
    final bytes = _jpeg();
    final camera = _PrefixSecondBrand()
      ..format = CameraFileFormat.jpeg
      ..methods = [PreviewMethod.cameraJpeg]
      ..head = _mpfHead(bytes.length)
      ..embedded = bytes
      ..compressed = () async => throw TimeoutException('unavailable');
    final file = _file(suffix: 'JPG');
    final preview = await _service(camera).loadPreview(file);

    expect(preview?.source, PreviewOrigin.thumbnail);
    expect(preview?.quality, PreviewQuality.thumbnail);
    expect(camera.requests, ['cameraJpeg', 'thumbnail']);
    expect(camera.rangedFiles, isEmpty);
    expect(camera.received, 0);
    expect(camera.thumbnails, [file.id]);
  });

  test(
    'random-access JPEG retains MPF fallback when camera preview is unverified',
    () async {
      final bytes = _jpeg();
      final camera = _SecondBrand()
        ..format = CameraFileFormat.jpeg
        ..firmware = 'unverified'
        ..head = _mpfHead(bytes.length)
        ..embedded = bytes;
      final preview = await _service(camera).loadPreview(_file(suffix: 'JPG'));

      expect(preview?.source, PreviewOrigin.embedded);
      expect(preview?.quality, PreviewQuality.embeddedPreview);
      expect(camera.requests, ['0+8192', '65536+${bytes.length}']);
      expect(camera.thumbnails, isEmpty);
    },
  );

  test(
    'second brand honors verified ordering and unknown firmware stays unknown',
    () async {
      final camera = _SecondBrand()
        ..large = _jpeg()
        ..compressed = () async => Uint8List(4);
      final service = _service(camera);
      final large = (await service.loadPreview(_file()))!;
      expect(camera.requests, ['cameraJpeg', 'largeThumbnail']);
      expect(large.source, PreviewOrigin.largeThumbnail);
      expect(large.quality, PreviewQuality.thumbnail);
      camera.requests.clear();
      camera.methods = [PreviewMethod.largeThumbnail, PreviewMethod.cameraJpeg];
      await service.loadPreview(_file(), maxEdge: 500);
      expect(camera.requests, ['largeThumbnail']);
      camera.requests.clear();
      camera.firmware = 'unknown';
      await service.loadPreview(_file(revision: 'c'));
      expect(camera.requests, ['0+8192', 'thumbnail']);
    },
  );

  test(
    'a failing remote method falls back to the next verified method',
    () async {
      final camera = _SecondBrand();
      camera
        ..large = _jpeg(width: 800, height: 600)
        ..compressed = () async => throw StateError('camera jpeg unavailable');
      final preview = await _service(camera).loadPreview(_file());

      expect(preview?.source, PreviewOrigin.largeThumbnail);
      expect(camera.requests, ['cameraJpeg', 'largeThumbnail']);
    },
  );

  test(
    'remote method failures emit a structured warning in verbose mode',
    () async {
      final output = <Map<String, Object?>>[];
      final previous = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        final start = message?.indexOf(DiagnosticEvent.prefix) ?? -1;
        if (start >= 0) {
          output.add(
            jsonDecode(
              message!.substring(start + DiagnosticEvent.prefix.length),
            ) as Map<String, Object?>,
          );
          return;
        }
        previous(message, wrapWidth: wrapWidth);
      };
      try {
        final camera = _SecondBrand();
        camera
          ..large = _jpeg(width: 800, height: 600)
          ..compressed = () async =>
              throw StateError('camera jpeg unavailable');
        final preview = await _service(camera).loadPreview(_file());
        expect(preview?.source, PreviewOrigin.largeThumbnail);

        final stages = output.where((event) {
          final fields = event['fields'];
          return event['event'] == DiagnosticEvents.previewStage &&
              fields is Map &&
              fields['stage'] == 'remote_method';
        }).toList();
        final failed = stages.firstWhere((event) {
          final fields = event['fields']! as Map<String, Object?>;
          return fields['method'] == 'cameraJpeg' &&
              fields['result'] == 'error';
        });
        expect(failed['status'], 'error');
        expect(failed['level'], 'warning');
        final fields = failed['fields']! as Map<String, Object?>;
        expect(fields['stage'], 'remote_method');
        expect(fields['ranges'], 0);
        final error = failed['error']! as Map<String, Object?>;
        expect(error['stage'], 'remote_method');
        expect(error['error_type'], 'StateError');
        expect(error['error_code'], 'state');
        expect(
          stages.any((event) {
            final next = event['fields']! as Map<String, Object?>;
            return next['method'] == 'largeThumbnail' &&
                next['result'] == 'hit';
          }),
          isTrue,
        );
      } finally {
        debugPrint = previous;
      }
    },
    skip: !DiagnosticConfig.verbose
        ? 'requires CAMPORT_VERBOSE_LOG=true'
        : false,
  );

  test(
    'slow remote methods include the slow threshold in verbose mode',
    () async {
      final output = <Map<String, Object?>>[];
      final previous = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        final start = message?.indexOf(DiagnosticEvent.prefix) ?? -1;
        if (start >= 0) {
          output.add(
            jsonDecode(
              message!.substring(start + DiagnosticEvent.prefix.length),
            ) as Map<String, Object?>,
          );
          return;
        }
        previous(message, wrapWidth: wrapWidth);
      };
      try {
        final camera = _SecondBrand()
          ..compressed = () async {
            await Future<void>.delayed(const Duration(milliseconds: 800));
            return _jpeg();
          };
        await _service(camera).loadPreview(_file());
        final slow = output.singleWhere((event) {
          final fields = event['fields'];
          return event['event'] == DiagnosticEvents.previewStage &&
              fields is Map &&
              fields['stage'] == 'remote_method' &&
              fields['method'] == 'cameraJpeg';
        });
        final fields = slow['fields']! as Map<String, Object?>;
        expect(fields['slow'], isTrue);
        expect(fields['threshold_ms'], 750);
      } finally {
        debugPrint = previous;
      }
    },
    skip: !DiagnosticConfig.verbose
        ? 'requires CAMPORT_VERBOSE_LOG=true'
        : false,
  );

  test(
    'RAW fallback is not blocked by an adapter without verified methods',
    () async {
      final camera = _RawAndCamera()
        ..rawPreview = _jpeg(width: 800, height: 600);
      final result = await _service(camera).loadPreview(_file());

      expect(result?.source, PreviewOrigin.largeThumbnail);
      expect((result?.width, result?.height), (800, 600));
      expect(camera.cameraPreviewRequests, 0);
    },
  );

  test(
    'RAW TIFF and JPEG MPF read only the header and embedded JPEG',
    () async {
      final bytes = _jpeg();
      for (final raw in [true, false]) {
        final camera = _Camera()
          ..head = raw ? _rawHead(bytes.length) : _mpfHead(bytes.length)
          ..embedded = bytes;
        final file = _file(suffix: raw ? 'ARW' : 'JPG');
        final service = _service(camera);
        final preview = (await service.loadPreview(file))!;
        expect(preview.source, PreviewOrigin.embedded);
        expect(preview.quality, PreviewQuality.embeddedPreview);
        expect((preview.width, preview.height), raw ? (360, 640) : (640, 360));
        expect(camera.requests, ['0+8192', '65536+${bytes.length}']);
        expect(camera.received, 8192 + bytes.length);
        expect(camera.received, lessThan(file.byteLength ~/ 4));
      }
    },
  );

  test(
    'JPEG finds the MPF after long Exif and XMP segments and rotates once',
    () async {
      const xmpOffset = 48041;
      const mpfOffset = 105389;
      const previewOffset = 14659072;
      final jpeg = _jpeg();
      final head = ByteData(8192)
        ..setUint16(0, 0xffd8)
        ..setUint16(2, 0xffe1)
        ..setUint16(4, xmpOffset - 4)
        ..setUint32(6, 0x45786966);
      head.buffer.asUint8List().setRange(
        12,
        62,
        _rawHead(9001, orientation: 8),
      );
      final xmp = ByteData(8192)
        ..setUint16(0, 0xffe1)
        ..setUint16(2, mpfOffset - xmpOffset - 2)
        ..setUint32(4, 0x68747470);
      final mpf = Uint8List(8192)
        ..setRange(0, 66, _mpfHead(jpeg.length, kind: 0x40010002), 2);
      ByteData.sublistView(mpf).setUint32(58, previewOffset - mpfOffset - 8);
      final camera = _Camera()..head = head.buffer.asUint8List();
      camera.segments.addAll({
        xmpOffset: xmp.buffer.asUint8List(),
        mpfOffset: mpf,
        previewOffset: jpeg,
      });
      final preview = await _service(
        camera,
      ).loadPreview(_file(suffix: 'JPG', length: previewOffset + jpeg.length));
      expect(preview?.source, PreviewOrigin.embedded);
      expect((preview?.width, preview?.height), (360, 640));
      expect(camera.requests, [
        '0+8192',
        '$xmpOffset+8192',
        '$mpfOffset+8192',
        '$previewOffset+${jpeg.length}',
      ]);
      expect(camera.originalRequests, 0);
    },
  );

  test(
    'embedded orientation overrides outer orientation without double rotation',
    () async {
      final image = quadrants(width: 480, height: 320);
      final bytes = img.encodeJpg(image..exif.imageIfd.orientation = 6);
      final camera = _Camera()
        ..head = _rawHead(bytes.length)
        ..embedded = bytes;
      final result = (await _service(camera).loadPreview(_file()))!;
      expect((result.width, result.height), (320, 480));
      final decoded = img.decodeJpg(result.bytes)!;
      expect(decoded.getPixel(5, 5).r, closeTo(160, 5));
    },
  );

  test('invalid offsets, cumulative excess, short reads and non-preview MPF stop early', () async {
    for (final head in [
      _rawHead(500, offset: 0xffffffff),
      _rawHead(500, offset: 4),
      _rawHead(EmbeddedPreviewReader.maxBytes),
      _rawHead(0),
      Uint8List(20),
      _mpfHead(400, kind: 0x030000),
    ]) {
      final camera = _Camera()..head = head;
      final file = _file(suffix: head.first == 0xff ? 'JPG' : 'ARW');
      final result = await _service(camera).loadPreview(file);
      expect(result?.quality, PreviewQuality.thumbnail);
      expect(camera.requests, ['0+8192', 'thumbnail']);
    }
    final small = _Camera()..head = _rawHead(9000);
    await _service(small).loadPreview(_file(length: 32768));
    expect(small.received, 8192);
  });

  test(
    'chunks respect per-read and total caps and never decode RAW as an image',
    () async {
      final payload = Uint8List(EmbeddedPreviewReader.chunkSize + 1234);
      payload.setAll(0, [0xff, 0xd8]);
      final camera = _Camera()
        ..head = _rawHead(payload.length)
        ..embedded = payload;
      final result = await _service(camera).loadPreview(_file());
      expect(camera.requests, [
        '0+8192',
        '65536+262144',
        '327680+1234',
        'thumbnail',
      ]);
      expect(camera.received, lessThan(EmbeddedPreviewReader.maxBytes));
      expect(result?.source, PreviewOrigin.thumbnail);
    },
  );

  test(
    'confirmed missing object goes to synchronization without further requests',
    () async {
      final removed = <CameraFile>[];
      final camera = _Camera()..missing = true;
      final service = _service(camera, missing: removed.add);
      final file = _file();
      expect(await service.loadPreview(file), isNull);
      expect(camera.requests, ['0+8192']);
      expect(removed, [file]);
    },
  );

  test(
    'disk hits preserve provenance and isolate camera, card, version and edge',
    () async {
      final directory = await Directory.systemTemp.createTemp('preview-test');
      final disk = ThumbnailDiskCache(directory: directory);
      addTearDown(() async {
        await disk.close();
        await directory.delete(recursive: true);
      });
      final camera = _SecondBrand()..compressed = () async => _jpeg();
      final file = _file();
      final original = _service(camera, disk: disk, memory: 1);
      await original.loadPreview(file);
      expect(original.cached(file), isNull);
      final reopened = _service(camera, disk: disk);
      expect(
        (await reopened.loadPreview(file))?.source,
        PreviewOrigin.cameraJpeg,
      );
      expect(camera.requests, ['cameraJpeg']);
      await _service(camera, disk: disk, cameraId: 'other').loadPreview(file);
      await _service(camera, disk: disk, namespace: 'card-b').loadPreview(file);
      await reopened.loadPreview(_file(revision: 'replacement'));
      await reopened.loadPreview(file, maxEdge: 500);
      expect(camera.requests, List.filled(5, 'cameraJpeg'));
    },
  );
}
