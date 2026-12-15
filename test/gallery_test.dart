import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:camport/data/adapters/fixture_camera_adapter.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/features/gallery/gallery_controller.dart';

class MemoryStore implements GalleryPreferenceStore {
  String? value;
  Completer<String?>? readGate;
  Completer<void>? writeGate;
  int activeWrites = 0;
  int maxActiveWrites = 0;
  bool failRead = false;
  bool failWrite = false;

  @override
  Future<String?> read() async {
    if (failRead) throw StateError('read unavailable');
    return readGate == null ? value : readGate!.future;
  }

  @override
  Future<void> write(String next) async {
    activeWrites++;
    if (activeWrites > maxActiveWrites) maxActiveWrites = activeWrites;
    try {
      if (writeGate != null) await writeGate!.future;
      if (failWrite) throw StateError('write unavailable');
      value = next;
    } finally {
      activeWrites--;
    }
  }
}

class ListingAdapter implements CameraAdapter {
  ListingAdapter(this.files);
  final List<CameraFile> files;
  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: files);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CameraFile file(String id, String name) => CameraFile(
  id: id,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: 100,
);

Future<GalleryController> gallery({
  List<CameraFile>? files,
  GalleryPreferences? preferences,
}) async {
  final prefs = preferences ?? GalleryPreferences(store: MemoryStore());
  if (preferences == null) {
    addTearDown(prefs.dispose);
    prefs.setMergeRawJpeg(true);
  }
  final controller = GalleryController(
    adapter: files == null ? FixtureCameraAdapter() : ListingAdapter(files),
    preferences: prefs,
  );
  addTearDown(controller.dispose);
  await prefs.ready;
  await controller.loadFiles();
  return controller;
}

