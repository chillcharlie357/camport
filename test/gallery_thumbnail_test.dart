import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:camport/data/dev_log.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/raw_preview_source.dart';
import 'package:camport/features/gallery/photo_preview_layout.dart';
import 'package:camport/features/gallery/preview_import_result.dart';
import 'package:image/image.dart' as img;

import 'gallery_screen_test.dart' show openFilters, openGallery;
import 'gallery_paging_test.dart' show dated;
import 'gallery_test.dart' show ListingAdapter, file;
import 'orientation_fixtures.dart';

class RawPreviewAdapter extends ListingAdapter implements RawPreviewSource {
  RawPreviewAdapter({bool paired = false})
    : super([file('raw', 'DSC_1.ARW'), if (paired) file('jpeg', 'DSC_1.JPG')]);
  Completer<RawPreview?>? delayed;
  Uint8List? previewBytes;
  RawPreviewQuality quality = RawPreviewQuality.embeddedPreview;
  bool hasThumbnail = true;
  int originalRequests = 0;

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async =>
      hasThumbnail ? img.encodeJpg(img.Image(width: 320, height: 240)) : null;

  @override
  Future<RawPreview?> loadRawPreview(CameraFile file) async {
    if (delayed != null) return delayed!.future;
    return previewBytes == null
        ? null
        : RawPreview(bytes: previewBytes!, quality: quality);
  }

  @override
  Stream<TransferProgress> downloadOriginal(String id, String destination) {
    originalRequests++;
    throw StateError('Preview must not download originals');
  }
}

class ThumbnailListingAdapter extends ListingAdapter {
  ThumbnailListingAdapter({this.thumbnailBytes})
    : super(
        List.generate(
          100,
          (i) => file('$i', i.isEven ? 'DSC_$i.JPG' : 'DSC_$i.ARW'),
        ),
      );

  final Uint8List? thumbnailBytes;
  final requests = <String>[];
  var originalRequests = 0;

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async {
    requests.add(fileId);
    if (thumbnailBytes != null) return thumbnailBytes;
    // Flutter's transparent 1 px PNG fixture; no network or original media.
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAABmJLR0QA/wD/AP+gvaeTAAAACXBIWXMAAAsTAAALEwEAmpwYAAAAB3RJTUUH5gMQFwcdLl4wmwAAAAtJREFUCNdjYAACAAAFAAHiJgWbAAAAAElFTkSuQmCC',
    );
  }

  @override
  Stream<TransferProgress> downloadOriginal(String id, String destination) {
    originalRequests++;
    throw StateError('Browsing must not download originals');
  }
}

class ScanningAdapter extends ThumbnailListingAdapter {
  final second = Completer<CameraPage<CameraFile>>();
  final third = Completer<CameraPage<CameraFile>>();
  final cursors = <String?>[];

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async {
    cursors.add(cursor);
    if (cursor == 'second') return second.future;
    if (cursor == 'third') return third.future;
    return CameraPage(items: files.take(8).toList(), nextCursor: 'second');
  }
}

