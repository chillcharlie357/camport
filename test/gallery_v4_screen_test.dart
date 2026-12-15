import 'dart:typed_data';

import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/features/gallery/format_filter_row.dart';
import 'package:camport/features/gallery/gallery_screen.dart';
import 'package:camport/features/gallery/photo_preview_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'gallery_screen_test.dart' show openFilters, openGallery;
import 'gallery_test.dart' show ListingAdapter;

class V4Adapter extends ListingAdapter {
  V4Adapter(super.files);

  int originalDownloads = 0;
  int listRequests = 0;
  final thumbnailRequests = <String>[];
  final missingThumbnails = <String>{};

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) {
    listRequests++;
    return super.listFiles(cursor: cursor, newestFirst: newestFirst);
  }

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async {
    thumbnailRequests.add(fileId);
    if (missingThumbnails.contains(fileId)) {
      throw CameraFileMissingException(fileId);
    }
    return null;
  }

  @override
  Stream<TransferProgress> downloadOriginal(
    String fileId,
    String destinationPath,
  ) {
    originalDownloads++;
    return Stream<TransferProgress>.error(
      StateError('Browsing must not download originals'),
    );
  }
}

class FlakyV4Adapter extends V4Adapter {
  FlakyV4Adapter(super.files);

  int failuresRemaining = 1;

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async {
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw StateError('camera offline');
    }
    return super.listFiles(cursor: cursor, newestFirst: newestFirst);
  }
}

List<CameraFile> v4Photos({int days = 3, int pairsPerDay = 6}) => [
  for (var day = 0; day < days; day++)
    for (var pair = 0; pair < pairsPerDay; pair++) ...[
      CameraFile(
        id: 'raw-$day-$pair',
        name: 'IMG_${day}_$pair.ARW',
        extension: 'ARW',
        format: CameraFileFormat.raw,
        byteLength: 100,
        capturedAt: DateTime(2026, 12, 10 - day, 12, pair),
        thumbnailKey: 'v1',
        directory: '/DCIM/${100 + day}',
      ),
      CameraFile(
        id: 'jpg-$day-$pair',
        name: 'IMG_${day}_$pair.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 100,
        capturedAt: DateTime(2026, 12, 10 - day, 12, pair),
        thumbnailKey: 'v1',
        directory: '/DCIM/${100 + day}',
      ),
    ],
];

CameraFile _single(
  String id,
  String name,
  DateTime capturedAt, {
  String directory = '/DCIM/100',
}) => CameraFile(
  id: id,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: 100,
  capturedAt: capturedAt,
  thumbnailKey: 'v1',
  directory: directory,
);

List<CameraFile> _mixedDay() {
  final time = DateTime(2026, 12, 10, 12);
  return [
    _single('raw-0-0', 'IMG_0_0.ARW', time),
    _single('jpg-0-0', 'IMG_0_0.JPG', time),
    _single('png', 'CAPTURE.PNG', time.subtract(const Duration(hours: 1))),
    _single('mp4', 'C0001.MP4', time.subtract(const Duration(hours: 2))),
  ];
}

double _relativeTop(WidgetTester tester, Finder finder) {
  final viewport = tester.getRect(find.byType(CustomScrollView));
  return tester.getRect(finder).top - viewport.top;
}

ScrollPosition _scrollPosition(WidgetTester tester) {
  final scrollable = find
      .descendant(
        of: find.byType(GalleryScreen),
        matching: find.byType(Scrollable),
      )
      .first;
  return tester.state<ScrollableState>(scrollable).position;
}

Future<double> _scrollAnchorIntoView(
  WidgetTester tester,
  ValueKey<String> anchorKey,
) async {
  final scrollable = find
      .descendant(
        of: find.byType(GalleryScreen),
        matching: find.byType(Scrollable),
      )
      .first;
  await tester.scrollUntilVisible(
    find.byKey(anchorKey),
    220,
    scrollable: scrollable,
  );
  await tester.pumpAndSettle();
  expect(_scrollPosition(tester).pixels, greaterThan(0));
  return _relativeTop(tester, find.byKey(anchorKey));
}