void main() {
  test('merge defaults off until the user opts in', () async {
    final prefs = GalleryPreferences(store: MemoryStore());
    addTearDown(prefs.dispose);
    await prefs.ready;
    final controller = await gallery(preferences: prefs);
    expect(prefs.mergeRawJpeg, isFalse);
    expect(controller.visibleEntries, hasLength(24));
  });
  test(
    'fixture has six RAW/raster pairs, eight JPEG-only photos, four videos',
    () async {
      final controller = await gallery();
      expect(controller.visibleFiles, hasLength(24));
      expect(
        controller.filters
            .firstWhere((f) => f.format == CameraFileFormat.jpeg)
            .count,
        13,
      );
      expect(
        controller.filters
            .firstWhere((f) => f.format == CameraFileFormat.png)
            .count,
        1,
      );
      expect(controller.visibleEntries, hasLength(18));
      expect(
        controller.visibleEntries.where((e) => e.members.length == 2),
        hasLength(6),
      );
      expect(
        controller.visibleEntries.where((e) => !e.isPhotoEntry),
        hasLength(4),
      );
      controller.setMergeRawJpeg(false);
      expect(controller.visibleEntries, hasLength(24));
    },
  );

  test('case-insensitive basename groups RAW with JPEG and PNG; directory scopes it', () async {
    final controller = await gallery(
      files: [
        file('raw', 'A/Scene.01.ARW'),
        file('jpg', 'A/scene.01.JpEg'),
        file('png', 'A/SCENE.01.PNG'),
        file('other-dir', 'B/scene.01.JPG'),
        file('video', 'A/scene.01.MP4'),
        file('other-name', 'A/scene.02.JPG'),
      ],
    );
    expect(controller.visibleEntries, hasLength(4));
    final merged = controller.visibleEntries.first;
    expect(merged.members.map((f) => f.id), ['raw', 'jpg', 'png']);
    expect(merged.formatLabel, 'RAW + JPEG + PNG');
    expect(() => merged.members.clear(), throwsUnsupportedError);
    expect(() => controller.visibleEntries.clear(), throwsUnsupportedError);
  });

  test(
    'raster-only names and missing basenames remain separate entries',
    () async {
      final controller = await gallery(
        files: [
          file('jpg', 'photo.jpg'),
          file('png', 'photo.png'),
          file('raw1', '.arw'),
          file('raw2', '.arw'),
        ],
      );
      expect(controller.visibleEntries, hasLength(4));
      expect(
        controller.visibleEntries[2].identity,
        isNot(controller.visibleEntries[3].identity),
      );
    },
  );

  test('format filtering precedes merging and selection contains only physical RAW files', () async {
    final controller = await gallery();
    controller.selectFormat(CameraFileFormat.raw);
    expect(controller.visibleEntries, hasLength(6));
    for (final entry in controller.visibleEntries) {
      expect(entry.members.single.format, CameraFileFormat.raw);
      controller.toggleEntrySelection(entry);
    }
    expect(controller.selectedCount, 6);
    expect(
      controller.selectedFiles.every((f) => f.format == CameraFileFormat.raw),
      isTrue,
    );
    controller.selectFormat(null);
    expect(controller.selectionFor(controller.visibleEntries.first), isNull);
    expect(controller.selectedCount, 6);
  });

  test(
    'selection survives split/merge/filter; mixed toggles all then clears all',
    () async {
      final controller = await gallery();
      controller.setMergeRawJpeg(false);
      controller.toggleEntrySelection(controller.visibleEntries.first);
      final selected = controller.selectedFileIds;
      controller.setMergeRawJpeg(true);
      final entry = controller.visibleEntries.first;
      expect(controller.selectedFileIds, selected);
      expect(controller.selectionFor(entry), isNull);
      controller.selectFormat(CameraFileFormat.mp4);
      expect(controller.selectedFileIds, selected);
      controller.selectFormat(null);
      controller.toggleEntrySelection(entry);
      expect(controller.selectionFor(entry), isTrue);
      expect(controller.selectedCount, 2);
      controller.toggleEntrySelection(entry);
      expect(controller.selectionFor(entry), isFalse);
      expect(controller.selectedCount, 0);
    },
  );

  test(
    'merge preference survives reopening; filtering retains source members',
    () async {
      final store = MemoryStore();
      final prefs = GalleryPreferences(store: store);
      addTearDown(prefs.dispose);
      final first = await gallery(preferences: prefs);
      first.setMergeRawJpeg(true);
      await prefs.flush();
      final restored = GalleryPreferences(store: store);
      addTearDown(restored.dispose);
      final next = await gallery(preferences: restored);
      expect(next.mergeRawJpeg, isTrue);
      next.selectFormat(CameraFileFormat.jpeg);
      expect(next.visibleEntries, isNotEmpty);
    },
  );

  test('date and time order persist across gallery reopening, including edits during read', () async {
    final store = MemoryStore()..readGate = Completer<String?>();
    final prefs = GalleryPreferences(store: store);
    addTearDown(prefs.dispose);
    prefs.setSelectedDate('unknown');
    prefs.setTimeOrder(GalleryTimeOrder.oldestFirst);
    store.readGate!.complete(
      '{"version":1,"selectedDate":"2026-11-12","timeOrder":"newestFirst"}',
    );
    await prefs.ready;
    await prefs.flush();
    expect(prefs.selectedDate, 'unknown');
    expect(prefs.timeOrder, GalleryTimeOrder.oldestFirst);
    store.readGate = null;
    final restored = GalleryPreferences(store: store);
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.selectedDate, 'unknown');
    expect(restored.timeOrder, GalleryTimeOrder.oldestFirst);
  });

  test('in-flight load preserves user edits and retains untouched stored ratings', () async {
    final store = MemoryStore()..readGate = Completer<String?>();
    final prefs = GalleryPreferences(store: store);
    addTearDown(prefs.dispose);
    prefs.setRating('edited', 0);
    prefs.setMergeRawJpeg(true);
    store.readGate!.complete(
      '{"version":1,"mergeRawJpeg":false,"ratings":{"edited":5,"untouched":3}}',
    );
    await prefs.ready;
    await prefs.flush();
    expect(prefs.rating('edited'), 0);
    expect(prefs.rating('untouched'), 3);
    expect(prefs.mergeRawJpeg, isTrue);
    store.readGate = null;
    final restored = GalleryPreferences(store: store);
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.rating('edited'), 0);
    expect(restored.rating('untouched'), 3);
  });

  test(
    'writes serialize latest merge setting across overlapping galleries',
    () async {
      final store = MemoryStore()..writeGate = Completer<void>();
      final prefs = GalleryPreferences(store: store);
      addTearDown(prefs.dispose);
      final first = await gallery(preferences: prefs);
      first.setMergeRawJpeg(true);
      await Future<void>.delayed(Duration.zero);
      final next = await gallery(preferences: prefs);
      next.setMergeRawJpeg(false);
      expect(first.mergeRawJpeg, isFalse);
      store.writeGate!.complete();
      await prefs.flush();
      expect(store.maxActiveWrites, 1);
      final restored = GalleryPreferences(store: store);
      addTearDown(restored.dispose);
      await restored.ready;
      expect(restored.mergeRawJpeg, isFalse);
    },
  );

  test(
    'invalid persisted data is ignored without losing valid ratings',
    () async {
      for (final raw in [
        'bad json',
        '[]',
        '{"version":99}',
        '{"version":1,"mergeRawJpeg":"wrong","ratings":{"valid":4,"float":2.5,"high":6,"negative":-1,"bool":true}}',
      ]) {
        final prefs = GalleryPreferences(store: MemoryStore()..value = raw);
        addTearDown(prefs.dispose);
        await prefs.ready;
        expect(prefs.error, isNull);
        expect(prefs.mergeRawJpeg, isFalse);
        expect(prefs.rating('high'), 0);
        expect(prefs.rating('negative'), 0);
        expect(prefs.rating('float'), 0);
        expect(prefs.rating('bool'), 0);
        if (raw.contains('valid')) expect(prefs.rating('valid'), 4);
        expect(() => prefs.setRating('a', 6), throwsRangeError);
      }
    },
  );

  test(
    'failed reads do not overwrite stored data; retry saves local edits',
    () async {
      final store = MemoryStore()
        ..failRead = true
        ..value = '{"version":1,"ratings":{"old":3}}';
      final prefs = GalleryPreferences(store: store);
      addTearDown(prefs.dispose);
      prefs.setRating('new', 5);
      await prefs.ready;
      await prefs.flush();
      expect(prefs.error, isNotNull);
      expect(store.value, contains('old'));
      store.failRead = false;
      await prefs.retry();
      expect(prefs.error, isNull);
      expect(prefs.rating('old'), 3);
      expect(store.value, contains('new'));
    },
  );

  test('write failure is visible and recoverable', () async {
    final store = MemoryStore()..failWrite = true;
    final prefs = GalleryPreferences(store: store);
    addTearDown(prefs.dispose);
    await prefs.ready;
    prefs.setRating('a', 5);
    await prefs.flush();
    expect(prefs.error, isNotNull);
    store.failWrite = false;
    await prefs.retry();
    expect(prefs.error, isNull);
    expect(store.value, contains('"a":5'));
  });

  test(
    'filmstrip defaults to visible medium and persists changes across restart',
    () async {
      final store = MemoryStore();
      final prefs = GalleryPreferences(store: store);
      addTearDown(prefs.dispose);
      await prefs.ready;
      expect(prefs.filmstripVisible, isTrue);
      expect(prefs.filmstripSize, FilmstripSize.medium);

      prefs.setFilmstripVisible(false);
      prefs.setFilmstripSize(FilmstripSize.large);
      await prefs.flush();

      final restored = GalleryPreferences(store: store);
      addTearDown(restored.dispose);
      await restored.ready;
      expect(restored.filmstripVisible, isFalse);
      expect(restored.filmstripSize, FilmstripSize.large);
    },
  );

  test(
    'legacy v1 preferences without filmstrip fields keep defaults and data',
    () async {
      final store = MemoryStore()
        ..value =
            '{"version":1,"mergeRawJpeg":true,"selectedDate":"2026-11-12",'
            '"timeOrder":"oldestFirst","pageSize":40,"ratings":{"a":4}}';
      final prefs = GalleryPreferences(store: store);
      addTearDown(prefs.dispose);
      await prefs.ready;

      expect(prefs.error, isNull);
      expect(prefs.filmstripVisible, isTrue);
      expect(prefs.filmstripSize, FilmstripSize.medium);
      expect(prefs.mergeRawJpeg, isTrue);
      expect(prefs.selectedDate, '2026-11-12');
      expect(prefs.timeOrder, GalleryTimeOrder.oldestFirst);
      expect(prefs.pageSize, 40);
      expect(prefs.rating('a'), 4);
    },
  );

  test(
    'invalid filmstrip values fall back without discarding valid data',
    () async {
      final store = MemoryStore()
        ..value =
            '{"version":1,"mergeRawJpeg":true,"filmstripVisible":"no",'
            '"filmstripSize":"huge","ratings":{"valid":3}}';
      final prefs = GalleryPreferences(store: store);
      addTearDown(prefs.dispose);
      await prefs.ready;

      expect(prefs.filmstripVisible, isTrue);
      expect(prefs.filmstripSize, FilmstripSize.medium);
      expect(prefs.mergeRawJpeg, isTrue);
      expect(prefs.rating('valid'), 3);
    },
  );

  test('failed filmstrip persistence is visible and retry saves it', () async {
    final store = MemoryStore()..failWrite = true;
    final prefs = GalleryPreferences(store: store);
    addTearDown(prefs.dispose);
    await prefs.ready;
    prefs.setFilmstripVisible(false);
    prefs.setFilmstripSize(FilmstripSize.small);
    await prefs.flush();
    expect(prefs.error, isNotNull);

    store.failWrite = false;
    await prefs.retry();
    expect(prefs.error, isNull);

    final restored = GalleryPreferences(store: store);
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.filmstripVisible, isFalse);
    expect(restored.filmstripSize, FilmstripSize.small);
  });
}
