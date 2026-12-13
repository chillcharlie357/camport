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
  Future<GalleryController> open(PagingAdapter adapter) async {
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
    return CameraPage(
      items: files,
      nextCursor: morePages ? 'next' : null,
    );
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