void main() {
  testWidgets(
    'changing time order keeps the scrolled photo anchored without originals',
    (tester) async {
      final adapter = V4Adapter(v4Photos());
      final preferences = await openGallery(tester, adapter: adapter);
      const anchorKey = ValueKey<String>('preview-raw-1-3');
      final before = await _scrollAnchorIntoView(tester, anchorKey);

      await openFilters(tester);
      await tester.tap(find.widgetWithText(ChoiceChip, '最早优先'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭筛选'));
      await tester.pumpAndSettle();

      expect(preferences.timeOrder.name, 'oldestFirst');
      expect(find.byKey(anchorKey), findsOneWidget);
      expect(_relativeTop(tester, find.byKey(anchorKey)), closeTo(before, 1));
      expect(adapter.originalDownloads, 0);
    },
  );

  testWidgets('changing merge keeps the scrolled photo anchored', (
    tester,
  ) async {
    final adapter = V4Adapter(v4Photos());
    await openGallery(tester, adapter: adapter);
    const anchorKey = ValueKey<String>('preview-raw-1-3');
    final before = await _scrollAnchorIntoView(tester, anchorKey);

    await openFilters(tester);
    await tester.tap(find.text('合并显示同名文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();

    expect(find.byKey(anchorKey), findsOneWidget);
    expect(_relativeTop(tester, find.byKey(anchorKey)), closeTo(before, 1));
    expect(adapter.originalDownloads, 0);
  });

  testWidgets('changing page size keeps the scrolled photo anchored', (
    tester,
  ) async {
    final adapter = V4Adapter(v4Photos());
    await openGallery(tester, adapter: adapter);
    const anchorKey = ValueKey<String>('preview-raw-1-3');
    final before = await _scrollAnchorIntoView(tester, anchorKey);

    await openFilters(tester);
    await tester.tap(find.byType(DropdownButton<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('10').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();

    expect(find.byKey(anchorKey), findsOneWidget);
    expect(_relativeTop(tester, find.byKey(anchorKey)), closeTo(before, 1));
    expect(adapter.originalDownloads, 0);
  });

  testWidgets(
    'returning from preview keeps the anchor and follows the swiped entry',
    (tester) async {
      final adapter = V4Adapter(v4Photos());
      await openGallery(tester, adapter: adapter);
      const anchorKey = ValueKey<String>('preview-raw-1-3');
      final before = await _scrollAnchorIntoView(tester, anchorKey);

      await tester.tap(find.byKey(anchorKey));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoPreviewScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byKey(anchorKey), findsOneWidget);
      expect(_relativeTop(tester, find.byKey(anchorKey)), closeTo(before, 1));
      expect(adapter.originalDownloads, 0);

      await tester.tap(find.byKey(anchorKey));
      await tester.pumpAndSettle();
      await tester.fling(find.byType(PageView), const Offset(-280, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.text('IMG_1_2.JPG'), findsWidgets);
      await tester.pageBack();
      await tester.pumpAndSettle();

      const swipedKey = ValueKey<String>('preview-raw-1-2');
      expect(find.byKey(swipedKey), findsOneWidget);
      expect(_relativeTop(tester, find.byKey(swipedKey)), closeTo(0, 1));
      expect(adapter.originalDownloads, 0);
    },
  );

  testWidgets(
    'rotating portrait and landscape keeps the scrolled photo anchored',
    (tester) async {
      final adapter = V4Adapter(v4Photos());
      await openGallery(tester, adapter: adapter);
      const anchorKey = ValueKey<String>('preview-raw-1-3');
      final before = await _scrollAnchorIntoView(tester, anchorKey);

      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(find.byKey(anchorKey), findsOneWidget);
      final landscapeTop = _relativeTop(tester, find.byKey(anchorKey));
      expect(landscapeTop, closeTo(before, 1));
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(find.byKey(anchorKey), findsOneWidget);
      expect(_relativeTop(tester, find.byKey(anchorKey)), closeTo(before, 1));
      expect(adapter.originalDownloads, 0);
    },
  );

  testWidgets(
    'filters run before merge in prototype order and keep physical selection',
    (tester) async {
      final adapter = V4Adapter(_mixedDay());
      await openGallery(tester, adapter: adapter);
      expect(find.text('3 项 · 4 个文件'), findsOneWidget);
      expect(find.text('已选 0 个文件'), findsOneWidget);

      await openFilters(tester);
      final sheet = find.byType(GalleryDisplaySheet);
      final labels = ['全部', 'JPEG', 'RAW', 'PNG', 'MP4'];
      final tops = [
        for (final label in labels)
          tester
              .getTopLeft(
                find.descendant(of: sheet, matching: find.text(label)),
              )
              .dy,
      ];
      for (var index = 1; index < tops.length; index++) {
        expect(tops[index], greaterThan(tops[index - 1]));
      }

      await tester.tap(find.widgetWithText(ListTile, 'RAW'));
      await tester.tap(find.byTooltip('关闭筛选'));
      await tester.pumpAndSettle();
      expect(find.text('1 项 · 1 个文件'), findsOneWidget);
      expect(find.text('RAW · 合并显示'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('select-raw-0-0')));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 个文件'), findsOneWidget);

      await openFilters(tester);
      await tester.tap(find.widgetWithText(ListTile, 'JPEG'));
      await tester.tap(find.byTooltip('关闭筛选'));
      await tester.pumpAndSettle();
      expect(find.text('JPEG · 合并显示'), findsOneWidget);
      expect(find.text('已选 1 个文件'), findsOneWidget);
      expect(
        tester
            .widget<Checkbox>(
              find.descendant(
                of: find.byKey(const ValueKey('preview-jpg-0-0')),
                matching: find.byType(Checkbox),
              ),
            )
            .value,
        isFalse,
      );

      for (final (label, key) in [
        ('PNG', 'select-png'),
        ('MP4', 'select-mp4'),
      ]) {
        await openFilters(tester);
        await tester.tap(find.widgetWithText(ListTile, label));
        await tester.tap(find.byTooltip('关闭筛选'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
      }
      expect(find.text('已选 3 个文件'), findsOneWidget);

      await openFilters(tester);
      await tester.tap(find.widgetWithText(ListTile, '全部'));
      await tester.tap(find.byTooltip('关闭筛选'));
      await tester.pumpAndSettle();
      expect(find.text('3 项 · 4 个文件'), findsOneWidget);
      expect(find.text('已选 3 个文件'), findsOneWidget);
      expect(find.text('部分已选'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('select-raw-0-0')));
      await tester.pumpAndSettle();
      expect(find.text('已选 4 个文件'), findsOneWidget);
      expect(find.text('部分已选'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('select-raw-0-0')));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 个文件'), findsOneWidget);
      expect(adapter.originalDownloads, 0);
    },
  );

  testWidgets(
    'day select-all, partial, cross-date and clear share one physical set',
    (tester) async {
      final adapter = V4Adapter(v4Photos(days: 2, pairsPerDay: 2));
      await openGallery(tester, adapter: adapter);
      const firstDay = ValueKey<String>('select-day-2026-12-10');
      const secondDay = ValueKey<String>('select-day-2026-12-09');
      expect(find.textContaining('已选'), findsOneWidget);
      expect(find.text('已选 0 个文件'), findsOneWidget);

      await tester.tap(find.byKey(firstDay));
      await tester.pumpAndSettle();
      expect(find.text('已选 4 个文件'), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(firstDay), matching: find.text('取消全选')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('select-raw-0-1')));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 个文件'), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(firstDay), matching: find.text('全选')),
        findsOneWidget,
      );

      final scrollable = find
          .descendant(
            of: find.byType(GalleryScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('select-raw-1-1')),
        220,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('select-raw-1-1')));
      await tester.pumpAndSettle();
      expect(find.text('已选 4 个文件'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.byKey(secondDay),
        -220,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(secondDay));
      await tester.pumpAndSettle();
      expect(find.text('已选 6 个文件'), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(secondDay), matching: find.text('取消全选')),
        findsOneWidget,
      );

      await tester.tap(find.text('清除'));
      await tester.pumpAndSettle();
      expect(find.text('已选 0 个文件'), findsOneWidget);
      expect(find.text('取消全选'), findsNothing);
      expect(adapter.originalDownloads, 0);
    },
  );

  testWidgets('changing display preferences keeps the chosen files', (
    tester,
  ) async {
    final adapter = V4Adapter(v4Photos(days: 1, pairsPerDay: 3));
    final preferences = await openGallery(tester, adapter: adapter);
    await tester.tap(find.byKey(const ValueKey('select-raw-0-2')));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个文件'), findsOneWidget);

    await openFilters(tester);
    await tester.tap(find.text('合并显示同名文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '最早优先'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();

    expect(preferences.mergeRawJpeg, isFalse);
    expect(preferences.timeOrder.name, 'oldestFirst');
    expect(find.text('已选 2 个文件'), findsOneWidget);
    expect(find.byType(Checkbox), findsWidgets);

    final scrollable = find
        .descendant(
          of: find.byType(GalleryScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    for (final id in ['raw-0-2', 'jpg-0-2']) {
      final checkboxKey = ValueKey('select-$id');
      await tester.scrollUntilVisible(
        find.byKey(checkboxKey),
        220,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      final checkbox = tester.widget<Checkbox>(
        find.descendant(
          of: find.byKey(checkboxKey),
          matching: find.byType(Checkbox),
        ),
      );
      expect(checkbox.value, isTrue);
    }
    expect(find.text('已选 2 个文件'), findsOneWidget);
    expect(adapter.originalDownloads, 0);
  });

  testWidgets('an empty camera shows a no-files state without layout errors', (
    tester,
  ) async {
    final adapter = V4Adapter([]);
    await openGallery(tester, adapter: adapter);

    expect(find.text('相机中没有文件'), findsOneWidget);
    expect(find.text('0 项 · 0 个文件'), findsOneWidget);
    expect(find.text('已选 0 个文件'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(adapter.originalDownloads, 0);
  });

  testWidgets('a format filter without matches explains the empty result', (
    tester,
  ) async {
    final adapter = V4Adapter(_mixedDay());
    await openGallery(tester, adapter: adapter);
    await openFilters(tester);
    await tester.tap(find.widgetWithText(ListTile, 'PNG'));
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    expect(find.text('1 项 · 1 个文件'), findsOneWidget);

    adapter.files.removeWhere((file) => file.id == 'png');
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新载入相机文件'));
    await tester.pumpAndSettle();

    expect(find.text('没有此格式的文件'), findsOneWidget);
    expect(find.text('0 项 · 0 个文件'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(adapter.originalDownloads, 0);
  });

  testWidgets('a failed first page explains the error and retries into files', (
    tester,
  ) async {
    final adapter = FlakyV4Adapter(v4Photos(days: 1, pairsPerDay: 2));
    await openGallery(tester, adapter: adapter);

    expect(find.text('相机文件载入失败'), findsOneWidget);
    expect(find.text('扫描暂停 · 已扫描 0 个文件，结果未完整'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(adapter.originalDownloads, 0);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('相机文件载入失败'), findsNothing);
    expect(find.byKey(const ValueKey('preview-raw-0-1')), findsOneWidget);
    expect(find.text('2 项 · 4 个文件'), findsOneWidget);
    expect(find.text('全库结果 · 共 4 个文件'), findsOneWidget);
    expect(adapter.originalDownloads, 0);
  });

  testWidgets('reloading after a camera deletion updates the grid selection', (
    tester,
  ) async {
    final adapter = V4Adapter(_mixedDay());
    await openGallery(tester, adapter: adapter);
    await tester.tap(find.byKey(const ValueKey('select-raw-0-0')));
    await tester.tap(find.byKey(const ValueKey('select-png')));
    await tester.pumpAndSettle();
    expect(find.text('已选 3 个文件'), findsOneWidget);

    adapter.files.removeWhere((file) => file.id == 'png');
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新载入相机文件'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('preview-png')), findsNothing);
    expect(find.text('已选 2 个文件'), findsOneWidget);
    expect(find.text('2 项 · 3 个文件'), findsOneWidget);
    expect(adapter.originalDownloads, 0);
  });

  testWidgets(
    'a camera-deleted thumbnail leaves the grid and selection consistent',
    (tester) async {
      final adapter = V4Adapter(v4Photos(days: 1, pairsPerDay: 6));
      await openGallery(tester, adapter: adapter);
      expect(adapter.thumbnailRequests, isNot(contains('jpg-0-0')));
      await tester.tap(find.byKey(const ValueKey('select-day-2026-12-10')));
      await tester.pump();
      expect(find.text('已选 12 个文件'), findsOneWidget);

      adapter.missingThumbnails.add('jpg-0-0');
      final scrollable = find
          .descendant(
            of: find.byType(GalleryScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('preview-raw-0-0')),
        220,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();

      expect(find.text('相机上已删除：IMG_0_0.JPG'), findsOneWidget);
      expect(find.text('已选 11 个文件'), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-raw-0-0')), findsOneWidget);
      expect(adapter.originalDownloads, 0);
    },
  );

  testWidgets('light and dark themes render across portrait and landscape', (
    tester,
  ) async {
    for (final theme in [ThemeData.light(), ThemeData.dark()]) {
      final adapter = V4Adapter(v4Photos(days: 1, pairsPerDay: 3));
      await openGallery(tester, adapter: adapter, theme: theme);
      final context = tester.element(
        find.byKey(const ValueKey('preview-raw-0-2')),
      );
      expect(Theme.of(context).brightness, theme.brightness);
      final expected = Theme.of(context).colorScheme.surface;
      final surfaces = tester.widgetList<Material>(
        find.ancestor(
          of: find.byKey(const ValueKey('preview-raw-0-2')),
          matching: find.byType(Material),
        ),
      );
      expect(surfaces.any((material) => material.color == expected), isTrue);
      expect(find.text('已选 0 个文件'), findsOneWidget);
      expect(find.text('全选'), findsOneWidget);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(find.text('已选 0 个文件'), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-raw-0-2')), findsOneWidget);
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(adapter.originalDownloads, 0);
    }
  });

  testWidgets('thumbnails load only for the viewport and one prefetch row', (
    tester,
  ) async {
    final adapter = V4Adapter(v4Photos(days: 3, pairsPerDay: 6));
    await openGallery(tester, adapter: adapter);

    expect(adapter.thumbnailRequests, isNotEmpty);
    expect(adapter.thumbnailRequests.length, lessThanOrEqualTo(8));
    expect(
      adapter.thumbnailRequests.toSet().length,
      adapter.thumbnailRequests.length,
    );
    expect(
      adapter.thumbnailRequests.every((id) => id.startsWith('jpg-')),
      isTrue,
    );
    expect(adapter.originalDownloads, 0);

    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(adapter.thumbnailRequests.length, lessThanOrEqualTo(8));
    expect(
      adapter.thumbnailRequests.toSet().length,
      adapter.thumbnailRequests.length,
    );

    final position = _scrollPosition(tester);
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('preview-raw-2-0')), findsOneWidget);
    expect(adapter.thumbnailRequests, contains('jpg-2-0'));
    expect(
      adapter.thumbnailRequests.toSet().length,
      adapter.thumbnailRequests.length,
    );
    expect(adapter.originalDownloads, 0);
  });
}