void main() {
  testWidgets('scan timing separates first image, usable date and completion', (
    tester,
  ) async {
    final output = <Map<String, Object?>>[];
    final previous = debugPrint;
    debugPrint = (message, {wrapWidth}) {
      final start = message?.indexOf(DiagnosticEvent.prefix) ?? -1;
      if (start >= 0) {
        output.add(
          jsonDecode(message!.substring(start + DiagnosticEvent.prefix.length))
              as Map<String, Object?>,
        );
        return;
      }
      previous(message, wrapWidth: wrapWidth);
    };
    try {
      final adapter = ScanningAdapter();
      await openGallery(tester, adapter: adapter);
      final first = find.byType(Image).first;
      await tester.runAsync(
        () => precacheImage(
          tester.widget<Image>(first).image,
          tester.element(first),
        ),
      );
      await tester.pumpAndSettle();
      List<Map<String, Object?>> timings() => output
          .where(
            (event) => const {
              'gallery.scan.first_image',
              'gallery.scan.first_date',
              'gallery.scan.completed',
            }.contains(event['event']),
          )
          .toList();
      expect(timings(), [containsPair('event', 'gallery.scan.first_image')]);
      adapter.second.complete(
        CameraPage(items: [dated('known', 9)], nextCursor: 'third'),
      );
      await tester.pumpAndSettle();
      expect(timings().last, containsPair('event', 'gallery.scan.first_date'));
      adapter.third.complete(CameraPage(items: [dated('last', 8)]));
      await tester.pumpAndSettle();
      expect(timings().map((event) => event['event']), [
        'gallery.scan.first_image',
        'gallery.scan.first_date',
        'gallery.scan.completed',
      ]);
      expect(timings().last['fields'], containsPair('items', 10));
      expect(timings().last['fields'], containsPair('has_more', false));
      expect(timings(), everyElement(contains('duration_ms')));
      expect(timings(), everyElement(containsPair('status', 'ok')));
    } finally {
      debugPrint = previous;
    }
  });

  testWidgets('metadata advances past a page while preview stays open', (
    tester,
  ) async {
    final adapter = ScanningAdapter();
    await openGallery(tester, adapter: adapter);
    await tester.tap(find.byKey(const ValueKey('preview-0')));
    await tester.pumpAndSettle();
    adapter.second.complete(
      CameraPage(items: adapter.files.sublist(8, 12), nextCursor: 'third'),
    );
    await tester.pumpAndSettle();
    expect(adapter.cursors, [null, 'second', 'third']);
    adapter.third.complete(CameraPage(items: adapter.files.skip(12).toList()));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('DSC_0.JPG 缩略图'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('全库结果 · 共 100 个文件'), findsOneWidget);
    expect(adapter.originalRequests, 0);
  });

  testWidgets('visible thumbnails load during scanning, prefetch waits', (
    tester,
  ) async {
    final adapter = ScanningAdapter();
    await openGallery(tester, adapter: adapter);
    expect(adapter.requests, containsAll(['0', '1']));
    expect(adapter.requests, isNot(contains('4')));
    adapter.second.complete(CameraPage(items: adapter.files.skip(8).toList()));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(adapter.requests, contains('4'));
    expect(adapter.originalRequests, 0);
  });

  testWidgets('viewport requests only visible thumbnails plus one row', (
    tester,
  ) async {
    final adapter = ThumbnailListingAdapter();
    await openGallery(tester, adapter: adapter);
    expect(adapter.requests, isNotEmpty);
    expect(adapter.requests.length, lessThanOrEqualTo(8));
    expect(adapter.requests.toSet().length, adapter.requests.length);
    expect(adapter.originalRequests, 0);
    expect(find.byType(Image), findsWidgets);

    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    final initial = List<String>.of(adapter.requests);
    position.jumpTo(6000);
    await tester.pumpAndSettle();
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final beforeBottom = adapter.requests.length;
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    final later = adapter.requests.skip(beforeBottom);
    expect(later, isNotEmpty);
    expect(later.every((id) => int.parse(id) > 20), isTrue);
    expect(later.length, lessThanOrEqualTo(8));

    position.jumpTo(0);
    await tester.pumpAndSettle();
    for (final id in initial) {
      expect(adapter.requests.where((r) => r == id), hasLength(1));
    }
    await openFilters(tester);
    await tester.tap(find.widgetWithText(ListTile, 'RAW'));
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    expect(find.text('50 项 · 50 个文件'), findsOneWidget);
    final before = adapter.requests.length;
    await tester.tap(find.byKey(const ValueKey('preview-1')));
    await tester.pumpAndSettle();
    expect(find.text('缩略图预览 · 画质有限'), findsOneWidget);
    expect(adapter.requests.where((id) => id == '1'), hasLength(1));
    expect(
      adapter.requests.skip(before).every((id) => int.parse(id).isOdd),
      isTrue,
    );
    expect(adapter.originalRequests, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('single-photo preview reuses the gallery thumbnail', (
    tester,
  ) async {
    final adapter = ThumbnailListingAdapter();
    await openGallery(tester, adapter: adapter);
    final before = adapter.requests.length;
    await tester.tap(find.byKey(const ValueKey('preview-0')));
    await tester.pumpAndSettle();
    expect(adapter.requests.where((id) => id == '0'), hasLength(1));
    expect(adapter.requests.skip(before).any((id) => id == '0'), isFalse);
    expect(find.text('缩略图预览'), findsOneWidget);
    expect(adapter.originalRequests, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('late RAW response cannot replace a paired JPEG', (tester) async {
    final response = Completer<RawPreview?>();
    final adapter = RawPreviewAdapter(paired: true)..delayed = response;
    await openGallery(tester, adapter: adapter);
    await tester.tap(find.byKey(const ValueKey('preview-raw')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
    await tester.pumpAndSettle();
    expect(find.text('正在获取相机预览'), findsOneWidget);
    await tester.tap(find.byKey(photoPreviewFormatTabKey('jpeg')));
    response.complete(
      RawPreview(
        bytes: img.encodeJpg(img.Image(width: 64, height: 48)),
        quality: RawPreviewQuality.embeddedPreview,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('DSC_1.JPG 缩略图'), findsOneWidget);
    expect(find.byKey(const ValueKey('raw-preview-image')), findsNothing);
    expect(adapter.originalRequests, 0);
  });

  testWidgets('RAW detail shows a camera preview with its quality', (
    tester,
  ) async {
    final adapter = RawPreviewAdapter()
      ..previewBytes = img.encodeJpg(img.Image(width: 1200, height: 800));
    await openGallery(tester, adapter: adapter);
    await tester.tap(find.byKey(const ValueKey('preview-raw')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('raw-preview-image')), findsOneWidget);
    expect(find.text('内嵌预览 · 非原片'), findsOneWidget);
    expect(adapter.originalRequests, 0);
  });

  testWidgets('unusable embedded preview falls back with the thumbnail label', (
    tester,
  ) async {
    final adapter = RawPreviewAdapter()..previewBytes = Uint8List(0);
    await openGallery(tester, adapter: adapter);
    await tester.tap(find.byKey(const ValueKey('preview-raw')));
    await tester.pumpAndSettle();

    expect(find.text('缩略图预览 · 画质有限'), findsOneWidget);
    expect(find.bySemanticsLabel('DSC_1.ARW 缩略图'), findsOneWidget);
    expect(adapter.originalRequests, 0);
  });

  testWidgets(
    'large RAW thumbnail retains its quality limit and manual import',
    (tester) async {
      final adapter = RawPreviewAdapter()
        ..quality = RawPreviewQuality.thumbnail
        ..previewBytes = img.encodeJpg(img.Image(width: 1200, height: 800));
      await openGallery(
        tester,
        adapter: adapter,
        cameraName: '相机',
        onImportForView: (_) async => PreviewImportResult.empty,
      );
      await tester.tap(find.byKey(const ValueKey('preview-raw')));
      await tester.pumpAndSettle();

      expect(find.text('缩略图预览 · 画质有限'), findsOneWidget);
      expect(find.bySemanticsLabel('DSC_1.ARW 缩略图'), findsOneWidget);
      expect(find.byKey(photoPreviewDownloadKey), findsOneWidget);
      expect(find.byTooltip('下载当前格式'), findsOneWidget);
      expect(adapter.originalRequests, 0);
    },
  );

  testWidgets(
    'RAW detail falls back to thumbnail quality when no preview exists',
    (tester) async {
      final adapter = RawPreviewAdapter();
      await openGallery(tester, adapter: adapter);
      await tester.tap(find.byKey(const ValueKey('preview-raw')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('raw-preview-image')), findsNothing);
      expect(find.text('缩略图预览 · 画质有限'), findsOneWidget);
      expect(adapter.originalRequests, 0);
    },
  );

  testWidgets(
    'RAW without any camera image explains the placeholder and can be imported manually',
    (tester) async {
      final adapter = RawPreviewAdapter()..hasThumbnail = false;
      final imports = <String>[];
      await openGallery(
        tester,
        adapter: adapter,
        cameraName: '相机',
        onImportForView: (files) async {
          imports.addAll(files.map((file) => file.id));
          return PreviewImportResult.empty;
        },
      );
      await tester.tap(find.byKey(const ValueKey('preview-raw')));
      await tester.pumpAndSettle();

      expect(find.text('暂无缩略图'), findsOneWidget);
      expect(find.text('相机未提供可用预览 · 可手动导入 RAW 原片'), findsOneWidget);
      expect(adapter.originalRequests, 0);

      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pumpAndSettle();
      expect(imports, ['raw']);
    },
  );

  testWidgets(
    'merged card download imports only the shown JPEG and opens it locally',
    (tester) async {
      final adapter = RawPreviewAdapter(paired: true);
      final imported = <String>[];
      final saved = File(
        '${Directory.systemTemp.path}/camport-view-${DateTime.now().microsecondsSinceEpoch}.jpg',
      )..writeAsBytesSync(portraitJpeg());
      addTearDown(() => saved.deleteSync());
      await openGallery(
        tester,
        adapter: adapter,
        cameraName: '相机',
        onImportForView: (files) async {
          imported.addAll(files.map((file) => file.id));
          return PreviewImportResult(
            completed: {'jpeg': saved.path},
            queued: ['raw'],
            failed: const {},
          );
        },
      );
      await tester.tap(find.byKey(const ValueKey('preview-raw')));
      await tester.pumpAndSettle();
      expect(find.byTooltip('下载当前格式'), findsOneWidget);
      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pumpAndSettle();
      expect(imported, ['jpeg']);
      expect(
        find.byKey(const ValueKey('saved-original-image')),
        findsOneWidget,
      );
      await expectPortrait(
        tester,
        within: find.byKey(const ValueKey('saved-original-image')),
      );
    },
  );
}
