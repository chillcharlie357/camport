import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:camport/data/dev_log.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/app/app_theme.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/features/gallery/gallery_controller.dart';
import 'package:camport/features/gallery/photo_preview_layout.dart';
import 'package:camport/features/gallery/photo_preview_screen.dart';
import 'package:camport/features/gallery/preview_import_result.dart';
import 'package:camport/features/gallery/preview_service.dart';
import 'package:camport/features/gallery/thumbnail_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

final Uint8List _thumbnail = img.encodeJpg(img.Image(width: 800, height: 1700));
final Uint8List _preview = img.encodeJpg(img.Image(width: 800, height: 1700));

final class _MemoryStore implements GalleryPreferenceStore {
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String next) async {
    value = next;
  }
}

final class _PreviewAdapter implements CameraAdapter {
  _PreviewAdapter(this.files);

  final List<CameraFile> files;

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: files);

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async => _thumbnail;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CameraFile _photo(
  String id,
  DateTime? capturedAt, {
  String? name,
  String? directory,
  int byteLength = 1000,
  String? thumbnailKey,
}) {
  final filename = name ?? '$id.JPG';
  return CameraFile(
    id: id,
    name: filename,
    directory: directory,
    extension: filename.split('.').last,
    format: CameraFileFormat.fromFileName(filename),
    byteLength: byteLength,
    capturedAt: capturedAt,
    thumbnailKey: thumbnailKey ?? '$id-v1',
  );
}

PreviewImage _image(
  CameraFile file, {
  PreviewOrigin source = PreviewOrigin.cameraJpeg,
}) => PreviewImage.fromEncoded(
  bytes: _preview,
  source: source,
  version: previewFileVersion(file),
);

final class _Harness {
  _Harness(this.controller, this.thumbnails);

  final GalleryController controller;
  final ThumbnailRepository thumbnails;
  final changes = <CameraFile>[];
}

Future<_Harness> _createHarness(
  WidgetTester tester,
  List<CameraFile> files,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final preferences = GalleryPreferences(store: _MemoryStore());
  addTearDown(preferences.dispose);
  await preferences.ready;
  preferences.setMergeRawJpeg(true);
  final controller = GalleryController(
    adapter: _PreviewAdapter(files),
    preferences: preferences,
    initialFiles: files,
    autoLoad: false,
  );
  addTearDown(controller.dispose);
  final thumbnails = ThumbnailRepository(
    adapter: _PreviewAdapter(files),
    namespace: 'preview-navigation',
  );
  addTearDown(thumbnails.dispose);
  return _Harness(controller, thumbnails);
}

