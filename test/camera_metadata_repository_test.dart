import 'dart:convert';
import 'dart:io';

import 'package:camport/data/local/camera_metadata_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'calendar_fixtures.dart';

void main() {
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
}
