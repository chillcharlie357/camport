import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/features/gallery/gallery_controller.dart';

import 'gallery_test.dart' show MemoryStore, ListingAdapter, file;

class PagingAdapter extends ListingAdapter {
  PagingAdapter() : super([file('raw', 'DSC_1.ARW')]);
  final requests = <String?>[];
  var gate = Completer<CameraPage<CameraFile>>();
  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async {
    requests.add(cursor);
    if (cursor == null) return CameraPage(items: files, nextCursor: 'next');
    return gate.future;
  }
}

void main() {
  test(
    'JPEG filter retains only unique, versioned, same-capture RAW matches',
    () async {
      final prefs = GalleryPreferences(store: MemoryStore());
      await prefs.ready;
      addTearDown(prefs.dispose);
      final time = DateTime(2026, 12, 15, 9, 30);
      CameraFile photo(
        String id,
        String name, {
        String? directory = 'camera/card/DCIM',
        String? version = 'v1',
        DateTime? capturedAt,
        int byteLength = 10000000,
      }) => CameraFile(
        id: id,
        name: name,
        extension: name.split('.').last,
        format: CameraFileFormat.fromFileName(name),
        byteLength: byteLength,
        directory: directory,
        thumbnailKey: version,
        capturedAt: capturedAt,
      );
      final jpeg = photo('jpg', 'DSC05866.JPG', capturedAt: time);
      final raw = photo('raw', 'dsc05866.ARW', capturedAt: time.toUtc());
      final adapter = PagingAdapter();
      final controller = GalleryController(
        adapter: adapter,
        preferences: prefs,
        initialFiles: [jpeg],
        initialFormat: CameraFileFormat.jpeg,
      );
      addTearDown(controller.dispose);
      expect(controller.pairedRawFor(jpeg), isNull);
      controller.mergeFiles([raw]);
      expect(controller.visibleFiles, [jpeg]);
      expect(controller.pairedRawFor(jpeg), same(raw));
      controller.toggleSelection(jpeg);
      expect(controller.selectedFiles, [jpeg]);
      controller.mergeFiles([photo('other', raw.name, capturedAt: time)]);
      expect(controller.pairedRawFor(jpeg), isNull);
      for (final invalid in [
        photo('raw', raw.name),
        photo('raw', raw.name, capturedAt: time, directory: null),
        photo('raw', raw.name, capturedAt: time, version: null),
        photo(
          'raw',
          raw.name,
          capturedAt: time,
          directory: 'camera/other/DCIM',
        ),
        photo('raw', 'DSC05867.ARW', capturedAt: time),
        photo(
          'raw',
          raw.name,
          capturedAt: time.add(const Duration(seconds: 1)),
        ),
      ]) {
        controller.replaceFiles([jpeg, invalid]);
        expect(controller.pairedRawFor(jpeg), isNull);
      }
      controller.replaceFiles([jpeg, raw]);
      expect(controller.pairedRawFor(jpeg), same(raw));
      final replacement = photo(
        jpeg.id,
        jpeg.name,
        capturedAt: time,
        byteLength: jpeg.byteLength + 1,
      );
      controller.mergeFiles([replacement]);
      expect(controller.pairedRawFor(jpeg), isNull);
      expect(controller.pairedRawFor(replacement), same(raw));
      controller.replaceFiles([jpeg]);
      expect(controller.pairedRawFor(jpeg), isNull);
      expect(adapter.requests, isEmpty);
    },
  );

  Future<GalleryController> open(ListingAdapter adapter) async {
    final prefs = GalleryPreferences(store: MemoryStore());
    await prefs.ready;
    prefs.setMergeRawJpeg(true);
    final controller = GalleryController(adapter: adapter, preferences: prefs);
    addTearDown(controller.dispose);
    addTearDown(prefs.dispose);
    await Future<void>.delayed(Duration.zero);
    return controller;
  }

  test(
    'pagination preserves physical selection as same-name pairs arrive',
    () async {
      final adapter = PagingAdapter();
      final controller = await open(adapter);
      expect(controller.hasMore, isTrue);
      controller.toggleEntrySelection(controller.visibleEntries.first);
      adapter.gate.complete(CameraPage(items: [file('jpg', 'DSC_1.JPG')]));
      await Future<void>.delayed(Duration.zero);
      expect(controller.hasMore, isFalse);
      expect(controller.visibleEntries, hasLength(1));
      expect(controller.visibleEntries.first.members, hasLength(2));
      expect(controller.selectionFor(controller.visibleEntries.first), isNull);
      expect(controller.selectedFiles.map((f) => f.id), ['raw']);
      expect(adapter.requests, [null, 'next']);
    },
  );

  test(
    'overlapping page requests deduplicate; refresh ignores late old pages',
    () async {
      final adapter = PagingAdapter();
      final controller = await open(adapter);
      final old = adapter.gate;
      await controller.loadMoreFiles();
      expect(adapter.requests.where((c) => c == 'next'), hasLength(1));
      adapter.gate = Completer();
      await controller.loadFiles();
      old.complete(CameraPage(items: [file('stale', 'OLD.JPG')]));
      await Future<void>.delayed(Duration.zero);
      expect(controller.visibleFiles.map((f) => f.id), ['raw']);
      expect(controller.isLoadingMore, isTrue);
      adapter.gate.complete(CameraPage(items: [file('fresh', 'NEW.JPG')]));
      await Future<void>.delayed(Duration.zero);
      expect(controller.visibleFiles.map((f) => f.id), ['raw', 'fresh']);
      expect(controller.isLoadingMore, isFalse);
    },
  );

  test(
    'a repeated cursor stops scanning without dropping the last page',
    () async {
      final adapter = CyclingCursorAdapter();
      final controller = await open(adapter);
      for (var index = 0; index < 10; index++) {
        await Future<void>.delayed(Duration.zero);
      }

      expect(adapter.requests, [null, 'page-a', 'page-b']);
      expect(controller.visibleFiles.map((file) => file.id), [
        'first',
        'second',
        'third',
      ]);
      expect(controller.hasMore, isFalse);
      expect(controller.isLoadingMore, isFalse);
      expect(controller.loadMoreError, isA<StateError>());
      expect(controller.scanStatus, contains('扫描暂停'));
    },
  );

  test(
    'mergeFiles updates in place, appends new files and keeps pagination state',
    () async {
      final adapter = PagingAdapter();
      final controller = await open(adapter);
      expect(controller.hasMore, isTrue);
      expect(controller.isLoadingMore, isTrue);
      expect(adapter.requests, [null, 'next']);

      final updated = CameraFile(
        id: 'raw',
        name: 'DSC_1.ARW',
        extension: 'ARW',
        format: CameraFileFormat.raw,
        byteLength: 200,
        thumbnailKey: 'raw-v2',
      );
      final removed = controller.mergeFiles([
        updated,
        file('new', 'DSC_2.JPG'),
      ]);

      expect(removed, isEmpty);
      expect(controller.visibleFiles.map((item) => item.id), ['raw', 'new']);
      expect(controller.visibleFiles.first.byteLength, 200);
      expect(controller.visibleFiles.first.thumbnailKey, 'raw-v2');
      expect(controller.hasMore, isTrue);
      expect(controller.isLoadingMore, isTrue);
      expect(controller.loadMoreError, isNull);
      expect(adapter.requests, [null, 'next']);

      adapter.gate.complete(CameraPage(items: [file('jpg', 'DSC_1.JPG')]));
      await Future<void>.delayed(Duration.zero);
      expect(controller.hasMore, isFalse);
      expect(controller.isLoadingMore, isFalse);
      expect(controller.visibleFiles.map((item) => item.id), [
        'raw',
        'new',
        'jpg',
      ]);
    },
  );

  test(
    'mergeFiles removes missing files only for a complete refresh',
    () async {
      final adapter = PagingAdapter();
      final controller = await open(adapter);
      controller.toggleEntrySelection(controller.visibleEntries.first);
      expect(controller.selectedFileIds, {'raw'});

      final partial = controller.mergeFiles([
        file('jpg', 'DSC_1.JPG'),
        file('extra', 'DSC_2.JPG'),
      ]);
      expect(partial, isEmpty);
      expect(controller.visibleFiles.map((item) => item.id), [
        'raw',
        'jpg',
        'extra',
      ]);
      expect(controller.selectedFileIds, {'raw'});

      final removed = controller.mergeFiles([
        file('jpg', 'DSC_1.JPG'),
      ], complete: true);
      expect(removed, {'raw', 'extra'});
      expect(controller.visibleFiles.map((item) => item.id), ['jpg']);
      expect(controller.selectedFileIds, isEmpty);

      adapter.gate.complete(CameraPage(items: const []));
      await Future<void>.delayed(Duration.zero);
    },
  );

  test('date and time controls update each scanned page without losing unknown dates', () async {
    final adapter = DatedPagingAdapter();
    final controller = await openDated(adapter);
    expect(controller.hasMore, isTrue);
    expect(controller.scannedCount, 3);
    expect(controller.dateFilters.map((f) => (f.key, f.count)), [
      (null, 3),
      ('2026-11-12', 1),
      ('2026-11-10', 1),
      ('unknown', 1),
    ]);
    expect(controller.visibleFiles.map((f) => f.id), ['new', 'old', 'unknown']);
    controller.setTimeOrder(GalleryTimeOrder.oldestFirst);
    await Future<void>.delayed(Duration.zero);
    expect(controller.visibleFiles.map((f) => f.id), ['old', 'new', 'unknown']);
    controller.selectDate('unknown');
    expect(controller.visibleFiles.map((f) => f.id), ['unknown']);
    controller.selectDate(null);
    adapter.lastPage.complete(CameraPage(items: [dated('older', 9)]));
    await Future<void>.delayed(Duration.zero);
    expect(controller.hasMore, isFalse);
    expect(controller.scannedCount, 4);
    expect(controller.visibleFiles.map((f) => f.id), [
      'older',
      'old',
      'new',
      'unknown',
    ]);
  });

  test(
    'time order follows camera clock fields across UTC and local metadata',
    () async {
      final prefs = GalleryPreferences(store: MemoryStore());
      addTearDown(prefs.dispose);
      await prefs.ready;
      final controller = GalleryController(
        adapter: ListingAdapter([
          CameraFile(
            id: 'utc-midnight',
            name: 'A.JPG',
            extension: 'JPG',
            format: CameraFileFormat.jpeg,
            byteLength: 1,
            capturedAt: DateTime.utc(2026, 11, 12),
          ),
          CameraFile(
            id: 'local-morning',
            name: 'B.JPG',
            extension: 'JPG',
            format: CameraFileFormat.jpeg,
            byteLength: 1,
            capturedAt: DateTime(2026, 11, 12, 6),
          ),
        ]),
        preferences: prefs,
      );
      addTearDown(controller.dispose);
      await controller.loadFiles();
      expect(controller.visibleFiles.map((file) => file.id), [
        'local-morning',
        'utc-midnight',
      ]);
      controller.setTimeOrder(GalleryTimeOrder.oldestFirst);
      await Future<void>.delayed(Duration.zero);
      expect(controller.visibleFiles.map((file) => file.id), [
        'utc-midnight',
        'local-morning',
      ]);
    },
  );

  test(
    'scan direction follows the sort order and restarts while incomplete',
    () async {
      final prefs = GalleryPreferences(store: MemoryStore());
      addTearDown(prefs.dispose);
      await prefs.ready;
      final adapter = DirectionRecordingAdapter();
      final controller = GalleryController(
        adapter: adapter,
        preferences: prefs,
      );
      addTearDown(controller.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(adapter.newestFirstCalls, [true]);
      controller.setTimeOrder(GalleryTimeOrder.oldestFirst);
      await Future<void>.delayed(Duration.zero);
      expect(adapter.newestFirstCalls, [true, false]);
    },
  );

  test('a completed scan re-sorts in place without re-enumerating', () async {
    final prefs = GalleryPreferences(store: MemoryStore());
    addTearDown(prefs.dispose);
    await prefs.ready;
    final adapter = DirectionRecordingAdapter()..morePages = false;
    final controller = GalleryController(adapter: adapter, preferences: prefs);
    addTearDown(controller.dispose);
    await Future<void>.delayed(Duration.zero);
    expect(adapter.newestFirstCalls, [true]);
    controller.setTimeOrder(GalleryTimeOrder.oldestFirst);
    await Future<void>.delayed(Duration.zero);
    expect(adapter.newestFirstCalls, [true]);
  });
}

class DirectionRecordingAdapter extends ListingAdapter {
  DirectionRecordingAdapter() : super([file('jpg', 'DSC_1.JPG')]);
  final newestFirstCalls = <bool>[];
  bool morePages = true;
  final lastPage = Completer<CameraPage<CameraFile>>();

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async {
    if (cursor != null) return lastPage.future;
    newestFirstCalls.add(newestFirst);
    return CameraPage(items: files, nextCursor: morePages ? 'next' : null);
  }
}

class CyclingCursorAdapter extends ListingAdapter {
  CyclingCursorAdapter() : super([]);
  final requests = <String?>[];

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async {
    requests.add(cursor);
    if (requests.length > 4) throw StateError('cursor cycle was not stopped');
    return switch (cursor) {
      null => CameraPage(
        items: [file('first', 'DSC_1.JPG')],
        nextCursor: 'page-a',
      ),
      'page-a' => CameraPage(
        items: [file('second', 'DSC_2.JPG')],
        nextCursor: 'page-b',
      ),
      'page-b' => CameraPage(
        items: [file('third', 'DSC_3.JPG')],
        nextCursor: 'page-a',
      ),
      _ => throw StateError('unexpected cursor'),
    };
  }
}

class DatedPagingAdapter extends ListingAdapter {
  DatedPagingAdapter() : super([]);
  final lastPage = Completer<CameraPage<CameraFile>>();

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => cursor == null
      ? CameraPage(
          items: [dated('new', 12), dated('unknown', null), dated('old', 10)],
          nextCursor: 'page-2',
        )
      : await lastPage.future;
}

CameraFile dated(String id, int? day) => CameraFile(
  id: id,
  name: '$id.JPG',
  extension: 'JPG',
  format: CameraFileFormat.jpeg,
  byteLength: 100,
  capturedAt: day == null ? null : DateTime(2026, 11, day),
);

Future<GalleryController> openDated(DatedPagingAdapter adapter) async {
  final prefs = GalleryPreferences(store: MemoryStore());
  addTearDown(prefs.dispose);
  final controller = GalleryController(adapter: adapter, preferences: prefs);
  addTearDown(controller.dispose);
  await prefs.ready;
  await controller.loadFiles();
  return controller;
}
