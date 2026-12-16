import 'dart:convert';
import 'dart:io';

import 'package:camport/data/local/camera_metadata_repository.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:flutter_test/flutter_test.dart';

import 'calendar_fixtures.dart';

List<CameraFile> _photos(String prefix, int count) => [
  for (var i = 0; i < count; i++)
    calendarPhoto(
      '$prefix-$i',
      DateTime.utc(2026, 5, 1, 0, i),
      name: 'DSC${i.toString().padLeft(4, '0')}.ARW',
    ),
];

CameraMetadataSnapshot _snapshot(
  String cameraId, {
  int photoCount = 1,
  DateTime? savedAt,
}) => CameraMetadataSnapshot(
  cameraId: cameraId,
  files: _photos(cameraId, photoCount),
  savedAt: savedAt ?? DateTime.utc(2026, 5, 3),
  sourceSignature: 'sig-$cameraId',
);

Future<int> _managedBytes(Directory directory) async {
  final pattern = RegExp(r'^[0-9a-f]{64}\.json$');
  var total = 0;
  await for (final entity in directory.list(followLinks: false)) {
    if (entity is File && pattern.hasMatch(entity.uri.pathSegments.last)) {
      total += await entity.length();
    }
  }
  return total;
}

void main() {
  test('defaults to a 128 MiB total and 64 MiB per-camera budget', () {
    final store = FileCameraMetadataStore(directory: Directory('/unused'));
    expect(store.maxTotalBytes, 128 * 1024 * 1024);
    expect(store.maxEntryBytes, 64 * 1024 * 1024);
  });

  test(
    'an empty complete snapshot round-trips as present, not missing',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'metadata-store-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final store = FileCameraMetadataStore(directory: directory);
      final savedAt = DateTime.utc(2026, 5, 3, 12, 30);

      expect(await store.read('camera-1'), isNull);
      await store.write(
        CameraMetadataSnapshot(
          cameraId: 'camera-1',
          files: const [],
          savedAt: savedAt,
          sourceSignature: 'empty-sig',
        ),
      );

      final restored = await store.read('camera-1');
      expect(restored, isNotNull);
      expect(restored!.files, isEmpty);
      expect(restored.savedAt, savedAt);
      expect(restored.sourceSignature, 'empty-sig');
    },
  );

  test(
    'metadata files round-trip all fields and remain camera-scoped',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'metadata-store-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final store = FileCameraMetadataStore(directory: directory);
      final file = calendarPhoto(
        'first',
        DateTime.utc(2026, 5, 1, 8, 9, 10),
        name: 'DSC0001.ARW',
      );
      final savedAt = DateTime.utc(2026, 5, 3);

      await store.write(
        CameraMetadataSnapshot(
          cameraId: 'camera-1',
          files: [file],
          savedAt: savedAt,
          sourceSignature: 'sig',
        ),
      );

      final restored = await store.read('camera-1');
      expect(restored!.files.single.id, file.id);
      expect(restored.files.single.name, file.name);
      expect(restored.files.single.format, file.format);
      expect(restored.files.single.capturedAt, file.capturedAt);
      expect(restored.files.single.thumbnailKey, file.thumbnailKey);
      expect(await store.read('camera-2'), isNull);
    },
  );

  test('tampered, legacy and unsigned snapshots are not restored', () async {
    final directory = await Directory.systemTemp.createTemp('metadata-store-');
    addTearDown(() => directory.delete(recursive: true));
    final store = FileCameraMetadataStore(directory: directory);
    final file = calendarPhoto('first', DateTime.utc(2026, 5, 1));
    await store.write(
      CameraMetadataSnapshot(
        cameraId: 'camera-1',
        files: [file],
        savedAt: DateTime.utc(2026, 5, 3),
        sourceSignature: 'sig',
      ),
    );
    final target = directory.listSync().whereType<File>().single;
    final original = await target.readAsString();
    final decoded = jsonDecode(original) as Map<String, dynamic>;
    final files = decoded['files'] as List;
    (files.single as Map)['name'] = 'EVIL.JPG';
    await target.writeAsString(jsonEncode(decoded));
    expect(await store.read('camera-1'), isNull);

    final legacy = jsonDecode(original) as Map<String, dynamic>
      ..remove('checksum');
    legacy['version'] = 1;
    await target.writeAsString(jsonEncode(legacy));
    expect(await store.read('camera-1'), isNull);
  });

  test(
    'unsigned snapshots are rejected and a failed write keeps the old one',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'metadata-store-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final store = FileCameraMetadataStore(directory: directory);
      await expectLater(
        store.write(
          CameraMetadataSnapshot(
            cameraId: 'camera-1',
            files: const [],
            savedAt: DateTime.utc(2026, 5, 3),
          ),
        ),
        throwsArgumentError,
      );
      final valid = CameraMetadataSnapshot(
        cameraId: 'camera-1',
        files: [calendarPhoto('first', DateTime.utc(2026, 5, 1))],
        savedAt: DateTime.utc(2026, 5, 3),
        sourceSignature: 'sig',
      );
      await store.write(valid);
      await expectLater(
        store.write(
          CameraMetadataSnapshot(
            cameraId: 'camera-1',
            files: const [],
            savedAt: DateTime.utc(2026, 5, 4),
          ),
        ),
        throwsArgumentError,
      );
      expect((await store.read('camera-1'))!.files.single.id, 'first');
      expect(
        directory.listSync().whereType<File>().map((file) => file.path),
        isNot(contains(endsWith('.part'))),
      );
    },
  );

  test(
    'evicts the least recently used camera snapshot across restarts',
    () async {
      final directory = await Directory.systemTemp.createTemp('metadata-lru-');
      addTearDown(() => directory.delete(recursive: true));
      final probe = FileCameraMetadataStore(directory: directory);
      await probe.write(_snapshot('camera-1'));
      final unit = directory.listSync().whereType<File>().single.lengthSync();
      await probe.delete('camera-1');
      expect(await _managedBytes(directory), 0);

      var now = DateTime.utc(2026, 5, 3, 12);
      final store = FileCameraMetadataStore(
        directory: directory,
        maxTotalBytes: unit * 2 + 8,
        maxEntryBytes: unit + 8,
        now: () => now,
      );
      await store.write(_snapshot('camera-1'));
      now = now.add(const Duration(seconds: 1));
      await store.write(_snapshot('camera-2'));
      now = now.add(const Duration(seconds: 1));
      expect((await store.read('camera-1'))!.cameraId, 'camera-1');
      now = now.add(const Duration(seconds: 1));
      await store.write(_snapshot('camera-3'));

      expect(await store.read('camera-2'), isNull);
      expect((await store.read('camera-1'))!.cameraId, 'camera-1');
      expect((await store.read('camera-3'))!.cameraId, 'camera-3');
      expect(await _managedBytes(directory), lessThanOrEqualTo(unit * 2 + 8));

      now = now.add(const Duration(seconds: 1));
      final reopened = FileCameraMetadataStore(
        directory: directory,
        maxTotalBytes: unit * 2 + 8,
        maxEntryBytes: unit + 8,
        now: () => now,
      );
      expect((await reopened.read('camera-1'))!.cameraId, 'camera-1');
      now = now.add(const Duration(seconds: 1));
      await reopened.write(_snapshot('camera-4'));
      expect(await reopened.read('camera-3'), isNull);
      expect((await reopened.read('camera-1'))!.cameraId, 'camera-1');
      expect((await reopened.read('camera-4'))!.cameraId, 'camera-4');
      expect(await _managedBytes(directory), lessThanOrEqualTo(unit * 2 + 8));
    },
  );

  test(
    'rejects an oversized snapshot without replacing the previous valid one',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'metadata-limit-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final probe = FileCameraMetadataStore(directory: directory);
      await probe.write(_snapshot('camera-1', photoCount: 20));
      final large = directory.listSync().whereType<File>().single.lengthSync();
      await probe.delete('camera-1');

      final store = FileCameraMetadataStore(
        directory: directory,
        maxTotalBytes: large,
        maxEntryBytes: large - 1,
      );
      await store.write(_snapshot('camera-1', photoCount: 0));
      await expectLater(
        store.write(_snapshot('camera-1', photoCount: 20)),
        throwsA(isA<FileSystemException>()),
      );
      expect((await store.read('camera-1'))!.files, isEmpty);
    },
  );

  test('oversized and corrupt snapshots cannot block eviction or touch unknown files', () async {
    final directory = await Directory.systemTemp.createTemp(
      'metadata-corrupt-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final probe = FileCameraMetadataStore(directory: directory);
    await probe.write(_snapshot('camera-1'));
    final unit = directory.listSync().whereType<File>().single.lengthSync();
    await probe.delete('camera-1');

    final store = FileCameraMetadataStore(
      directory: directory,
      maxTotalBytes: unit * 2 + 8,
      maxEntryBytes: unit + 8,
    );
    final unknown = File('${directory.path}/keep.bin');
    await unknown.writeAsBytes([1, 2, 3]);
    final nested = Directory('${directory.path}/nested');
    await nested.create();
    final nestedOriginal = File('${nested.path}/original.ARW');
    await nestedOriginal.writeAsBytes([9]);
    final outside = File(
      '${directory.parent.path}/outside-${directory.uri.pathSegments.where((s) => s.isNotEmpty).last}.ARW',
    );
    await outside.writeAsBytes([7, 8]);
    addTearDown(() async {
      if (await outside.exists()) await outside.delete();
    });
    final linked = Link('${directory.path}/${'a' * 64}.json');
    await linked.create(outside.path);
    final oversized = File('${directory.path}/${'b' * 64}.json');
    await oversized.writeAsBytes(List.filled(unit + 9, 1));

    await store.write(_snapshot('camera-1'));
    await store.write(_snapshot('camera-2'));
    await store.write(_snapshot('camera-3'));

    expect(await store.read('camera-1'), isNull);
    expect((await store.read('camera-2'))!.cameraId, 'camera-2');
    expect((await store.read('camera-3'))!.cameraId, 'camera-3');
    expect(await oversized.exists(), isFalse);
    expect(await linked.exists(), isTrue);
    expect(await outside.readAsBytes(), [7, 8]);
    expect(await unknown.readAsBytes(), [1, 2, 3]);
    expect(await nestedOriginal.readAsBytes(), [9]);
    expect(await _managedBytes(directory), lessThanOrEqualTo(unit * 2 + 8));
  });

  test('concurrent writes keep the budget and the latest snapshot', () async {
    final directory = await Directory.systemTemp.createTemp(
      'metadata-concurrent-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final probe = FileCameraMetadataStore(directory: directory);
    await probe.write(_snapshot('camera-1'));
    final unit = directory.listSync().whereType<File>().single.lengthSync();
    await probe.delete('camera-1');

    final store = FileCameraMetadataStore(
      directory: directory,
      maxTotalBytes: unit * 3 + 12,
      maxEntryBytes: unit + 8,
    );
    await Future.wait([
      for (var i = 1; i <= 12; i++) store.write(_snapshot('camera-$i')),
    ]);
    expect(await _managedBytes(directory), lessThanOrEqualTo(unit * 3 + 12));
    expect((await store.read('camera-12'))!.cameraId, 'camera-12');
  });

  test('cross-instance writes preserve persisted LRU through future and rewound clocks', () async {
    final directory = await Directory.systemTemp.createTemp(
      'metadata-instances-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final probe = FileCameraMetadataStore(directory: directory);
    await probe.write(_snapshot('camera-0'));
    final unit = directory.listSync().whereType<File>().single.lengthSync();
    await probe.delete('camera-0');

    final base = DateTime.utc(2026, 5, 3, 12);
    var clockA = base;
    var clockB = base.add(const Duration(days: 1));
    final first = FileCameraMetadataStore(
      directory: directory,
      maxTotalBytes: unit * 2 + 8,
      maxEntryBytes: unit + 8,
      now: () => clockA,
    );
    final second = FileCameraMetadataStore(
      directory: directory,
      maxTotalBytes: unit * 2 + 8,
      maxEntryBytes: unit + 8,
      now: () => clockB,
    );
    expect(await first.read('missing'), isNull);
    await second.write(_snapshot('camera-1'));
    await first.write(_snapshot('camera-2'));
    await first.write(_snapshot('camera-3'));
    expect(await first.read('camera-1'), isNull);
    expect((await first.read('camera-2'))!.cameraId, 'camera-2');
    expect((await first.read('camera-3'))!.cameraId, 'camera-3');

    clockB = base.subtract(const Duration(days: 1));
    expect((await second.read('camera-2'))!.cameraId, 'camera-2');
    clockA = base.subtract(const Duration(days: 2));
    final reopened = FileCameraMetadataStore(
      directory: directory,
      maxTotalBytes: unit * 2 + 8,
      maxEntryBytes: unit + 8,
      now: () => clockA,
    );
    await reopened.write(_snapshot('camera-4'));
    expect(await reopened.read('camera-3'), isNull);
    expect((await reopened.read('camera-2'))!.cameraId, 'camera-2');
    expect((await reopened.read('camera-4'))!.cameraId, 'camera-4');
    expect(await _managedBytes(directory), lessThanOrEqualTo(unit * 2 + 8));
  });

  test(
    'concurrent store instances share one budget without corrupting snapshots',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'metadata-multi-instance-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final probe = FileCameraMetadataStore(directory: directory);
      await probe.write(_snapshot('camera-0'));
      final unit = directory.listSync().whereType<File>().single.lengthSync();
      await probe.delete('camera-0');
      final now = DateTime.utc(2026, 5, 3, 12);
      final first = FileCameraMetadataStore(
        directory: directory,
        maxTotalBytes: unit * 2 + 8,
        maxEntryBytes: unit + 8,
        now: () => now,
      );
      final second = FileCameraMetadataStore(
        directory: directory,
        maxTotalBytes: unit * 2 + 8,
        maxEntryBytes: unit + 8,
        now: () => now,
      );
      await Future.wait([
        for (var i = 1; i <= 10; i++)
          (i.isEven ? first : second).write(_snapshot('camera-$i')),
      ]);
      expect(await _managedBytes(directory), lessThanOrEqualTo(unit * 2 + 8));
      var readable = 0;
      for (var i = 1; i <= 10; i++) {
        final restored = await (i.isEven ? first : second).read('camera-$i');
        if (restored == null) continue;
        expect(restored.cameraId, 'camera-$i');
        readable++;
      }
      expect(readable, 2);
    },
  );
}
