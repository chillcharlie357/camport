import 'dart:async';
import 'dart:typed_data';

import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/ports/preview_range_source.dart';
import 'package:camport/features/gallery/gallery_controller.dart';
import 'package:camport/features/gallery/photo_preview_layout.dart';
import 'package:camport/features/gallery/photo_preview_screen.dart';
import 'package:camport/features/gallery/preview_import_result.dart';
import 'package:camport/features/gallery/preview_service.dart';
import 'package:camport/features/gallery/thumbnail_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'gallery_test.dart' show MemoryStore;

final Uint8List _previewBytes = img.encodeJpg(
  img.Image(width: 120, height: 80),
);
final Uint8List _thumbnailBytes = img.encodeJpg(
  img.Image(width: 32, height: 24),
);
final Uint8List _embeddedBytes = img.encodeJpg(
  img.Image(width: 320, height: 200),
);

Uint8List _rawHead(int length, {int offset = 65536, int orientation = 1}) {
  final head = ByteData(8192)
    ..setUint16(0, 0x4949)
    ..setUint16(2, 42, Endian.little)
    ..setUint32(4, 8, Endian.little)
    ..setUint16(8, 3, Endian.little);
  void tag(int pos, int id, int type, int value) {
    head
      ..setUint16(pos, id, Endian.little)
      ..setUint16(pos + 2, type, Endian.little)
      ..setUint32(pos + 4, 1, Endian.little)
      ..setUint32(pos + 8, value, Endian.little);
  }

  tag(10, 0x0112, 3, orientation);
  tag(22, 0x0201, 4, offset);
  tag(34, 0x0202, 4, length);
  return head.buffer.asUint8List();
}

final class _V4Camera implements CameraAdapter, PreviewRangeSource {
  _V4Camera(this.files);

  final List<CameraFile> files;
  int originalRequests = 0;
  final requests = <String>[];
  final rangeRequests = <String>[];
  bool thumbnailAvailable = true;
  Uint8List? rawHead;
  Uint8List? embedded;
  static const int embeddedOffset = 65536;

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: files);

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async {
    requests.add(fileId);
    return thumbnailAvailable ? _thumbnailBytes : null;
  }

  @override
  Stream<TransferProgress> downloadOriginal(String id, String destination) {
    originalRequests++;
    throw StateError('Browsing must never request originals');
  }

  @override
  PreviewRangeReader openPreviewRanges(
    CameraFile file, {
    bool Function()? isNeeded,
  }) => (offset, length) async {
    rangeRequests.add('${file.id}@$offset+$length');
    if (offset == 0) return rawHead;
    final start = offset - embeddedOffset;
    final image = embedded;
    if (image == null || start < 0 || start + length > image.length) {
      return null;
    }
    return Uint8List.sublistView(image, start, start + length);
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CameraFile _file(
  String id,
  String name, {
  DateTime? capturedAt,
  int megabytes = 1,
  String? directory,
  String? thumbnailKey,
  bool hasThumbnailKey = true,
}) => CameraFile(
  id: id,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: megabytes * 1024 * 1024,
  capturedAt: capturedAt,
  directory: directory,
  thumbnailKey: hasThumbnailKey ? (thumbnailKey ?? '$id-v1') : null,
);

final class _Harness {
  _Harness(this.controller, this.thumbnails, this.adapter);

  final GalleryController controller;
  final ThumbnailRepository thumbnails;
  final _V4Camera adapter;
}

Future<_Harness> _createHarness(
  WidgetTester tester,
  List<CameraFile> files,
) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final preferences = GalleryPreferences(store: MemoryStore());
  addTearDown(preferences.dispose);
  await preferences.ready;
  preferences.setMergeRawJpeg(true);
  final adapter = _V4Camera(files);
  final controller = GalleryController(
    adapter: adapter,
    preferences: preferences,
    initialFiles: files,
    autoLoad: false,
  );
  addTearDown(controller.dispose);
  final thumbnails = ThumbnailRepository(
    adapter: adapter,
    namespace: 'photo-preview-v4',
  );
  addTearDown(thumbnails.dispose);
  return _Harness(controller, thumbnails, adapter);
}

