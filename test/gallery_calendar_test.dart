import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/features/gallery/format_filter_row.dart';
import 'package:camport/features/gallery/gallery_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'gallery_screen_test.dart'
    show DelayedFirstPageAdapter, ScreenDatedAdapter, openFilters, openGallery;
import 'gallery_test.dart' show ListingAdapter, MemoryStore;

CameraFile photo(String name, DateTime? capturedAt) => CameraFile(
  id: name,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: 100,
  capturedAt: capturedAt,
);

void main() {
  testWidgets(
    'calendar opens before the first scan and enables dates as files arrive',
    (tester) async {
      final camera = DelayedFirstPageAdapter();
      final preferences = GalleryPreferences(store: MemoryStore());
      addTearDown(preferences.dispose);
      await preferences.ready;
      await tester.pumpWidget(
        MaterialApp(
          home: GalleryScreen(adapter: camera, preferences: preferences),
        ),
      );
      final today = DateTime.now();
      await tester.tap(find.text('全部日期'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('${today.year}年${today.month}月'), findsOneWidget);
      await tester.tap(find.text('12'));
      await tester.pump();
      expect(find.text('查看 全部日期 · 已扫描 0 个文件'), findsOneWidget);

      camera.page.complete(
        CameraPage(
          items: [photo('first.JPG', DateTime(today.year, today.month, 12))],
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('12'));
      await tester.pumpAndSettle();
      expect(find.text('查看 ${today.month} 月 12 日 · 共 1 个文件'), findsOneWidget);
    },
  );

  testWidgets(
    'swiping across years and empty months never changes the pending date',
    (tester) async {
      final files = [
        photo('dec.JPG', DateTime.utc(2023, 12, 31, 23, 59)),
        photo('jan.JPG', DateTime(2024, 1, 1)),
      ];
      await openGallery(tester, adapter: ListingAdapter(files));
      await tester.tap(find.text('全部日期'));
      await tester.pumpAndSettle();
      expect(find.text('2024年1月'), findsOneWidget);
      await tester.tap(find.text('1'));
      await tester.pumpAndSettle();
      expect(find.text('查看 1 月 1 日 · 共 1 个文件'), findsOneWidget);

      await tester.drag(find.text('1'), const Offset(240, 0));
      await tester.pumpAndSettle();
      expect(find.text('2023年12月'), findsOneWidget);
      const pending = '查看 2024 年 1 月 1 日 · 共 1 个文件';
      expect(find.text(pending), findsOneWidget);

      await tester.drag(find.text('31'), const Offset(240, 0));
      await tester.pumpAndSettle();
      expect(find.text('2023年11月'), findsOneWidget);
      expect(find.text(pending), findsOneWidget);
      await tester.drag(find.text('16'), const Offset(-240, 0));
      await tester.pumpAndSettle();
      expect(find.text('2023年12月'), findsOneWidget);
      await tester.tap(find.text('31'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('下个月'));
      await tester.pumpAndSettle();
      expect(find.text('2024年1月'), findsOneWidget);
      await tester.tap(find.text('查看 2023 年 12 月 31 日 · 共 1 个文件'));
      await tester.pumpAndSettle();
      expect(find.text('2023-12-31'), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-dec.JPG')), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-jan.JPG')), findsNothing);
    },
  );

  testWidgets('leap day is selectable and applies to the gallery', (
    tester,
  ) async {
    final files = [photo('feb.JPG', DateTime(2024, 2, 29))];
    await openGallery(tester, adapter: ListingAdapter(files));
    await tester.tap(find.text('全部日期'));
    await tester.pumpAndSettle();
    expect(find.text('2024年2月'), findsOneWidget);
    await tester.tap(find.text('29'));
    await tester.pumpAndSettle();
    expect(find.text('查看 2 月 29 日 · 共 1 个文件'), findsOneWidget);
    await tester.tap(find.text('查看 2 月 29 日 · 共 1 个文件'));
    await tester.pumpAndSettle();
    expect(find.text('2024-02-29'), findsOneWidget);
  });

  testWidgets('year jump reaches a distant year and continues by month', (
    tester,
  ) async {
    final files = [
      photo('a.JPG', DateTime(2025, 6, 15)),
      photo('b.JPG', DateTime(2023, 4, 1)),
    ];
    await openGallery(tester, adapter: ListingAdapter(files));
    await tester.tap(find.text('全部日期'));
    await tester.pumpAndSettle();
    expect(find.text('2025年6月'), findsOneWidget);
    await tester.tap(find.byTooltip('选择年份'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2023'));
    await tester.pumpAndSettle();
    expect(find.text('2023年6月'), findsOneWidget);
    await tester.tap(find.byTooltip('上个月'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('上个月'));
    await tester.pumpAndSettle();
    expect(find.text('2023年4月'), findsOneWidget);
    await tester.tap(find.text('1'));
    await tester.pumpAndSettle();
    expect(find.text('查看 4 月 1 日 · 共 1 个文件'), findsOneWidget);
  });

  testWidgets('year navigation works even when no camera dates are known', (
    tester,
  ) async {
    await openGallery(
      tester,
      adapter: ListingAdapter([photo('unknown.JPG', null)]),
    );
    final today = DateTime.now();
    await tester.tap(find.text('全部日期'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('选择年份'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('${today.year - 4}'));
    await tester.pumpAndSettle();
    expect(find.text('${today.year - 4}年${today.month}月'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, '未知日期'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看 未知日期 · 共 1 个文件'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, '未知日期'), findsOneWidget);
    expect(find.byKey(const ValueKey('select-day-unknown')), findsOneWidget);
    expect(find.byKey(const ValueKey('preview-unknown.JPG')), findsOneWidget);
  });

  testWidgets('a late RAW updates the pending count without moving the month', (
    tester,
  ) async {
    final camera = ScreenDatedAdapter(
      firstPage: [
        photo('pair.JPG', DateTime(2024, 1, 1)),
        photo('unknown.JPG', null),
      ],
    );
    await openGallery(tester, adapter: camera);
    await tester.tap(find.text('全部日期'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下个月'));
    await tester.pumpAndSettle();
    expect(find.text('查看 1 月 1 日 · 已扫描 1 个文件'), findsOneWidget);
    camera.page.complete(
      CameraPage(
        items: [
          photo('pair.ARW', DateTime(2024, 1, 1)),
          photo('other.JPG', DateTime(2024, 3, 14)),
        ],
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('2024年2月'), findsOneWidget);
    await tester.tap(find.text('查看 1 月 1 日 · 共 2 个文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1 项 · 2 个文件 ·'), findsOneWidget);
  });

  testWidgets('format filter narrows calendar counts', (tester) async {
    final files = [
      photo('pair.JPG', DateTime(2024, 1, 1)),
      photo('pair.ARW', DateTime(2024, 1, 1)),
      photo('unknown.JPG', null),
    ];
    await openGallery(tester, adapter: ListingAdapter(files));
    await openFilters(tester);
    final formats = find.byType(GalleryDisplaySheet);
    await tester.tap(find.descendant(of: formats, matching: find.text('RAW')));
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部日期'));
    await tester.pumpAndSettle();
    expect(find.text('2024年1月'), findsOneWidget);
    await tester.tap(find.text('1'));
    await tester.pumpAndSettle();
    expect(find.text('查看 1 月 1 日 · 共 1 个文件'), findsOneWidget);
  });

  testWidgets('closing the sheet keeps the previous filter', (tester) async {
    final files = [
      photo('a.JPG', DateTime(2024, 1, 10)),
      photo('b.JPG', DateTime(2024, 1, 11)),
    ];
    await openGallery(tester, adapter: ListingAdapter(files));
    await tester.tap(find.text('全部日期'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('10'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看 1 月 10 日 · 共 1 个文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2024-01-10'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('11'));
    await tester.pumpAndSettle();
    expect(find.text('查看 1 月 11 日 · 共 1 个文件'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('2024-01-10'), findsOneWidget);
    expect(find.byKey(const ValueKey('preview-a.JPG')), findsOneWidget);
    expect(find.byKey(const ValueKey('preview-b.JPG')), findsNothing);
  });

  testWidgets('clear returns to all dates on confirm', (tester) async {
    final files = [
      photo('a.JPG', DateTime(2024, 1, 10)),
      photo('b.JPG', DateTime(2024, 1, 11)),
    ];
    await openGallery(tester, adapter: ListingAdapter(files));
    await tester.tap(find.text('全部日期'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('10'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看 1 月 10 日 · 共 1 个文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2024-01-10'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部日期'));
    await tester.pumpAndSettle();
    expect(find.text('查看 全部日期 · 共 2 个文件'), findsOneWidget);
    await tester.tapAt(const Offset(20, 30));
    await tester.pumpAndSettle();
    expect(find.text('2024-01-10'), findsOneWidget);
    await tester.tap(find.text('2024-01-10'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();
    expect(find.text('查看 全部日期 · 共 2 个文件'), findsOneWidget);
    await tester.tap(find.text('查看 全部日期 · 共 2 个文件'));
    await tester.pumpAndSettle();
    expect(find.text('全部日期'), findsOneWidget);
    expect(find.textContaining('2 项 · 2 个文件 ·'), findsOneWidget);
  });

  testWidgets('large text keeps the sixth week and confirmation reachable', (
    tester,
  ) async {
    await openGallery(
      tester,
      size: const Size(320, 640),
      textScale: 2,
      adapter: ListingAdapter([photo('last.JPG', DateTime(2024, 9, 30))]),
    );
    await tester.tap(find.text('全部日期'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('30'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('30'));
    await tester.pumpAndSettle();
    final confirm = find.text('查看 9 月 30 日 · 共 1 个文件');
    await tester.ensureVisible(confirm);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(find.text('2024-09-30'), findsOneWidget);
  });
}
