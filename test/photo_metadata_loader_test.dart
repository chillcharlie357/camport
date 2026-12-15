import 'dart:async';

import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/ports/preview_range_source.dart';
import 'package:camport/features/gallery/photo_metadata_loader.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'exif_metadata_fixtures.dart';

CameraFile _photo(
  String id,
  String name, {
  int megabytes = 20,
  DateTime? capturedAt,
  String? directory,
}) => CameraFile(
  id: id,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: megabytes * 1024 * 1024,
  capturedAt: capturedAt ?? DateTime(2026, 11, 12, 16, 32),
  thumbnailKey: '$id-v1',
  directory: directory ?? 'card/DCIM',
);

final class _RangeCamera implements CameraAdapter, PreviewRangeSource {
  final heads = <String, Uint8List?>{};
  final pendingReads = <String, Completer<Uint8List?>>{};
  final rangeRequests = <String>[];
  int originalRequests = 0;
  bool throwOnRead = false;

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: const []);

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async => null;

  @override
  Stream<Never> downloadOriginal(String id, String destination) {
    originalRequests++;
    throw StateError('Metadata must never download originals');
  }

  @override
  PreviewRangeReader openPreviewRanges(
    CameraFile file, {
    bool Function()? isNeeded,
  }) => (offset, length) async {
    rangeRequests.add('${file.id}@$offset+$length');
    final pending = pendingReads[file.id];
    if (pending != null) return pending.future;
    if (throwOnRead) throw StateError('read failed');
    return heads[file.id];
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _PlainCamera implements CameraAdapter {
  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: const []);

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async => null;

  @override
  Stream<Never> downloadOriginal(String id, String destination) {
    throw StateError('Metadata must never download originals');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test(
    'reads one bounded header of the current original and parses it',
    () async {
      final camera = _RangeCamera();
      final file = _photo('jpeg', 'DSC_0042.JPG');
      camera.heads[file.id] = realisticJpegExif();
      final loader = PhotoMetadataLoader(adapter: camera);

      final metadata = await loader.load(file);

      expect(metadata, isNotNull);
      expect(metadata!.focalLengthLabel, '35 mm');
      expect(metadata.apertureLabel, 'ƒ/8');
      expect(metadata.exposureTimeLabel, '1/250 s');
      expect(metadata.isoLabel, 'ISO 200');
      expect(metadata.resolutionLabel, '6000 × 4000');
      expect(camera.rangeRequests, ['jpeg@0+65536']);
      expect(camera.originalRequests, 0);
    },
  );

  test('caps the header request for a small file', () async {
    final camera = _RangeCamera();
    final file = CameraFile(
      id: 'tiny',
      name: 'TINY.JPG',
      extension: 'JPG',
      format: CameraFileFormat.jpeg,
      byteLength: 1000,
      thumbnailKey: 'tiny-v1',
    );
    camera.heads[file.id] = realisticJpegExif();
    final loader = PhotoMetadataLoader(adapter: camera);

    await loader.load(file);

    final request = camera.rangeRequests.single;
    expect(request, startsWith('tiny@0+'));
    final length = int.parse(request.split('+').last);
    expect(length, greaterThan(0));
    expect(length, lessThanOrEqualTo(1000));
    expect(length, lessThanOrEqualTo(65536));
    expect(camera.originalRequests, 0);
  });

  test(
    'caches by file version and refreshes when the version changes',
    () async {
      final camera = _RangeCamera();
      final file = _photo('jpeg', 'DSC_0042.JPG');
      camera.heads[file.id] = realisticJpegExif();
      final loader = PhotoMetadataLoader(adapter: camera);

      final first = await loader.load(file);
      final second = await loader.load(file);
      expect(identical(first, second), isTrue);
      expect(camera.rangeRequests, hasLength(1));

      final refreshed = CameraFile(
        id: file.id,
        name: file.name,
        extension: file.extension,
        format: file.format,
        byteLength: file.byteLength + 1,
        capturedAt: file.capturedAt,
        thumbnailKey: 'jpeg-v2',
        directory: file.directory,
      );
      camera.heads[file.id] = buildTiff(
        ifd0: standardIfd0(),
        exif: standardExif(iso: 800),
      );
      final third = await loader.load(refreshed);
      expect(third?.isoLabel, 'ISO 800');
      expect(camera.rangeRequests, hasLength(2));
      expect(camera.originalRequests, 0);
    },
  );

  test('keeps JPEG and paired RAW metadata isolated', () async {
    final camera = _RangeCamera();
    final jpeg = _photo('jpeg', 'PAIR.JPG');
    final raw = _photo('raw', 'PAIR.ARW', megabytes: 24);
    camera.heads[jpeg.id] = realisticJpegExif();
    camera.heads[raw.id] = buildTiff(
      ifd0: standardIfd0(model: 'ILCE-7M4'),
      exif: standardExif(
        iso: 1600,
        focalLength: (70, 1),
        pixelWidth: 7008,
        pixelHeight: 4672,
      ),
      gps: standardGps(
        latitudeRef: 'S',
        latitude: [(33, 1), (52, 1), (0, 1)],
        longitudeRef: 'W',
        longitude: [(151, 1), (12, 1), (0, 1)],
      ),
    );
    final loader = PhotoMetadataLoader(adapter: camera);

    final jpegMetadata = await loader.load(jpeg);
    final rawMetadata = await loader.load(raw);

    expect(jpegMetadata?.cameraBodyLabel, 'SONY ILCE-6400');
    expect(jpegMetadata?.isoLabel, 'ISO 200');
    expect(jpegMetadata?.resolutionLabel, '6000 × 4000');
    expect(jpegMetadata?.gpsLabel, '46.6943° N, 12.0854° E');
    expect(rawMetadata?.cameraBodyLabel, 'SONY ILCE-7M4');
    expect(rawMetadata?.isoLabel, 'ISO 1600');
    expect(rawMetadata?.resolutionLabel, '7008 × 4672');
    expect(rawMetadata?.gpsLabel, '33.8667° S, 151.2000° W');
    expect(camera.rangeRequests, ['jpeg@0+65536', 'raw@0+65536']);
    expect(camera.originalRequests, 0);
  });

  test(
    'returns null for missing or corrupt headers without logging coordinates',
    () async {
      final camera = _RangeCamera();
      final missing = _photo('missing', 'MISSING.JPG');
      final corrupt = _photo('corrupt', 'CORRUPT.JPG');
      camera.heads[missing.id] = null;
      camera.heads[corrupt.id] = Uint8List.fromList([1, 2, 3, 4]);
      final loader = PhotoMetadataLoader(adapter: camera);
      final previousDebugPrint = debugPrint;
      final logs = <String>[];
      debugPrint = (message, {wrapWidth}) {
        if (message != null) logs.add(message);
      };
      try {
        expect(await loader.load(missing), isNull);
        expect(await loader.load(corrupt), isNull);
        expect(await loader.load(corrupt), isNull);
      } finally {
        debugPrint = previousDebugPrint;
      }
      expect(logs, isEmpty);
      expect(camera.rangeRequests, ['missing@0+65536', 'corrupt@0+65536']);
      expect(camera.originalRequests, 0);
    },
  );

  test('reads a valid header without logging coordinates', () async {
    final camera = _RangeCamera();
    final file = _photo('jpeg', 'DSC_0042.JPG');
    camera.heads[file.id] = realisticJpegExif();
    final loader = PhotoMetadataLoader(adapter: camera);
    final previousDebugPrint = debugPrint;
    final logs = <String>[];
    debugPrint = (message, {wrapWidth}) {
      if (message != null) logs.add(message);
    };
    try {
      final metadata = await loader.load(file);
      expect(metadata?.gpsLabel, '46.6943° N, 12.0854° E');
    } finally {
      debugPrint = previousDebugPrint;
    }
    expect(
      logs.where(
        (entry) =>
            entry.contains('46.69') ||
            entry.contains('12.08') ||
            entry.contains('latitude') ||
            entry.contains('longitude'),
      ),
      isEmpty,
    );
  });

  test('swallows range failures and avoids duplicate reads', () async {
    final camera = _RangeCamera()..throwOnRead = true;
    final file = _photo('jpeg', 'DSC_0042.JPG');
    final loader = PhotoMetadataLoader(adapter: camera);

    expect(await loader.load(file), isNull);
    expect(await loader.load(file), isNull);
    expect(camera.rangeRequests, ['jpeg@0+65536']);
    expect(camera.originalRequests, 0);
  });

  test('returns null when the session has no bounded range source', () async {
    final loader = PhotoMetadataLoader(adapter: _PlainCamera());
    expect(await loader.load(_photo('jpeg', 'DSC_0042.JPG')), isNull);
  });

  test('skips the read when metadata is no longer needed', () async {
    final camera = _RangeCamera();
    final file = _photo('jpeg', 'DSC_0042.JPG');
    camera.heads[file.id] = realisticJpegExif();
    final loader = PhotoMetadataLoader(adapter: camera);

    expect(await loader.load(file, isNeeded: () => false), isNull);
    expect(camera.rangeRequests, isEmpty);
    expect(camera.originalRequests, 0);
  });

  test('discards a stale read and retries when needed again', () async {
    final camera = _RangeCamera();
    final file = _photo('jpeg', 'DSC_0042.JPG');
    final pending = Completer<Uint8List?>();
    camera.pendingReads[file.id] = pending;
    final loader = PhotoMetadataLoader(adapter: camera);
    var needed = true;

    final stale = loader.load(file, isNeeded: () => needed);
    await Future<void>.delayed(Duration.zero);
    expect(camera.rangeRequests, ['jpeg@0+65536']);

    needed = false;
    pending.complete(realisticJpegExif());
    expect(await stale, isNull);
    expect(loader.cachedFor(file), isNull);

    camera.pendingReads.remove(file.id);
    camera.heads[file.id] = realisticJpegExif();
    final fresh = await loader.load(file);
    expect(fresh?.isoLabel, 'ISO 200');
    expect(camera.rangeRequests, hasLength(2));
    expect(camera.originalRequests, 0);
  });

  test(
    'a second consumer joining the same file survives the first cancel',
    () async {
      final camera = _RangeCamera();
      final file = _photo('jpeg', 'DSC_0042.JPG');
      final pending = Completer<Uint8List?>();
      camera.pendingReads[file.id] = pending;
      final loader = PhotoMetadataLoader(adapter: camera);
      var firstNeeded = true;

      final first = loader.load(file, isNeeded: () => firstNeeded);
      await Future<void>.delayed(Duration.zero);
      expect(camera.rangeRequests, ['jpeg@0+65536']);

      firstNeeded = false;
      final back = loader.load(file);
      pending.complete(realisticJpegExif());

      expect(await first, isNull);
      final metadata = await back;
      expect(metadata?.isoLabel, 'ISO 200');
      expect(camera.rangeRequests, hasLength(1));
      expect(loader.cachedFor(file)?.isoLabel, 'ISO 200');
      expect(camera.originalRequests, 0);
    },
  );
}
