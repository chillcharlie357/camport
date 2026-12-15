import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/features/gallery/gallery_feed.dart';
import 'package:camport/features/gallery/gallery_controller.dart';
import 'package:camport/features/gallery/gallery_selection.dart';
import 'package:flutter_test/flutter_test.dart';

import 'gallery_test.dart' show ListingAdapter, MemoryStore;

CameraFile _photo(
  String id,
  String name,
  DateTime? capturedAt, {
  String directory = '/DCIM/100',
  int byteLength = 100,
}) => CameraFile(
  id: id,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: byteLength,
  capturedAt: capturedAt,
  thumbnailKey: 'thumb-$id',
  directory: directory,
);

Future<GalleryController> _controller(
  List<CameraFile> files, {
  bool merge = true,
}) async {
  final preferences = GalleryPreferences(store: MemoryStore());
  addTearDown(preferences.dispose);
  await preferences.ready;
  preferences.setMergeRawJpeg(merge);
  final controller = GalleryController(
    adapter: ListingAdapter(files),
    preferences: preferences,
    initialFiles: files,
    autoLoad: false,
  );
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  test('day selection shares one physical set across partial and cross-date selection', () async {
    final day = DateTime(2026, 12, 1);
    final raw = _photo(
      'raw',
      'DSC_0001.ARW',
      day.add(const Duration(hours: 2)),
    );
    final jpeg = _photo(
      'jpeg',
      'DSC_0001.JPG',
      day.add(const Duration(hours: 2)),
    );
    final png = _photo('png', 'CAPTURE.PNG', day.add(const Duration(hours: 1)));
    final video = _photo('mp4', 'C0001.MP4', day);
    final older = _photo('older', 'DSC_0002.JPG', DateTime(2026, 11, 30, 12));
    final controller = await _controller([raw, jpeg, png, video, older]);

    expect(controller.allSelectedForDate('2026-12-01'), isFalse);
    controller.toggleDateSelection('2026-12-01');

    expect(controller.allSelectedForDate('2026-12-01'), isTrue);
    expect(controller.selectedFileIds, {'raw', 'jpeg', 'png', 'mp4'});
    expect(controller.selectedFiles, hasLength(4));

    final pair = controller.visibleEntries.firstWhere(
      (entry) => entry.members.any((file) => file.id == 'raw'),
    );
    controller.toggleSelection(jpeg);
    expect(controller.selectionFor(pair), isNull);
    expect(controller.allSelectedForDate('2026-12-01'), isFalse);

    controller.toggleDateSelection('2026-12-01');
    expect(controller.selectedFileIds, {'raw', 'jpeg', 'png', 'mp4'});
    controller.toggleDateSelection('2026-11-30');
    expect(controller.selectedFileIds, {'raw', 'jpeg', 'png', 'mp4', 'older'});

    controller.clearSelection();
    expect(controller.selectedFileIds, isEmpty);
    expect(controller.selectedFiles, isEmpty);
    expect(controller.allSelectedForDate('2026-12-01'), isFalse);
  });

  test('feed headers and day selection use the same entry date key', () async {
    final raw = _photo('raw', 'DSC_0001.ARW', DateTime(2026, 12, 2));
    final jpeg = _photo('jpeg', 'DSC_0001.JPG', DateTime(2026, 12, 1));
    final newer = _photo('newer', 'DSC_0002.JPG', DateTime(2026, 12, 3));
    final controller = await _controller([raw, jpeg, newer]);
    final pair = controller.visibleEntries.firstWhere(
      (entry) => entry.members.length == 2,
    );
    expect(galleryEntryDateKey(pair), '2026-12-01');

    final feed = GalleryFeed(
      entries: controller.visibleEntries,
      columns: 3,
      tileHeight: 100,
      headerHeight: 40,
      pageSize: 8,
      date: galleryEntryDateKey(pair),
    );

    expect(feed.rows[feed.center].date, '2026-12-01');
    expect(feed.center, 1);
  });

  test(
    'merge and format filters never change physical counts or selection',
    () async {
      final time = DateTime(2026, 12, 1, 12);
      final files = [
        _photo('raw', 'DSC_0001.ARW', time),
        _photo('jpeg', 'DSC_0001.JPG', time),
        _photo('png', 'CAPTURE.PNG', time),
        _photo('mp4', 'C0001.MP4', time),
      ];
      final controller = await _controller(files);

      expect(controller.visibleFiles, hasLength(4));
      expect(controller.visibleEntries, hasLength(3));
      controller.toggleDateSelection('2026-12-01');
      final selected = controller.selectedFileIds;
      expect(selected, {'raw', 'jpeg', 'png', 'mp4'});

      controller.setMergeRawJpeg(false);
      expect(controller.visibleFiles, hasLength(4));
      expect(controller.visibleEntries, hasLength(4));
      expect(controller.selectedFileIds, selected);

      for (final format in [
        CameraFileFormat.jpeg,
        CameraFileFormat.raw,
        CameraFileFormat.png,
        CameraFileFormat.mp4,
        null,
      ]) {
        controller.selectFormat(format);
        expect(controller.filters.first.count, 4);
        expect(
          controller.visibleEntries.expand((entry) => entry.members).length,
          controller.visibleFiles.length,
        );
        expect(controller.selectedFileIds, selected);
      }
    },
  );

  test(
    'format filters run before merging for every supported format',
    () async {
      final time = DateTime(2026, 12, 1, 12);
      final files = [
        _photo('pair-raw', 'DSC_0001.ARW', time),
        _photo('pair-jpeg', 'DSC_0001.JPG', time),
        _photo('png', 'CAPTURE.PNG', time.subtract(const Duration(hours: 1))),
        _photo('mp4', 'C0001.MP4', time.subtract(const Duration(hours: 2))),
      ];
      final controller = await _controller(files);

      expect(controller.scannedCount, 4);
      expect(controller.visibleFiles.map((file) => file.id), [
        'pair-raw',
        'pair-jpeg',
        'png',
        'mp4',
      ]);
      expect(controller.visibleEntries, hasLength(3));
      expect(controller.visibleEntries.first.members.map((file) => file.id), [
        'pair-raw',
        'pair-jpeg',
      ]);
      expect(
        controller.filters.map((filter) => (filter.format, filter.count)),
        [
          (null, 4),
          (CameraFileFormat.jpeg, 1),
          (CameraFileFormat.raw, 1),
          (CameraFileFormat.png, 1),
          (CameraFileFormat.mp4, 1),
        ],
      );

      controller.selectFormat(CameraFileFormat.jpeg);
      expect(controller.visibleFiles.map((file) => file.id), ['pair-jpeg']);
      expect(controller.visibleEntries.single.members.map((file) => file.id), [
        'pair-jpeg',
      ]);
      expect(controller.visibleEntries.single.formatLabel, 'JPEG');

      controller.selectFormat(CameraFileFormat.raw);
      expect(controller.visibleFiles.map((file) => file.id), ['pair-raw']);
      expect(controller.visibleEntries.single.members.map((file) => file.id), [
        'pair-raw',
      ]);
      expect(controller.visibleEntries.single.formatLabel, 'RAW');

      controller.selectFormat(CameraFileFormat.png);
      expect(controller.visibleFiles.map((file) => file.id), ['png']);
      controller.selectFormat(CameraFileFormat.mp4);
      expect(controller.visibleFiles.map((file) => file.id), ['mp4']);
      expect(controller.scannedCount, 4);
      expect(controller.filters.first.count, 4);

      controller.selectFormat(null);
      controller.toggleDateSelection('2026-12-01');
      final physical = controller.selectedFileIds;
      expect(physical, {'pair-raw', 'pair-jpeg', 'png', 'mp4'});

      controller.selectFormat(CameraFileFormat.raw);
      expect(controller.allSelectedForDate('2026-12-01'), isTrue);
      controller.toggleDateSelection('2026-12-01');
      expect(controller.selectedFileIds, {'pair-jpeg', 'png', 'mp4'});

      controller.selectFormat(null);
      final merged = controller.visibleEntries.first;
      expect(merged.members, hasLength(2));
      expect(controller.selectionFor(merged), isNull);
      expect(controller.selectedCount, 3);
      expect(controller.selectedFiles, hasLength(3));
    },
  );

  test('cross-date controllers share one physical selection set', () async {
    final dayOne = DateTime(2026, 12, 1, 12);
    final dayTwo = DateTime(2026, 11, 30, 12);
    final firstFiles = [
      _photo('raw', 'DSC_0001.ARW', dayOne),
      _photo('jpeg', 'DSC_0001.JPG', dayOne),
    ];
    final secondFiles = [_photo('older', 'DSC_0002.JPG', dayTwo)];
    final preferences = GalleryPreferences(store: MemoryStore());
    addTearDown(preferences.dispose);
    await preferences.ready;
    preferences.setMergeRawJpeg(true);
    final selection = GallerySelection();
    addTearDown(selection.dispose);
    final first = GalleryController(
      adapter: ListingAdapter(firstFiles),
      preferences: preferences,
      selection: selection,
      initialFiles: firstFiles,
      autoLoad: false,
    );
    final second = GalleryController(
      adapter: ListingAdapter(secondFiles),
      preferences: preferences,
      selection: selection,
      initialFiles: secondFiles,
      autoLoad: false,
    );
    addTearDown(first.dispose);
    addTearDown(second.dispose);

    first.toggleDateSelection('2026-12-01');
    expect(first.allSelectedForDate('2026-12-01'), isTrue);
    expect(selection.ids, {'raw', 'jpeg'});

    second.toggleDateSelection('2026-11-30');
    expect(second.allSelectedForDate('2026-11-30'), isTrue);
    expect(selection.ids, {'raw', 'jpeg', 'older'});
    expect(second.selectedFiles, hasLength(3));

    second.clearSelection();
    expect(selection.isEmpty, isTrue);
    expect(first.allSelectedForDate('2026-12-01'), isFalse);
    expect(second.allSelectedForDate('2026-11-30'), isFalse);
  });

  test('overlapping pagination pages keep each physical file once', () async {
    final preferences = GalleryPreferences(store: MemoryStore());
    addTearDown(preferences.dispose);
    await preferences.ready;
    final controller = GalleryController(
      adapter: _OverlappingPagesAdapter([
        CameraPage(
          items: [
            _photo('first', 'DSC_0001.JPG', DateTime(2026, 12, 1)),
            _photo('second', 'DSC_0002.JPG', DateTime(2026, 12, 1)),
          ],
          nextCursor: 'page-2',
        ),
        CameraPage(
          items: [
            _photo('second', 'DSC_0002.JPG', DateTime(2026, 12, 1)),
            _photo('third', 'DSC_0003.JPG', DateTime(2026, 12, 1)),
          ],
          nextCursor: 'page-3',
        ),
        CameraPage(
          items: [_photo('third', 'DSC_0003.JPG', DateTime(2026, 12, 1))],
        ),
      ]),
      preferences: preferences,
      autoLoad: false,
    );
    addTearDown(controller.dispose);
    await controller.loadFiles();
    for (var turn = 0; turn < 20; turn++) {
      await Future<void>.delayed(Duration.zero);
    }

    expect(controller.visibleFiles.map((file) => file.id), [
      'first',
      'second',
      'third',
    ]);
    expect(controller.scannedCount, 3);
    expect(controller.hasMore, isFalse);
    expect(controller.isLoadingMore, isFalse);
    expect(controller.loadMoreError, isNull);
    expect(controller.scanStatus, '全库结果 · 共 3 个文件');
  });

  test('removing a camera-deleted file updates list and selection', () async {
    final time = DateTime(2026, 12, 1);
    final controller = await _controller([
      _photo('raw', 'DSC_0001.ARW', time),
      _photo('jpeg', 'DSC_0001.JPG', time),
      _photo('png', 'CAPTURE.PNG', time),
    ]);
    controller.toggleDateSelection('2026-12-01');
    expect(controller.selectedFileIds, {'raw', 'jpeg', 'png'});

    expect(
      controller.removeFile('raw', sourceVersion: 'wrong-version'),
      isFalse,
    );
    expect(controller.visibleFiles, hasLength(3));

    expect(controller.removeFile('raw', sourceVersion: 'thumb-raw'), isTrue);
    expect(controller.visibleFiles.map((file) => file.id), ['jpeg', 'png']);
    expect(controller.visibleEntries, hasLength(2));
    expect(controller.selectedFileIds, {'jpeg', 'png'});
    expect(controller.removeFile('raw'), isFalse);
  });
}

class _OverlappingPagesAdapter extends ListingAdapter {
  _OverlappingPagesAdapter(this.pages) : super([]);

  final List<CameraPage<CameraFile>> pages;
  var _index = 0;

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => pages[_index++];
}
