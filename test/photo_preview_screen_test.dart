import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/features/gallery/photo_preview_layout.dart';
import 'package:camport/features/gallery/format_filter_row.dart';
import 'package:camport/features/gallery/preview_import_result.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'gallery_screen_test.dart' show openFilters, openGallery;
import 'gallery_test.dart' show file;
import 'gallery_thumbnail_test.dart' show ThumbnailListingAdapter;

Future<void> swipe(WidgetTester tester, double distance) async {
  await tester.dragFrom(const Offset(195, 300), Offset(distance, 0));
  await tester.pumpAndSettle();
}

Future<void> openPreviewFilters(WidgetTester tester) async {
  await tester.tap(find.byTooltip('显示设置'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('筛选与显示'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('browsing beyond the grid requests thumbnails only', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    final imported = <String>[];
    await openGallery(
      tester,
      adapter: camera,
      cameraName: '相机',
      onImportForView: (files) async {
        imported.addAll(files.map((file) => file.id));
        return PreviewImportResult.empty;
      },
    );
    expect(camera.requests, isNot(contains('20')));
    await tester.tap(find.byKey(const ValueKey('preview-2')));
    await tester.pumpAndSettle();
    for (var page = 3; page <= 20; page++) {
      await tester.timedDrag(
        find.byType(PageView),
        const Offset(-265, 0),
        const Duration(milliseconds: 450),
      );
      await tester.pumpAndSettle();
    }
    expect(camera.requests, contains('20'));
    expect(find.bySemanticsLabel('DSC_20.JPG 缩略图'), findsOneWidget);
    await tester.tap(find.byTooltip('放大查看'));
    await tester.pumpAndSettle();
    expect(imported, isEmpty);
    expect(camera.originalRequests, 0);
  });

  testWidgets('landscape leaves room for the photo and accessible controls', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    camera.files
      ..clear()
      ..addAll([file('raw', 'PAIR.ARW'), file('jpeg', 'PAIR.JPG')]);
    await openGallery(
      tester,
      adapter: camera,
      cameraName: '相机',
      onImportForView: (_) async => PreviewImportResult.empty,
    );
    await tester.tap(find.byKey(const ValueKey('preview-raw')));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    final photo = find.bySemanticsLabel('PAIR.JPG 缩略图');
    expect(tester.getRect(photo).height, greaterThan(160));
    expect(find.byTooltip('放大查看').hitTestable(), findsOneWidget);
    expect(find.byKey(photoPreviewDownloadKey).hitTestable(), findsOneWidget);
    expect(camera.originalRequests, 0);
  });

  for (final order in GalleryTimeOrder.values) {
    testWidgets(
      'preserves filtered $order selection and returns to the last photo',
      (tester) async {
        final camera = ThumbnailListingAdapter();
        camera.files
          ..clear()
          ..addAll([
            for (final hour in [7, 1, 8, 2, 9, 3, 10, 4, 11, 5, 6])
              CameraFile(
                id: '$hour',
                name: 'SHOT_$hour.JPG',
                extension: 'JPG',
                format: CameraFileFormat.jpeg,
                byteLength: 100,
                capturedAt: DateTime(2026, 11, 10, hour),
              ),
            CameraFile(
              id: 'raw',
              name: 'RAW.ARW',
              extension: 'ARW',
              format: CameraFileFormat.raw,
              byteLength: 100,
              capturedAt: DateTime(2026, 11, 10, 6, 30),
            ),
            file('undated', 'UNDATED.JPG'),
          ]);
        final imported = <String>[];
        final preferences = await openGallery(
          tester,
          adapter: camera,
          cameraName: '相机',
          onImport: (files, _) async =>
              imported.addAll(files.map((file) => file.id)),
        );
        preferences.setSelectedDate('2026-11-10');
        preferences.setTimeOrder(order);
        await tester.pumpAndSettle();
        await openFilters(tester);
        await tester.tap(
          find.descendant(
            of: find.byType(GalleryDisplaySheet),
            matching: find.text('JPEG'),
          ),
        );
        await tester.tap(find.byTooltip('关闭筛选'));
        await tester.pumpAndSettle();
        final newest = order == GalleryTimeOrder.newestFirst;
        final selected = newest ? '11' : '1';
        await tester.tap(find.byKey(ValueKey('select-$selected')));
        await tester.pumpAndSettle();
        final tile = find.byKey(const ValueKey('preview-6'));
        await tester.drag(find.byType(CustomScrollView), const Offset(0, -510));
        await tester.pumpAndSettle();
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(find.text('6 / 11'), findsOneWidget);
        expect(find.bySemanticsLabel('SHOT_6.JPG 缩略图'), findsOneWidget);
        await swipe(tester, -280);
        final next = newest ? 'SHOT_5.JPG' : 'SHOT_7.JPG';
        expect(find.bySemanticsLabel('$next 缩略图'), findsOneWidget);
        expect(find.text('7 / 11'), findsOneWidget);
        await swipe(tester, 280);
        await swipe(tester, 280);
        final previous = newest ? 'SHOT_7.JPG' : 'SHOT_5.JPG';
        expect(find.bySemanticsLabel('$previous 缩略图'), findsOneWidget);
        expect(camera.originalRequests, 0);

        await tester.pageBack();
        await tester.pumpAndSettle();
        final viewed = camera.files.firstWhere((file) => file.name == previous);
        final returned = find.byKey(ValueKey('preview-${viewed.id}'));
        expect(
          tester
              .getRect(returned)
              .overlaps(tester.getRect(find.byType(CustomScrollView))),
          isTrue,
        );
        expect(find.text('已选 1 个文件'), findsOneWidget);
        await tester.drag(find.byType(CustomScrollView), const Offset(0, 650));
        await tester.pumpAndSettle();
        expect(find.text('2026-11-10'), findsOneWidget);
        expect(find.text(newest ? '最新优先' : '最早优先'), findsOneWidget);
        expect(find.textContaining('合并显示'), findsOneWidget);
        await tester.tap(find.text('导入'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('加入导入队列'));
        await tester.pumpAndSettle();
        expect(imported, [selected]);
      },
    );
  }

  testWidgets('filtering down to one visible file keeps it on screen', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    camera.files
      ..clear()
      ..addAll([file('first', 'FIRST.JPG'), file('only', 'ONLY.PNG')]);
    await openGallery(tester, adapter: camera);
    await tester.tap(find.byKey(const ValueKey('preview-first')));
    await tester.pumpAndSettle();
    await openPreviewFilters(tester);
    await tester.tap(find.text('PNG'));
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 1'), findsOneWidget);
    expect(find.byTooltip('上一张'), findsNothing);
    expect(find.byTooltip('下一张'), findsNothing);
    await swipe(tester, -280);
    await swipe(tester, 280);
    expect(find.bySemanticsLabel('ONLY.PNG 缩略图'), findsOneWidget);
    expect(camera.originalRequests, 0);
  });

  testWidgets('pinch and zoom controls pan the image without paging', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter(
      thumbnailBytes: img.encodeJpg(img.Image(width: 640, height: 480)),
    );
    await openGallery(tester, adapter: camera);
    await tester.tap(find.byKey(const ValueKey('preview-2')));
    await tester.pumpAndSettle();
    final photo = find.bySemanticsLabel('DSC_2.JPG 缩略图');
    final width = tester.getRect(photo).width;
    final center = tester.getCenter(photo);
    final left = await tester.startGesture(center - const Offset(35, 0));
    final right = await tester.startGesture(center + const Offset(35, 0));
    for (var step = 0; step < 6; step++) {
      await left.moveBy(const Offset(-12, 0));
      await right.moveBy(const Offset(12, 0));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await left.up();
    await right.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(photo).width, greaterThan(width));
    final beforePan = tester.getCenter(photo);
    await swipe(tester, -280);
    expect(find.text('3 / 100'), findsOneWidget);
    expect(tester.getCenter(photo).dx, lessThan(beforePan.dx));
    await tester.tap(find.byTooltip('缩小查看'));
    await tester.pumpAndSettle();
    expect(tester.getRect(photo).width, width);
    await tester.tap(find.byTooltip('放大查看'));
    await tester.pumpAndSettle();
    expect(tester.getRect(photo).width, greaterThan(width));
    expect(tester.getCenter(photo), center);
    expect(find.byTooltip('下一张'), findsNothing);
    await tester.tap(find.byTooltip('缩小查看'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('下一张'));
    await tester.pumpAndSettle();
    final next = find.bySemanticsLabel('DSC_3.ARW 缩略图');
    expect(tester.getRect(next).width, width);
    await swipe(tester, -280);
    expect(find.text('5 / 100'), findsOneWidget);
    expect(camera.originalRequests, 0);
  });

  testWidgets(
    'split names open at the tapped file and swipes stop at both ends',
    (tester) async {
      final camera = ThumbnailListingAdapter();
      camera.files
        ..clear()
        ..addAll([file('raw', 'PAIR.ARW'), file('jpeg', 'PAIR.JPG')]);
      final preferences = await openGallery(tester, adapter: camera);
      preferences.setMergeRawJpeg(false);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('preview-jpeg')));
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('PAIR.JPG 缩略图'), findsOneWidget);
      expect(find.text('2 / 2'), findsOneWidget);
      expect(find.byTooltip('下一张'), findsNothing);
      await swipe(tester, -280);
      expect(find.text('2 / 2'), findsOneWidget);
      await swipe(tester, 280);
      expect(find.bySemanticsLabel('PAIR.ARW 缩略图'), findsOneWidget);
      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.byTooltip('上一张'), findsNothing);
      await swipe(tester, 280);
      expect(find.text('1 / 2'), findsOneWidget);
      await swipe(tester, -280);
      expect(find.bySemanticsLabel('PAIR.JPG 缩略图'), findsOneWidget);
      expect(camera.originalRequests, 0);
    },
  );

  testWidgets('opens the tapped card and steps by visible card with arrows', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    camera.files
      ..clear()
      ..addAll([
        file('first', 'FIRST.JPG'),
        file('raw', 'PAIR.ARW'),
        file('jpeg', 'PAIR.JPG'),
        file('last', 'LAST.JPG'),
      ]);
    await openGallery(tester, adapter: camera);
    await tester.tap(find.byKey(const ValueKey('preview-raw')));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('PAIR.JPG 缩略图'), findsOneWidget);
    expect(find.text('2 / 3'), findsOneWidget);

    await tester.tap(find.byTooltip('下一张'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('LAST.JPG 缩略图'), findsOneWidget);
    expect(find.text('3 / 3'), findsOneWidget);
    await tester.tap(find.byTooltip('上一张'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('PAIR.JPG 缩略图'), findsOneWidget);
    expect(camera.originalRequests, 0);
  });
}
