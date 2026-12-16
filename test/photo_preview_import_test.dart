import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/features/gallery/photo_preview_layout.dart';
import 'package:camport/features/gallery/format_filter_row.dart';
import 'package:camport/features/gallery/preview_import_result.dart';

import 'gallery_screen_test.dart' show openFilters, openGallery;
import 'photo_preview_screen_test.dart' show openPreviewFilters;
import 'gallery_thumbnail_test.dart' show ThumbnailListingAdapter;
import 'orientation_fixtures.dart' show portraitJpeg;

CameraFile photo(String id, String name, {int megabytes = 1}) => CameraFile(
  id: id,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: megabytes * 1024 * 1024,
  thumbnailKey: '$id-v1',
);

Future<void> swipe(WidgetTester tester, double distance) async {
  await tester.dragFrom(const Offset(195, 300), Offset(distance, 0));
  await tester.pumpAndSettle();
}

void main() {
  const selection = ValueKey('preview-selection');
  testWidgets('preview shares merged, partial and hidden selections', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    camera.files
      ..clear()
      ..addAll([
        photo('raw', 'PAIR.ARW'),
        photo('jpeg', 'PAIR.JPG'),
        photo('next', 'NEXT.JPG'),
      ]);
    await openGallery(tester, adapter: camera);
    await tester.tap(find.byKey(const ValueKey('select-raw')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('preview-raw')));
    await tester.pumpAndSettle();
    final toggle = find.byKey(selection);
    expect(tester.widget<Checkbox>(toggle).value, isTrue);
    expect(find.text('已选 2 个文件'), findsOneWidget);
    await swipe(tester, -280);
    expect(tester.widget<Checkbox>(toggle).value, isFalse);
    await tester.tap(toggle);
    await tester.pump();
    expect(find.text('已选 3 个文件'), findsOneWidget);
    await swipe(tester, 280);
    await openPreviewFilters(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(GalleryDisplaySheet),
        matching: find.text('JPEG'),
      ),
    );
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 3 个文件'), findsOneWidget);
    await tester.tap(toggle);
    await tester.pump();
    expect(find.text('已选 2 个文件'), findsOneWidget);
    await openPreviewFilters(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(GalleryDisplaySheet),
        matching: find.text('全部'),
      ),
    );
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(toggle).value, isNull);
    await tester.tap(toggle);
    await tester.pump();
    expect(find.text('已选 3 个文件'), findsOneWidget);
    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();
    expect(find.text('已选 0 个文件'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('已选 0 个文件'), findsOneWidget);
    expect(camera.originalRequests, 0);
  });

  testWidgets('late queued result removes only its original selection', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    camera.files
      ..clear()
      ..addAll([photo('a', 'A.JPG'), photo('b', 'B.JPG')]);
    final gate = Completer<PreviewImportResult>();
    await openGallery(
      tester,
      adapter: camera,
      cameraName: '相机',
      onImportForView: (_) => gate.future,
    );
    await tester.tap(find.byKey(const ValueKey('select-b')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('preview-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(selection));
    await tester.pump();
    expect(find.text('已选 2 个文件'), findsOneWidget);
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个文件'), findsOneWidget);
    gate.complete(
      const PreviewImportResult(completed: {}, queued: ['a'], failed: {}),
    );
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个文件'), findsOneWidget);
    final selected = find.byKey(const ValueKey('select-b'));
    expect(tester.widget<IconButton>(selected).tooltip, '取消选择');
  });

  testWidgets('merged card shows current member metadata and format tabs', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    camera.files
      ..clear()
      ..addAll([
        photo('raw', 'PAIR.ARW', megabytes: 24),
        photo('jpeg', 'PAIR.JPG', megabytes: 5),
      ]);
    await openGallery(
      tester,
      adapter: camera,
      cameraName: '相机',
      onImportForView: (_) async => PreviewImportResult.empty,
    );
    await tester.tap(find.byKey(const ValueKey('preview-raw')));
    await tester.pumpAndSettle();
    expect(find.textContaining('将保存'), findsNothing);
    expect(find.byTooltip('下载当前格式'), findsOneWidget);
    expect(find.text('PAIR.JPG'), findsOneWidget);
    expect(find.text('未知拍摄时间'), findsOneWidget);
    expect(find.text('· 5.0 MB'), findsOneWidget);
    expect(find.byKey(photoPreviewFormatTabKey('raw')), findsOneWidget);
    expect(find.byKey(photoPreviewFormatTabKey('jpeg')), findsOneWidget);
    await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
    await tester.pumpAndSettle();
    expect(find.text('PAIR.ARW'), findsOneWidget);
    expect(find.text('未知拍摄时间'), findsOneWidget);
    expect(find.text('· 24.0 MB'), findsOneWidget);
    expect(camera.originalRequests, 0);
  });

  testWidgets('single-format filter downloads only the visible member', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    camera.files
      ..clear()
      ..addAll([
        photo('raw', 'PAIR.ARW', megabytes: 24),
        photo('jpeg', 'PAIR.JPG', megabytes: 5),
      ]);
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
    await openFilters(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(GalleryDisplaySheet),
        matching: find.text('JPEG'),
      ),
    );
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('preview-jpeg')));
    await tester.pumpAndSettle();
    expect(find.byTooltip('下载当前格式'), findsOneWidget);
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pumpAndSettle();
    expect(imported, ['jpeg']);
  });

  testWidgets('merged card tracks each member its own download result', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    camera.files
      ..clear()
      ..addAll([
        photo('raw', 'PAIR.ARW', megabytes: 24),
        photo('jpeg', 'PAIR.JPG', megabytes: 5),
      ]);
    final saved = File(
      '${Directory.systemTemp.path}/camport-pair-${DateTime.now().microsecondsSinceEpoch}.jpg',
    )..writeAsBytesSync(portraitJpeg());
    addTearDown(() => saved.deleteSync());
    await openGallery(
      tester,
      adapter: camera,
      cameraName: '相机',
      onImportForView: (files) async {
        final file = files.single;
        if (file.id == 'jpeg') {
          return PreviewImportResult(
            completed: {'jpeg': saved.path},
            queued: const [],
            failed: const {},
          );
        }
        return const PreviewImportResult(
          completed: {},
          queued: ['raw'],
          failed: {},
        );
      },
    );
    await tester.tap(find.byKey(const ValueKey('preview-raw')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(selection));
    await tester.pump();
    expect(find.text('已选 2 个文件'), findsOneWidget);
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saved-original-image')), findsOneWidget);
    expect(find.text('已保存原片'), findsOneWidget);
    expect(find.text('已选 2 个文件'), findsOneWidget);
    expect(find.text('保存位置：${saved.path}'), findsOneWidget);

    await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saved-original-image')), findsNothing);
    expect(find.byTooltip('下载当前格式'), findsOneWidget);
    expect(find.text('未知拍摄时间'), findsOneWidget);
    expect(find.text('· 24.0 MB'), findsOneWidget);
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pumpAndSettle();
    expect(find.text('排队中'), findsOneWidget);

    await tester.tap(find.byKey(photoPreviewFormatTabKey('jpeg')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saved-original-image')), findsOneWidget);
  });

  testWidgets(
    'saved shared-storage preview reads through the runtime callback',
    (tester) async {
      final camera = ThumbnailListingAdapter();
      camera.files
        ..clear()
        ..addAll([
          photo('raw', 'PAIR.ARW', megabytes: 24),
          photo('jpeg', 'PAIR.JPG', megabytes: 5),
        ]);
      final reads = <String>[];
      await openGallery(
        tester,
        adapter: camera,
        cameraName: '相机',
        onImportForView: (files) async {
          expect(files.single.id, 'jpeg');
          return const PreviewImportResult(
            completed: {
              'jpeg': '/storage/emulated/0/Pictures/CamPort/PAIR.JPG',
            },
            queued: [],
            failed: {},
          );
        },
        onReadSavedPhoto: (path) async {
          reads.add(path);
          return portraitJpeg();
        },
      );
      await tester.tap(find.byKey(const ValueKey('preview-raw')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('saved-original-image')),
        findsOneWidget,
      );
      expect(reads, ['/storage/emulated/0/Pictures/CamPort/PAIR.JPG']);
    },
  );

  testWidgets('a RAW failure never marks the paired JPEG or RAW as saved', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    camera.files
      ..clear()
      ..addAll([
        photo('raw', 'PAIR.ARW', megabytes: 24),
        photo('jpeg', 'PAIR.JPG', megabytes: 5),
      ]);
    final saved = File(
      '${Directory.systemTemp.path}/camport-fail-${DateTime.now().microsecondsSinceEpoch}.jpg',
    )..writeAsBytesSync(portraitJpeg());
    addTearDown(() => saved.deleteSync());
    await openGallery(
      tester,
      adapter: camera,
      cameraName: '相机',
      onImportForView: (files) async {
        final file = files.single;
        if (file.id == 'jpeg') {
          return PreviewImportResult(
            completed: {'jpeg': saved.path},
            queued: const [],
            failed: const {},
          );
        }
        return const PreviewImportResult(
          completed: {},
          queued: [],
          failed: {'raw': 'RAW 来源不可用'},
        );
      },
    );
    await tester.tap(find.byKey(const ValueKey('preview-raw')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saved-original-image')), findsOneWidget);
    expect(find.text('已保存原片'), findsOneWidget);

    await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saved-original-image')), findsNothing);
    expect(find.byTooltip('下载当前格式'), findsOneWidget);
    expect(find.text('未知拍摄时间'), findsOneWidget);
    expect(find.text('· 24.0 MB'), findsOneWidget);
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saved-original-image')), findsNothing);
    expect(find.text('下载失败：RAW 来源不可用'), findsOneWidget);
    expect(find.text('重试下载'), findsOneWidget);

    await tester.tap(find.byKey(photoPreviewFormatTabKey('jpeg')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saved-original-image')), findsOneWidget);
    expect(find.text('已保存原片'), findsOneWidget);
    expect(find.text('保存位置：${saved.path}'), findsOneWidget);
  });

  testWidgets('late download result never overwrites the current card', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    camera.files
      ..clear()
      ..addAll([
        photo('a', 'A.JPG', megabytes: 2),
        photo('b', 'B.JPG', megabytes: 3),
      ]);
    final gate = Completer<PreviewImportResult>();
    final savedA = File(
      '${Directory.systemTemp.path}/camport-a-${DateTime.now().microsecondsSinceEpoch}.jpg',
    )..writeAsBytesSync(portraitJpeg());
    addTearDown(() => savedA.deleteSync());
    await openGallery(
      tester,
      adapter: camera,
      cameraName: '相机',
      onImportForView: (files) {
        if (files.any((file) => file.id == 'a')) return gate.future;
        return Future.value(PreviewImportResult.empty);
      },
    );
    await tester.tap(find.byKey(const ValueKey('preview-a')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pump();
    expect(find.byIcon(Icons.sync), findsOneWidget);

    await swipe(tester, -280);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.byTooltip('下载当前格式'), findsOneWidget);
    gate.complete(
      PreviewImportResult(
        completed: {'a': savedA.path},
        queued: const [],
        failed: const {},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('saved-original-image')), findsNothing);
    expect(find.bySemanticsLabel('B.JPG 缩略图'), findsOneWidget);
    expect(find.byTooltip('下载当前格式'), findsOneWidget);

    await swipe(tester, 280);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.byKey(const ValueKey('saved-original-image')), findsOneWidget);
    expect(find.text('已保存原片'), findsOneWidget);
  });
}