Future<void> _showPreview(
  WidgetTester tester,
  _Harness harness, {
  Brightness brightness = Brightness.light,
  Size size = const Size(390, 844),
  Future<PreviewImage?> Function(CameraFile)? loader,
  PreviewService? previews,
  Future<PreviewImportResult> Function(List<CameraFile>)? onImport,
  Future<Uint8List> Function(String path)? readSavedPhoto,
}) async {
  tester.view.physicalSize = size;
  final theme = brightness == Brightness.dark
      ? ThemeData.dark()
      : ThemeData.light();
  final service =
      previews ??
      PreviewService(
        thumbnails: harness.thumbnails,
        pairedRawFor: harness.controller.pairedRawFor,
      );
  if (previews == null) addTearDown(service.dispose);
  final defaultLoader = previews == null
      ? (CameraFile file) async => PreviewImage.fromEncoded(
          bytes: _previewBytes,
          source: PreviewOrigin.cameraJpeg,
          version: service.versionFor(file),
        )
      : null;
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: PhotoPreviewScreen(
        entry: harness.controller.visibleEntries.first,
        controller: harness.controller,
        thumbnails: harness.thumbnails,
        previews: service,
        loadCurrentPreview: loader ?? defaultLoader,
        isDemo: false,
        onImport: onImport,
        readSavedPhoto: readSavedPhoto,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

String _sourceLabel(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(photoPreviewSourceKey)).data!;

Rect _rectOf(WidgetTester tester, Key key) => tester.getRect(find.byKey(key));

Future<void> _rotate(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await tester.pumpAndSettle();
}

Future<void> _swipeNext(WidgetTester tester) async {
  await tester.fling(find.byType(PageView), const Offset(-280, 0), 1000);
  await tester.pumpAndSettle();
}

Future<void> _warm(
  WidgetTester tester,
  PreviewService previews,
  CameraFile file,
) async {
  await tester.runAsync(() => previews.loadPreview(file));
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets(
      'shows a complete image on a fixed black canvas in ${brightness.name} theme',
      (tester) async {
        final file = _file(
          'a',
          'DSC_0001.JPG',
          capturedAt: DateTime(2026, 11, 12, 16, 32),
        );
        final harness = await _createHarness(tester, [file]);
        await _showPreview(tester, harness, brightness: brightness);

        final surface = tester.widget<ColoredBox>(
          find.byKey(photoPreviewCanvasSurfaceKey),
        );
        expect(surface.color, const Color(0xFF08090A));
        final image = tester.widget<Image>(
          find.byKey(const ValueKey('compressed-preview-image')),
        );
        expect(image.fit, BoxFit.contain);
        final expected = ThemeData(brightness: brightness).colorScheme.surface;
        final panel = tester.widget<Material>(
          find
              .descendant(
                of: find.byKey(photoPreviewInfoPanelKey),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(panel.color, expected);
        expect(harness.adapter.originalRequests, 0);
      },
    );

    testWidgets(
      'portrait places the info panel below the canvas in ${brightness.name} theme',
      (tester) async {
        final file = _file(
          'a',
          'DSC_0001.JPG',
          capturedAt: DateTime(2026, 11, 12, 16, 32),
        );
        final harness = await _createHarness(tester, [file]);
        await _showPreview(tester, harness, brightness: brightness);

        final canvas = _rectOf(tester, photoPreviewCanvasSurfaceKey);
        final panel = _rectOf(tester, photoPreviewInfoPanelKey);
        expect(panel.top, greaterThanOrEqualTo(canvas.bottom - 0.01));
        expect(panel.width, closeTo(390, 0.5));
        expect(canvas.width, closeTo(390, 0.5));
        expect(panel.height, lessThanOrEqualTo(380));
        expect(tester.takeException(), isNull);
        expect(harness.adapter.originalRequests, 0);
      },
    );

    testWidgets(
      'landscape places the info panel to the right of the canvas in ${brightness.name} theme',
      (tester) async {
        final file = _file(
          'a',
          'DSC_0001.JPG',
          capturedAt: DateTime(2026, 11, 12, 16, 32),
        );
        final harness = await _createHarness(tester, [file]);
        await _showPreview(
          tester,
          harness,
          brightness: brightness,
          size: const Size(844, 390),
        );

        final canvas = _rectOf(tester, photoPreviewCanvasSurfaceKey);
        final panel = _rectOf(tester, photoPreviewInfoPanelKey);
        expect(panel.left, greaterThanOrEqualTo(canvas.right - 0.01));
        expect(panel.right, closeTo(844, 0.5));
        expect(panel.width, 252);
        expect(canvas.width, 592);
        expect(panel.top, closeTo(canvas.top, 0.5));
        tester.view.physicalSize = const Size(1069, 668);
        await tester.pumpAndSettle();
        expect(_rectOf(tester, photoPreviewInfoPanelKey).width, 330);
        expect(_rectOf(tester, photoPreviewCanvasSurfaceKey).width, 739);
        final image = tester.widget<Image>(
          find.byKey(const ValueKey('compressed-preview-image')),
        );
        expect(image.fit, BoxFit.contain);
        expect(tester.takeException(), isNull);
        expect(harness.adapter.originalRequests, 0);
      },
    );
  }

  testWidgets('rotation keeps the current member and selection state', (
    tester,
  ) async {
    final time = DateTime(2026, 11, 12, 16, 32);
    final jpeg = _file(
      'jpeg',
      'PAIR.JPG',
      capturedAt: time,
      directory: 'card/DCIM',
      megabytes: 5,
    );
    final raw = _file(
      'raw',
      'PAIR.ARW',
      capturedAt: time,
      directory: 'card/DCIM',
      megabytes: 24,
    );
    final other = _file(
      'other',
      'OTHER.JPG',
      capturedAt: DateTime(2026, 11, 11, 9, 5),
    );
    final harness = await _createHarness(tester, [jpeg, raw, other]);
    await _showPreview(tester, harness);
    expect(find.text('PAIR.JPG'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);

    await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('preview-selection')));
    await tester.pump();
    expect(find.text('PAIR.ARW'), findsOneWidget);
    expect(
      tester
          .widget<Checkbox>(find.byKey(const ValueKey('preview-selection')))
          .value,
      isTrue,
    );
    expect(find.text('已选 2 个文件'), findsOneWidget);

    await _rotate(tester, const Size(844, 390));
    expect(find.text('PAIR.ARW'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(
      tester
          .widget<PhotoPreviewFormatTab>(
            find.byKey(photoPreviewFormatTabKey('raw')),
          )
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<Checkbox>(find.byKey(const ValueKey('preview-selection')))
          .value,
      isTrue,
    );
    expect(find.text('已选 2 个文件'), findsOneWidget);
    var canvas = _rectOf(tester, photoPreviewCanvasSurfaceKey);
    var panel = _rectOf(tester, photoPreviewInfoPanelKey);
    expect(panel.left, greaterThanOrEqualTo(canvas.right - 0.01));

    await _rotate(tester, const Size(390, 844));
    expect(find.text('PAIR.ARW'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.text('已选 2 个文件'), findsOneWidget);
    canvas = _rectOf(tester, photoPreviewCanvasSurfaceKey);
    panel = _rectOf(tester, photoPreviewInfoPanelKey);
    expect(panel.top, greaterThanOrEqualTo(canvas.bottom - 0.01));

    await _swipeNext(tester);
    expect(find.text('OTHER.JPG'), findsOneWidget);
    expect(find.text('2 / 2'), findsOneWidget);
    await _rotate(tester, const Size(844, 390));
    expect(find.text('OTHER.JPG'), findsOneWidget);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets('metadata row follows the current entry and member', (
    tester,
  ) async {
    final time = DateTime(2026, 11, 12, 16, 32);
    final jpeg = _file(
      'jpeg',
      'PAIR.JPG',
      capturedAt: time,
      directory: 'card/DCIM',
      megabytes: 5,
    );
    final raw = _file(
      'raw',
      'PAIR.ARW',
      capturedAt: time,
      directory: 'card/DCIM',
      megabytes: 24,
    );
    final undated = _file('other', 'OTHER.JPG', megabytes: 8);
    final harness = await _createHarness(tester, [jpeg, raw, undated]);
    final previews = PreviewService(
      thumbnails: harness.thumbnails,
      pairedRawFor: harness.controller.pairedRawFor,
    );
    addTearDown(previews.dispose);
    await _showPreview(
      tester,
      harness,
      previews: previews,
      loader: (file) async => PreviewImage.fromEncoded(
        bytes: _previewBytes,
        source: file.format == CameraFileFormat.raw
            ? PreviewOrigin.embedded
            : PreviewOrigin.cameraJpeg,
        version: previews.versionFor(file),
      ),
    );

    expect(
      find.descendant(
        of: find.byKey(photoPreviewInfoPanelKey),
        matching: find.byKey(photoPreviewMetadataKey),
      ),
      findsOneWidget,
    );
    expect(find.text('PAIR.JPG'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.text('2026.11.12  16:32'), findsOneWidget);
    expect(find.text('· 5.0 MB'), findsOneWidget);
    expect(_sourceLabel(tester), '压缩预览');

    await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
    await tester.pumpAndSettle();
    expect(find.text('PAIR.ARW'), findsOneWidget);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(find.text('2026.11.12  16:32'), findsOneWidget);
    expect(find.text('· 24.0 MB'), findsOneWidget);
    expect(_sourceLabel(tester), '内嵌预览 · 非原片');

    await _swipeNext(tester);
    expect(find.text('OTHER.JPG'), findsOneWidget);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(find.text('未知拍摄时间'), findsOneWidget);
    expect(find.text('· 8.0 MB'), findsOneWidget);
    expect(_sourceLabel(tester), '压缩预览');
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets('single-format entries have no format tabs', (tester) async {
    final harness = await _createHarness(tester, [
      _file('solo', 'SOLO.JPG', capturedAt: DateTime(2026, 11, 12, 16, 32)),
    ]);
    await _showPreview(tester, harness);

    expect(find.byType(PhotoPreviewFormatTab), findsNothing);
    expect(find.byKey(photoPreviewFormatTabKey('solo')), findsNothing);
    expect(find.text('SOLO.JPG'), findsOneWidget);
    expect(find.text('压缩预览'), findsOneWidget);
  });

  testWidgets(
    'merged entries expose lightweight format tabs and honor filters',
    (tester) async {
      final time = DateTime(2026, 11, 12, 16, 32);
      final jpeg = _file(
        'jpeg',
        'PAIR.JPG',
        capturedAt: time,
        directory: 'card/DCIM',
        megabytes: 5,
      );
      final raw = _file(
        'raw',
        'PAIR.ARW',
        capturedAt: time,
        directory: 'card/DCIM',
        megabytes: 24,
      );
      final harness = await _createHarness(tester, [jpeg, raw]);
      await _showPreview(tester, harness);

      expect(find.byType(PhotoPreviewFormatTab), findsNWidgets(2));
      final jpegTab = find.byKey(photoPreviewFormatTabKey('jpeg'));
      final rawTab = find.byKey(photoPreviewFormatTabKey('raw'));
      expect(tester.widget<PhotoPreviewFormatTab>(jpegTab).selected, isTrue);
      expect(
        tester
            .widget<TextButton>(
              find.descendant(of: jpegTab, matching: find.byType(TextButton)),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(
              find.descendant(of: rawTab, matching: find.byType(TextButton)),
            )
            .onPressed,
        isNotNull,
      );

      await tester.tap(rawTab);
      await tester.pumpAndSettle();
      expect(find.text('PAIR.ARW'), findsOneWidget);
      expect(tester.widget<PhotoPreviewFormatTab>(rawTab).selected, isTrue);
      expect(tester.widget<PhotoPreviewFormatTab>(jpegTab).selected, isFalse);

      harness.controller.selectFormat(CameraFileFormat.jpeg);
      await tester.pumpAndSettle();
      expect(find.byType(PhotoPreviewFormatTab), findsNothing);
      expect(find.text('PAIR.JPG'), findsOneWidget);
      expect(find.text('1 / 1'), findsOneWidget);

      harness.controller.selectFormat(null);
      await tester.pumpAndSettle();
      expect(find.byType(PhotoPreviewFormatTab), findsNWidgets(2));
      expect(find.text('PAIR.JPG'), findsOneWidget);
      expect(harness.adapter.originalRequests, 0);
    },
  );

  testWidgets('semantic tap switches merged format tabs', (tester) async {
    final semantics = tester.ensureSemantics();
    final time = DateTime(2026, 11, 12, 16, 32);
    final jpeg = _file(
      'jpeg',
      'PAIR.JPG',
      capturedAt: time,
      directory: 'card/DCIM',
      megabytes: 5,
    );
    final raw = _file(
      'raw',
      'PAIR.ARW',
      capturedAt: time,
      directory: 'card/DCIM',
      megabytes: 24,
    );
    final harness = await _createHarness(tester, [jpeg, raw]);
    await _showPreview(tester, harness);

    final rawTab = find.semantics.byLabel('RAW PAIR.ARW');
    expect(rawTab, findsOne);
    tester.semantics.tap(rawTab);
    await tester.pumpAndSettle();

    expect(find.text('PAIR.ARW'), findsOneWidget);
    expect(
      tester
          .widget<PhotoPreviewFormatTab>(
            find.byKey(photoPreviewFormatTabKey('raw')),
          )
          .selected,
      isTrue,
    );
    semantics.dispose();
  });

  testWidgets(
    'same-shot RAW preview is borrowed without changing the JPEG import target',
    (tester) async {
      final time = DateTime(2026, 11, 12, 16, 32);
      final jpeg = _file(
        'jpeg',
        'PAIR.JPG',
        capturedAt: time,
        directory: 'card/DCIM',
        megabytes: 5,
      );
      final raw = _file(
        'raw',
        'PAIR.ARW',
        capturedAt: time,
        directory: 'card/DCIM',
        megabytes: 24,
      );
      final harness = await _createHarness(tester, [jpeg, raw]);
      harness.adapter
        ..rawHead = _rawHead(_embeddedBytes.length)
        ..embedded = _embeddedBytes;
      final previews = PreviewService(
        thumbnails: harness.thumbnails,
        pairedRawFor: harness.controller.pairedRawFor,
      );
      addTearDown(previews.dispose);
      await _warm(tester, previews, jpeg);
      await _warm(tester, previews, raw);
      final imports = <String>[];
      await _showPreview(
        tester,
        harness,
        previews: previews,
        onImport: (files) async {
          imports.addAll(files.map((file) => file.id));
          return PreviewImportResult.empty;
        },
      );

      expect(_sourceLabel(tester), '同拍 RAW 内嵌预览');
      expect(
        find.byKey(const ValueKey('compressed-preview-image')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
      await tester.pumpAndSettle();
      expect(_sourceLabel(tester), '内嵌预览 · 非原片');
      expect(find.byKey(const ValueKey('raw-preview-image')), findsOneWidget);

      harness.controller.selectFormat(CameraFileFormat.jpeg);
      await tester.pumpAndSettle();
      expect(find.byType(PhotoPreviewFormatTab), findsNothing);
      expect(_sourceLabel(tester), '同拍 RAW 内嵌预览');
      expect(find.byTooltip('下载当前格式'), findsOneWidget);
      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pumpAndSettle();
      expect(imports, ['jpeg']);
      expect(harness.adapter.originalRequests, 0);
    },
  );

  final strictBorrowingCases = <String, List<CameraFile>>{
    'different capture times': [
      _file(
        'jpeg',
        'PAIR.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/DCIM',
        megabytes: 5,
      ),
      _file(
        'raw',
        'PAIR.ARW',
        capturedAt: DateTime(2026, 11, 12, 16, 31),
        directory: 'card/DCIM',
        megabytes: 24,
      ),
    ],
    'RAW missing thumbnail revision': [
      _file(
        'jpeg',
        'PAIR.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/DCIM',
        megabytes: 5,
      ),
      _file(
        'raw',
        'PAIR.ARW',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/DCIM',
        megabytes: 24,
        hasThumbnailKey: false,
      ),
    ],
    'JPEG missing thumbnail revision': [
      _file(
        'jpeg',
        'PAIR.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/DCIM',
        megabytes: 5,
        hasThumbnailKey: false,
      ),
      _file(
        'raw',
        'PAIR.ARW',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/DCIM',
        megabytes: 24,
      ),
    ],
    'different directories': [
      _file(
        'jpeg',
        'PAIR.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/DCIM',
        megabytes: 5,
      ),
      _file(
        'raw',
        'PAIR.ARW',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/OTHER',
        megabytes: 24,
      ),
    ],
    'ambiguous RAW candidates': [
      _file(
        'jpeg',
        'PAIR.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/DCIM',
        megabytes: 5,
      ),
      _file(
        'raw-a',
        'PAIR.ARW',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/DCIM',
        megabytes: 24,
      ),
      _file(
        'raw-b',
        'PAIR.ARW',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/DCIM',
        megabytes: 24,
      ),
    ],
  };
  for (final scenario in strictBorrowingCases.entries) {
    testWidgets(
      'merging keeps same-shot RAW borrowing strict: ${scenario.key}',
      (tester) async {
        final harness = await _createHarness(tester, scenario.value);
        harness.adapter
          ..rawHead = _rawHead(_embeddedBytes.length)
          ..embedded = _embeddedBytes;
        final previews = PreviewService(
          thumbnails: harness.thumbnails,
          pairedRawFor: harness.controller.pairedRawFor,
        );
        addTearDown(previews.dispose);
        await _showPreview(tester, harness, previews: previews);

        expect(find.text('同拍 RAW 内嵌预览'), findsNothing);
        expect(_sourceLabel(tester), '缩略图预览');
        expect(harness.adapter.originalRequests, 0);
      },
    );
  }

  testWidgets('RAW embedded preview is never labeled as an original', (
    tester,
  ) async {
    final raw = _file(
      'raw',
      'DSC_0001.ARW',
      capturedAt: DateTime(2026, 11, 12, 16, 32),
      directory: 'card/DCIM',
      megabytes: 24,
    );
    final harness = await _createHarness(tester, [raw]);
    harness.adapter
      ..rawHead = _rawHead(_embeddedBytes.length)
      ..embedded = _embeddedBytes;
    final previews = PreviewService(
      thumbnails: harness.thumbnails,
      pairedRawFor: harness.controller.pairedRawFor,
    );
    addTearDown(previews.dispose);
    await _warm(tester, previews, raw);
    await _showPreview(tester, harness, previews: previews);

    expect(_sourceLabel(tester), '内嵌预览 · 非原片');
    expect(_sourceLabel(tester), isNot('原片'));
    expect(find.text('RAW 原图'), findsNothing);
    final image = tester.widget<Image>(
      find.byKey(const ValueKey('raw-preview-image')),
    );
    expect(image.fit, BoxFit.contain);
    expect(find.bySemanticsLabel('DSC_0001.ARW 内嵌预览'), findsOneWidget);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets('RAW without any camera image explains the missing preview', (
    tester,
  ) async {
    final raw = _file(
      'raw',
      'DSC_0001.ARW',
      capturedAt: DateTime(2026, 11, 12, 16, 32),
      directory: 'card/DCIM',
      megabytes: 24,
    );
    final harness = await _createHarness(tester, [raw]);
    harness.adapter.thumbnailAvailable = false;
    final previews = PreviewService(
      thumbnails: harness.thumbnails,
      pairedRawFor: harness.controller.pairedRawFor,
    );
    addTearDown(previews.dispose);
    await _showPreview(tester, harness, previews: previews);

    expect(_sourceLabel(tester), '相机未提供可用预览 · 可手动导入 RAW 原片');
    expect(find.text('暂无缩略图'), findsOneWidget);
    expect(harness.adapter.originalRequests, 0);
  });

  final thumbnailFallbacks = <String, ({CameraFile file, String label})>{
    'RAW': (
      file: _file(
        'raw',
        'DSC_0001.ARW',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/DCIM',
        megabytes: 24,
      ),
      label: '缩略图预览 · 画质有限',
    ),
    'JPEG': (
      file: _file(
        'jpeg',
        'DSC_0002.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
        directory: 'card/DCIM',
        megabytes: 5,
      ),
      label: '缩略图预览',
    ),
  };
  for (final fallback in thumbnailFallbacks.entries) {
    testWidgets(
      '${fallback.key} falls back to its thumbnail with a quality label',
      (tester) async {
        final harness = await _createHarness(tester, [fallback.value.file]);
        final previews = PreviewService(
          thumbnails: harness.thumbnails,
          pairedRawFor: harness.controller.pairedRawFor,
        );
        addTearDown(previews.dispose);
        await _showPreview(tester, harness, previews: previews);

        expect(_sourceLabel(tester), fallback.value.label);
        expect(
          find.bySemanticsLabel('${fallback.value.file.name} 缩略图'),
          findsOneWidget,
        );
        expect(harness.adapter.originalRequests, 0);
      },
    );
  }

  testWidgets('pending preview reports loading without requesting originals', (
    tester,
  ) async {
    final raw = _file(
      'raw',
      'PENDING.ARW',
      capturedAt: DateTime(2026, 11, 12, 16, 32),
    );
    final harness = await _createHarness(tester, [raw]);
    final pending = Completer<PreviewImage?>();
    await _showPreview(tester, harness, loader: (_) => pending.future);

    expect(_sourceLabel(tester), '正在获取相机预览');
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets('rapid format switching ignores stale preview responses', (
    tester,
  ) async {
    final time = DateTime(2026, 11, 12, 16, 32);
    final jpeg = _file(
      'jpeg',
      'PAIR.JPG',
      capturedAt: time,
      directory: 'card/DCIM',
      megabytes: 5,
    );
    final raw = _file(
      'raw',
      'PAIR.ARW',
      capturedAt: time,
      directory: 'card/DCIM',
      megabytes: 24,
    );
    final harness = await _createHarness(tester, [jpeg, raw]);
    final previews = PreviewService(
      thumbnails: harness.thumbnails,
      pairedRawFor: harness.controller.pairedRawFor,
    );
    addTearDown(previews.dispose);
    final requests =
        <({CameraFile file, Completer<PreviewImage?> completer})>[];
    final imports = <CameraFile>[];
    await _showPreview(
      tester,
      harness,
      previews: previews,
      loader: (file) {
        final completer = Completer<PreviewImage?>();
        requests.add((file: file, completer: completer));
        return completer.future;
      },
      onImport: (files) async {
        imports.addAll(files);
        return PreviewImportResult.empty;
      },
    );
    expect(requests.map((request) => request.file.id), ['jpeg']);
    expect(find.text('PAIR.JPG'), findsOneWidget);
    expect(_sourceLabel(tester), '正在获取相机预览');

    await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
    await tester.pump();
    await tester.tap(find.byKey(photoPreviewFormatTabKey('jpeg')));
    await tester.pump();
    expect(requests.map((request) => request.file.id), ['jpeg', 'raw', 'jpeg']);
    expect(find.text('PAIR.JPG'), findsOneWidget);
    expect(_sourceLabel(tester), '正在获取相机预览');

    requests[1].completer.complete(
      PreviewImage.fromEncoded(
        bytes: _embeddedBytes,
        source: PreviewOrigin.embedded,
        version: previews.versionFor(raw),
      ),
    );
    await tester.pump();
    expect(find.text('PAIR.JPG'), findsOneWidget);
    expect(find.text('PAIR.ARW'), findsNothing);
    expect(_sourceLabel(tester), '正在获取相机预览');
    expect(find.byKey(const ValueKey('raw-preview-image')), findsNothing);

    requests[0].completer.complete(
      PreviewImage.fromEncoded(
        bytes: _previewBytes,
        source: PreviewOrigin.embedded,
        version: previews.versionFor(jpeg),
      ),
    );
    await tester.pump();
    expect(_sourceLabel(tester), '正在获取相机预览');
    expect(find.text('内嵌预览'), findsNothing);

    requests[2].completer.complete(
      PreviewImage.fromEncoded(
        bytes: _previewBytes,
        source: PreviewOrigin.cameraJpeg,
        version: previews.versionFor(jpeg),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('PAIR.JPG'), findsOneWidget);
    expect(find.text('PAIR.ARW'), findsNothing);
    expect(_sourceLabel(tester), '压缩预览');
    expect(
      find.byKey(const ValueKey('compressed-preview-image')),
      findsOneWidget,
    );
    expect(imports, isEmpty);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets('selection survives format switches and a single-file download', (
    tester,
  ) async {
    final time = DateTime(2026, 11, 12, 16, 32);
    final jpeg = _file(
      'jpeg',
      'PAIR.JPG',
      capturedAt: time,
      directory: 'card/DCIM',
      megabytes: 5,
    );
    final raw = _file(
      'raw',
      'PAIR.ARW',
      capturedAt: time,
      directory: 'card/DCIM',
      megabytes: 24,
    );
    final harness = await _createHarness(tester, [jpeg, raw]);
    final imports = <String>[];
    final gate = Completer<PreviewImportResult>();
    await _showPreview(
      tester,
      harness,
      onImport: (files) {
        imports.addAll(files.map((file) => file.id));
        return gate.future;
      },
    );
    final checkbox = find.byKey(const ValueKey('preview-selection'));
    expect(tester.widget<Checkbox>(checkbox).value, isFalse);

    await tester.tap(checkbox);
    await tester.pump();
    expect(tester.widget<Checkbox>(checkbox).value, isTrue);
    expect(find.text('已选 2 个文件'), findsOneWidget);

    await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
    await tester.pumpAndSettle();
    expect(find.text('PAIR.ARW'), findsOneWidget);
    expect(tester.widget<Checkbox>(checkbox).value, isTrue);
    expect(find.text('已选 2 个文件'), findsOneWidget);
    expect(find.byTooltip('下载当前格式'), findsOneWidget);

    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pump();
    expect(imports, ['raw']);
    expect(find.text('正在传输当前原片…'), findsOneWidget);

    gate.complete(
      const PreviewImportResult(completed: {}, queued: ['raw'], failed: {}),
    );
    await tester.pumpAndSettle();
    expect(find.text('排队中'), findsOneWidget);
    expect(find.text('已选 2 个文件'), findsOneWidget);
    expect(tester.widget<Checkbox>(checkbox).value, isTrue);
    expect(harness.adapter.originalRequests, 0);
  });
}