Future<void> _showPreview(
  WidgetTester tester,
  _Harness harness, {
  Future<PreviewImage?> Function(CameraFile)? loader,
  PreviewService? previews,
  bool settle = true,
  ThemeData? theme,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: PhotoPreviewScreen(
        entry: harness.controller.visibleEntries.first,
        controller: harness.controller,
        thumbnails: harness.thumbnails,
        previews: previews,
        loadCurrentPreview: loader ?? (file) async => _image(file),
        onCurrentChanged: harness.changes.add,
        isDemo: false,
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Future<void> _flingViewer(WidgetTester tester, Offset offset) async {
  await tester.fling(find.byType(PageView), offset, 1000);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'photo viewer keeps a black canvas and adapts its details in dark mode',
    (tester) async {
      final file = _photo('a', DateTime(2026, 11, 10));
      final harness = await _createHarness(tester, [file]);
      await _showPreview(tester, harness, theme: AppTheme.dark);
      final scaffold = tester.widget<Scaffold>(
        find.descendant(
          of: find.byType(PhotoPreviewScreen),
          matching: find.byType(Scaffold),
        ),
      );
      expect(scaffold.backgroundColor, AppTheme.photoCanvas);
      final infoTitle = tester.widget<Text>(find.text('a.JPG').last);
      expect(infoTitle.style?.color?.computeLuminance(), greaterThan(0.6));
    },
  );

  testWidgets('the first visible thumbnail is timed once before the upgrade', (
    tester,
  ) async {
    final file = _photo('a', DateTime(2026, 11, 10));
    final harness = await _createHarness(tester, [file]);
    final pending = Completer<PreviewImage?>();
    final original = debugPrint;
    final events = <Map<String, dynamic>>[];
    debugPrint = (message, {wrapWidth}) {
      if (message?.startsWith(DiagnosticEvent.prefix) == true) {
        events.add(
          jsonDecode(message!.substring(DiagnosticEvent.prefix.length)),
        );
      } else {
        original(message, wrapWidth: wrapWidth);
      }
    };
    try {
      await harness.thumbnails.loadForPreview(file);
      await _showPreview(tester, harness, loader: (_) => pending.future);
      final image = find.byType(Image).first;
      await tester.runAsync(
        () => precacheImage(
          tester.widget<Image>(image).image,
          tester.element(image),
        ),
      );
      await tester.pumpAndSettle();
      final frames = events.where(
        (event) => event['fields']?['stage'] == 'first_frame',
      );
      expect(frames.single['fields']['source'], 'thumbnail');
      expect(frames.single['fields']['elapsed_ms'], greaterThanOrEqualTo(0));
      expect(
        events.any((event) => event['event'] == DiagnosticEvents.previewLoaded),
        isFalse,
      );
      pending.complete(_image(file));
      await tester.pumpAndSettle();
      final loaded = events.singleWhere(
        (event) => event['event'] == DiagnosticEvents.previewLoaded,
      );
      expect(frames.single['op_id'], loaded['op_id']);
    } finally {
      debugPrint = original;
    }
  }, skip: !DiagnosticConfig.verbose);

  testWidgets('a paired RAW changes JPEG quality but never the save target', (
    tester,
  ) async {
    final time = DateTime(2026, 12, 15);
    final jpeg = _photo('jpg', time, name: '5866.JPG', directory: 'card/DCIM');
    final raw = _photo('raw', time, name: '5866.ARW', directory: 'card/DCIM');
    final harness = await _createHarness(tester, [jpeg, raw]);
    final controller = harness.controller..selectFormat(CameraFileFormat.jpeg);
    final previews = PreviewService(
      thumbnails: harness.thumbnails,
      pairedRawFor: controller.pairedRawFor,
    );
    addTearDown(previews.dispose);
    final imports = <CameraFile>[];
    final requested = <CameraFile>[];
    controller.toggleEntrySelection(controller.visibleEntries.single);
    await tester.pumpWidget(
      MaterialApp(
        home: PhotoPreviewScreen(
          entry: controller.visibleEntries.single,
          controller: controller,
          thumbnails: harness.thumbnails,
          previews: previews,
          isDemo: false,
          loadCurrentPreview: (file) async {
            requested.add(file);
            final paired = controller.pairedRawFor(file) != null;
            return PreviewImage.fromEncoded(
              bytes: paired ? _preview : _thumbnail,
              source: paired
                  ? PreviewOrigin.pairedRaw
                  : PreviewOrigin.thumbnail,
              version: previews.versionFor(file),
            );
          },
          onImport: (files) async {
            imports.addAll(files);
            return PreviewImportResult.empty;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('同拍 RAW 内嵌预览'), findsOneWidget);
    expect(imports, isEmpty);
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pumpAndSettle();
    expect(imports, [jpeg]);
    controller.replaceFiles([jpeg]);
    await tester.pumpAndSettle();
    expect(find.text('同拍 RAW 内嵌预览'), findsNothing);
    expect(find.text('缩略图预览'), findsOneWidget);
    controller.mergeFiles([raw]);
    await tester.pumpAndSettle();
    expect(find.text('同拍 RAW 内嵌预览'), findsOneWidget);
    expect(requested, [jpeg, jpeg, jpeg]);
    expect(controller.selectedFiles, [jpeg]);
  });

  testWidgets('horizontal pages and date buttons move between photo dates', (
    tester,
  ) async {
    final harness = await _createHarness(tester, [
      _photo('a', DateTime(2026, 11, 10, 12)),
      _photo('b', DateTime(2026, 11, 10, 11)),
      _photo('c', DateTime(2026, 11, 9, 12)),
      _photo('d', DateTime(2026, 11, 9, 11)),
      _photo('e', DateTime(2026, 11, 8, 12)),
    ]);
    await _showPreview(tester, harness);

    expect(find.text('1 / 5'), findsOneWidget);
    expect(harness.changes.last.id, 'a');

    await _flingViewer(tester, const Offset(-280, 0));
    expect(find.text('2 / 5'), findsOneWidget);
    expect(harness.changes.last.id, 'b');

    await _flingViewer(tester, const Offset(-280, 0));
    expect(find.text('3 / 5'), findsOneWidget);
    expect(harness.changes.last.id, 'c');

    await _flingViewer(tester, const Offset(-280, 0));
    expect(find.text('4 / 5'), findsOneWidget);
    expect(harness.changes.last.id, 'd');

    await _flingViewer(tester, const Offset(-280, 0));
    expect(find.text('5 / 5'), findsOneWidget);
    expect(harness.changes.last.id, 'e');

    expect(find.byTooltip('上一个拍摄日期'), findsOneWidget);
    expect(find.byTooltip('下一个拍摄日期'), findsNothing);
    await tester.tap(find.byTooltip('上一个拍摄日期'));
    await tester.pumpAndSettle();
    expect(find.text('3 / 5'), findsOneWidget);
    expect(harness.changes.last.id, 'c');

    await tester.tap(find.byTooltip('上一个拍摄日期'));
    await tester.pumpAndSettle();
    expect(find.text('1 / 5'), findsOneWidget);
    expect(harness.changes.last.id, 'a');

    expect(find.byTooltip('上一个拍摄日期'), findsNothing);
    expect(find.byTooltip('下一个拍摄日期'), findsOneWidget);
    await tester.tap(find.byTooltip('下一个拍摄日期'));
    await tester.pumpAndSettle();
    expect(find.text('3 / 5'), findsOneWidget);
    expect(harness.changes.last.id, 'c');
  });

  testWidgets('zoomed photo keeps paging and date controls locked', (
    tester,
  ) async {
    final harness = await _createHarness(tester, [
      _photo('a', DateTime(2026, 11, 10, 12)),
      _photo('b', DateTime(2026, 11, 10, 11)),
      _photo('c', DateTime(2026, 11, 9, 12)),
    ]);
    await _showPreview(tester, harness);

    expect(find.byTooltip('下一张'), findsOneWidget);
    expect(find.byTooltip('下一个拍摄日期'), findsOneWidget);
    await tester.tap(find.byTooltip('放大查看'));
    await tester.pumpAndSettle();

    expect(find.byTooltip('缩小查看'), findsOneWidget);
    expect(find.byTooltip('下一张'), findsNothing);
    expect(find.byTooltip('下一个拍摄日期'), findsNothing);
    expect(find.text('1 / 3'), findsOneWidget);

    await _flingViewer(tester, const Offset(-280, 0));
    expect(find.text('1 / 3'), findsOneWidget);
    await _flingViewer(tester, const Offset(0, -280));
    expect(find.text('1 / 3'), findsOneWidget);
    expect(harness.changes.map((file) => file.id), ['a']);

    await tester.tap(find.byTooltip('缩小查看'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('下一张'), findsOneWidget);
    expect(find.byTooltip('下一个拍摄日期'), findsOneWidget);
    await _flingViewer(tester, const Offset(-280, 0));
    expect(find.text('2 / 3'), findsOneWidget);
    expect(harness.changes.last.id, 'b');
  });

  testWidgets(
    'controller deletion falls back and reports the visible replacement',
    (tester) async {
      final first = _photo('a', DateTime(2026, 11, 10, 12));
      final second = _photo('b', DateTime(2026, 11, 10, 11));
      final third = _photo('c', DateTime(2026, 11, 9, 12));
      final harness = await _createHarness(tester, [first, second, third]);
      await _showPreview(tester, harness);
      await _flingViewer(tester, const Offset(-280, 0));
      expect(find.text('2 / 3'), findsOneWidget);
      expect(harness.changes.last.id, 'b');

      expect(harness.controller.replaceFiles([first, third]), {'b'});
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);
      expect(harness.changes.last.id, 'c');
      expect(find.bySemanticsLabel('c.JPG 压缩预览'), findsOneWidget);

      expect(harness.controller.replaceFiles([first]), {'c'});
      await tester.pumpAndSettle();
      expect(find.text('1 / 1'), findsOneWidget);
      expect(harness.changes.last.id, 'a');

      expect(harness.controller.replaceFiles(const []), {'a'});
      await tester.pumpAndSettle();
      expect(find.text('没有符合筛选条件的文件'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'merged RAW/JPEG card preserves membership until the member is deleted',
    (tester) async {
      final raw = _photo('raw', DateTime(2026, 11, 10), name: 'PAIR.ARW');
      final jpeg = _photo('jpeg', DateTime(2026, 11, 10), name: 'PAIR.JPG');
      final harness = await _createHarness(tester, [raw, jpeg]);
      await _showPreview(tester, harness);
      expect(harness.changes.last.id, 'jpeg');

      final rawTab = find.byKey(photoPreviewFormatTabKey('raw'));
      await tester.ensureVisible(rawTab);
      await tester.tap(rawTab);
      await tester.pumpAndSettle();
      expect(harness.changes.last.id, 'raw');
      expect(find.bySemanticsLabel('PAIR.ARW 压缩预览'), findsOneWidget);

      final updatedRaw = _photo(
        'raw',
        DateTime(2026, 11, 10),
        name: 'PAIR.ARW',
        byteLength: 2000,
        thumbnailKey: 'raw-v2',
      );
      final updatedJpeg = _photo(
        'jpeg',
        DateTime(2026, 11, 10),
        name: 'PAIR.JPG',
        byteLength: 2000,
        thumbnailKey: 'jpeg-v2',
      );
      harness.controller.replaceFiles([updatedRaw, updatedJpeg]);
      await tester.pumpAndSettle();
      expect(harness.changes.last.id, 'raw');
      expect(find.bySemanticsLabel('PAIR.ARW 压缩预览'), findsOneWidget);

      harness.controller.replaceFiles([updatedJpeg]);
      await tester.pumpAndSettle();
      expect(harness.changes.last.id, 'jpeg');
      expect(find.bySemanticsLabel('PAIR.JPG 压缩预览'), findsOneWidget);
      expect(harness.changes.map((file) => file.id), [
        'jpeg',
        'raw',
        'raw',
        'jpeg',
      ]);
    },
  );

  testWidgets('late previews cannot replace the current file', (tester) async {
    final first = _photo('a', DateTime(2026, 11, 10, 12));
    final second = _photo('b', DateTime(2026, 11, 10, 11));
    final firstPreview = Completer<PreviewImage?>();
    final harness = await _createHarness(tester, [first, second]);
    await _showPreview(
      tester,
      harness,
      loader: (file) => file.id == first.id
          ? firstPreview.future
          : Future.value(_image(file)),
      settle: false,
    );
    expect(find.text('正在获取相机预览'), findsOneWidget);

    await _flingViewer(tester, const Offset(-280, 0));
    expect(find.bySemanticsLabel('b.JPG 压缩预览'), findsOneWidget);
    expect(harness.changes.last.id, 'b');

    firstPreview.complete(_image(first, source: PreviewOrigin.embedded));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('b.JPG 压缩预览'), findsOneWidget);
    expect(find.bySemanticsLabel('a.JPG 内嵌预览'), findsNothing);
    expect(find.text('内嵌预览'), findsNothing);
    expect(harness.changes.last.id, 'b');
  });

  testWidgets('three nearby compressed previews are prefetched and reused', (
    tester,
  ) async {
    final files = [
      for (var index = 0; index < 7; index++)
        _photo(
          String.fromCharCode(97 + index),
          DateTime(2026, 11, 10, 23 - index),
        ),
    ];
    final harness = await _createHarness(tester, files);
    final requests = <String>[];

    await tester.pumpWidget(
      MaterialApp(
        home: PhotoPreviewScreen(
          entry: harness.controller.visibleEntries.first,
          controller: harness.controller,
          thumbnails: harness.thumbnails,
          loadCurrentPreview: (file) async {
            requests.add(file.id);
            return _image(file);
          },
          onCurrentChanged: harness.changes.add,
          isDemo: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(requests, ['a', 'b', 'c', 'd']);
    expect(requests, isNot(contains('e')));
    final before = requests.where((id) => id == 'b').length;
    expect(before, 1);

    await _flingViewer(tester, const Offset(-280, 0));
    expect(find.bySemanticsLabel('b.JPG 压缩预览'), findsOneWidget);
    expect(requests.where((id) => id == 'b'), hasLength(before));
  });

  testWidgets('a replaced file rejects its previous in-flight preview', (
    tester,
  ) async {
    final first = _photo('a', DateTime(2026, 11, 10, 12));
    final stalePreview = Completer<PreviewImage?>();
    var requests = 0;
    final harness = await _createHarness(tester, [first]);
    await _showPreview(
      tester,
      harness,
      loader: (file) {
        requests++;
        if (requests == 1) return stalePreview.future;
        return Future.value(_image(file, source: PreviewOrigin.thumbnail));
      },
      settle: false,
    );
    final replacement = _photo(
      'a',
      DateTime(2026, 11, 10, 12),
      byteLength: 2000,
      thumbnailKey: 'a-v2',
    );

    harness.controller.replaceFiles([replacement]);
    await tester.pumpAndSettle();
    expect(find.text('缩略图预览'), findsOneWidget);
    expect(harness.changes.map((file) => file.id), ['a', 'a']);

    stalePreview.complete(_image(first, source: PreviewOrigin.cameraJpeg));
    await tester.pumpAndSettle();
    expect(find.text('缩略图预览'), findsOneWidget);
    expect(find.text('压缩预览'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
