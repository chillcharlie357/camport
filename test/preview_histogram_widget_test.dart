import 'dart:async';
import 'dart:typed_data';

import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/features/gallery/gallery_controller.dart';
import 'package:camport/features/gallery/photo_preview_filmstrip.dart';
import 'package:camport/features/gallery/photo_preview_layout.dart';
import 'package:camport/features/gallery/photo_preview_screen.dart';
import 'package:camport/features/gallery/preview_histogram.dart';
import 'package:camport/features/gallery/preview_histogram_widget.dart';
import 'package:camport/features/gallery/preview_import_result.dart';
import 'package:camport/features/gallery/preview_service.dart';
import 'package:camport/features/gallery/thumbnail_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'gallery_test.dart' show MemoryStore;

Uint8List _solidPng(
  int red,
  int green,
  int blue, {
  int width = 16,
  int height = 8,
}) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(red, green, blue));
  return img.encodePng(image);
}

final Uint8List _redPreview = _solidPng(255, 0, 0);
final Uint8List _bluePreview = _solidPng(0, 0, 255);
final Uint8List _greenPreview = _solidPng(0, 255, 0);
final Uint8List _thumbnailPreview = _solidPng(10, 20, 30, width: 8, height: 6);
final Uint8List _corruptThumbnail = Uint8List.fromList(
  List<int>.generate(64, (index) => index),
);

PreviewHistogram _histogram(int marker) => PreviewHistogram.fromChannels(
  red: List<int>.filled(256, 0)..[marker] = 10,
  green: List<int>.filled(256, 0)..[marker] = 10,
  blue: List<int>.filled(256, 0)..[marker] = 10,
);

final class _HistogramCamera implements CameraAdapter {
  _HistogramCamera(this.files, {this.thumbnailBytes});

  final List<CameraFile> files;
  Uint8List? thumbnailBytes;
  int originalRequests = 0;
  final thumbnailRequests = <String>[];

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: files);

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async {
    thumbnailRequests.add(fileId);
    return thumbnailBytes;
  }

  @override
  Stream<TransferProgress> downloadOriginal(String id, String destination) {
    originalRequests++;
    throw StateError('Histogram must never request originals');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CameraFile _file(
  String id,
  String name, {
  DateTime? capturedAt,
  String? directory,
  int megabytes = 1,
}) => CameraFile(
  id: id,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: megabytes * 1024 * 1024,
  capturedAt: capturedAt,
  directory: directory,
  thumbnailKey: '$id-v1',
);

final class _Harness {
  _Harness(
    this.preferences,
    this.controller,
    this.thumbnails,
    this.adapter,
    this.previews,
  );

  final GalleryPreferences preferences;
  final GalleryController controller;
  final ThumbnailRepository thumbnails;
  final _HistogramCamera adapter;
  final PreviewService previews;
}

Future<_Harness> _createHarness(
  WidgetTester tester,
  List<CameraFile> files, {
  MemoryStore? store,
  GalleryPreferences? preferences,
  Uint8List? thumbnailBytes,
  bool merge = true,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final prefs =
      preferences ?? GalleryPreferences(store: store ?? MemoryStore());
  if (preferences == null) addTearDown(prefs.dispose);
  await prefs.ready;
  if (preferences == null && merge) prefs.setMergeRawJpeg(true);
  final adapter = _HistogramCamera(files, thumbnailBytes: thumbnailBytes);
  final controller = GalleryController(
    adapter: adapter,
    cameraId: 'cam',
    preferences: prefs,
    initialFiles: files,
    autoLoad: false,
  );
  addTearDown(controller.dispose);
  final thumbnails = ThumbnailRepository(
    adapter: adapter,
    namespace: 'histogram-test',
  );
  addTearDown(thumbnails.dispose);
  final previews = PreviewService(
    thumbnails: thumbnails,
    pairedRawFor: controller.pairedRawFor,
    cameraId: controller.cameraId,
  );
  addTearDown(previews.dispose);
  return _Harness(prefs, controller, thumbnails, adapter, previews);
}

Future<void> _showPreview(
  WidgetTester tester,
  _Harness harness, {
  Brightness brightness = Brightness.light,
  Size size = const Size(390, 844),
  Future<PreviewImage?> Function(CameraFile)? loader,
  Future<PreviewHistogram?> Function(Uint8List)? computeHistogram,
  Future<PreviewImportResult> Function(List<CameraFile>)? onImport,
  Future<Uint8List> Function(String path)? readSavedPhoto,
  Iterable<TransferJob> Function()? importedJobs,
  Listenable? activity,
  bool Function()? isConnected,
}) async {
  tester.view.physicalSize = size;
  final theme = brightness == Brightness.dark
      ? ThemeData.dark()
      : ThemeData.light();
  Future<PreviewImage?> defaultLoader(CameraFile file) async =>
      PreviewImage.fromEncoded(
        bytes: _redPreview,
        source: PreviewOrigin.cameraJpeg,
        version: harness.previews.versionFor(file),
      );
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: PhotoPreviewScreen(
        entry: harness.controller.visibleEntries.first,
        controller: harness.controller,
        thumbnails: harness.thumbnails,
        previews: harness.previews,
        loadCurrentPreview: loader ?? defaultLoader,
        computeHistogram:
            computeHistogram ?? (bytes) async => computePreviewHistogram(bytes),
        isDemo: false,
        onImport: onImport,
        readSavedPhoto: readSavedPhoto,
        importedJobs: importedJobs,
        activity: activity,
        isConnected: isConnected,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openDisplaySheet(WidgetTester tester) async {
  await tester.tap(find.byTooltip('更多'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('筛选与显示'));
  await tester.pumpAndSettle();
}

Future<void> _closeDisplaySheet(WidgetTester tester) async {
  await tester.tap(find.byTooltip('关闭筛选'));
  await tester.pumpAndSettle();
}

PreviewHistogramSection _section(WidgetTester tester) => tester
    .widget<PreviewHistogramSection>(find.byKey(previewHistogramSectionKey));

String _histogramLabel(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(previewHistogramSourceKey)).data!;

Future<void> _swipeNext(WidgetTester tester) async {
  await tester.fling(find.byType(PageView), const Offset(-280, 0), 1000);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows compact RGB histogram by default with source label', (
    tester,
  ) async {
    final file = _file('a', 'A.JPG', capturedAt: DateTime(2026, 12, 16, 10));
    final harness = await _createHarness(tester, [file], thumbnailBytes: null);
    await _showPreview(tester, harness);

    expect(find.byKey(previewHistogramSectionKey), findsOneWidget);
    expect(find.byKey(previewHistogramChartKey), findsOneWidget);
    expect(find.text('RGB · 预览直方图'), findsOneWidget);
    expect(_histogramLabel(tester), '基于压缩预览');
    final histogram = _section(tester).histogram;
    expect(histogram.sampleCount, 16 * 8);
    expect(histogram.red[255], 16 * 8);
    expect(histogram.green[0], 16 * 8);
    expect(histogram.blue[0], 16 * 8);
    expect(
      tester.getSize(find.byKey(previewHistogramChartKey)).height,
      lessThanOrEqualTo(72),
    );
    expect(
      find.descendant(
        of: find.byKey(photoPreviewInfoPanelKey),
        matching: find.byKey(previewHistogramSectionKey),
      ),
      findsOneWidget,
    );
    expect(find.byKey(photoPreviewFilmstripKey), findsOneWidget);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets(
    'saving current original updates source label and clears histogram',
    (tester) async {
      final jpeg = _file(
        'jpeg',
        'PAIR.JPG',
        capturedAt: DateTime(2026, 12, 16, 10),
      );
      final harness = await _createHarness(tester, [
        jpeg,
      ], thumbnailBytes: null);
      await _showPreview(
        tester,
        harness,
        onImport: (files) async => PreviewImportResult(
          completed: {files.single.id: '/tmp/PAIR.JPG'},
          queued: const [],
          failed: const {},
        ),
        readSavedPhoto: (_) async => _redPreview,
      );

      expect(find.byKey(previewHistogramSectionKey), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(photoPreviewSourceKey)).data,
        '压缩预览',
      );
      expect(find.text('待下载'), findsOneWidget);

      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pumpAndSettle();

      expect(find.text('已保存原片'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(photoPreviewSourceKey)).data,
        '本机原片',
      );
      expect(find.byKey(previewHistogramSectionKey), findsNothing);
      expect(find.byKey(previewHistogramSourceKey), findsNothing);
      expect(
        find.byKey(const ValueKey('saved-original-image')),
        findsOneWidget,
      );
      expect(harness.adapter.originalRequests, 0);
    },
  );

  testWidgets(
    'embedded and paired RAW previews label histogram source without sensor claims',
    (tester) async {
      final raw = _file(
        'raw',
        'DSC_0001.ARW',
        capturedAt: DateTime(2026, 12, 16, 10),
        directory: 'card/DCIM',
        megabytes: 24,
      );
      final rawHarness = await _createHarness(
        tester,
        [raw],
        merge: false,
        thumbnailBytes: null,
      );
      await _showPreview(
        tester,
        rawHarness,
        loader: (file) async => PreviewImage.fromEncoded(
          bytes: _bluePreview,
          source: PreviewOrigin.embedded,
          version: rawHarness.previews.versionFor(file),
        ),
      );

      expect(_histogramLabel(tester), '基于内嵌预览 · 非原片');
      expect(_histogramLabel(tester), isNot(contains('传感器')));
      expect(find.textContaining('传感器直方图'), findsNothing);
      expect(_section(tester).histogram.sampleCount, 128);
      expect(rawHarness.adapter.originalRequests, 0);

      await tester.pumpWidget(const SizedBox());
      final time = DateTime(2026, 12, 16, 11);
      final jpeg = _file(
        'jpeg',
        'PAIR.JPG',
        capturedAt: time,
        directory: 'card/DCIM',
        megabytes: 5,
      );
      final pairedRaw = _file(
        'raw2',
        'PAIR.ARW',
        capturedAt: time,
        directory: 'card/DCIM',
        megabytes: 24,
      );
      final pairedHarness = await _createHarness(tester, [
        jpeg,
        pairedRaw,
      ], thumbnailBytes: null);
      await _showPreview(
        tester,
        pairedHarness,
        loader: (file) async => PreviewImage.fromEncoded(
          bytes: _bluePreview,
          source: PreviewOrigin.pairedRaw,
          version: pairedHarness.previews.versionFor(file),
        ),
      );
      expect(_histogramLabel(tester), '基于同拍 RAW 内嵌预览');
      expect(_histogramLabel(tester), isNot(contains('传感器')));
      expect(pairedHarness.adapter.originalRequests, 0);
    },
  );

  testWidgets(
    'thumbnail fallback sources its histogram label from the thumbnail',
    (tester) async {
      final file = _file('a', 'A.JPG', capturedAt: DateTime(2026, 12, 16, 10));
      final harness = await _createHarness(tester, [
        file,
      ], thumbnailBytes: _thumbnailPreview);
      await _showPreview(tester, harness, loader: (_) async => null);

      expect(find.byKey(previewHistogramSectionKey), findsOneWidget);
      expect(_histogramLabel(tester), '基于相机缩略图');
      expect(_section(tester).histogram.sampleCount, 8 * 6);
      expect(harness.adapter.originalRequests, 0);
    },
  );

  testWidgets(
    'histogram toggle hides the chart, persists across restart, and keeps filmstrip settings',
    (tester) async {
      final store = MemoryStore();
      final files = [
        _file('a', 'A.JPG', capturedAt: DateTime(2026, 12, 16, 10)),
        _file('b', 'B.JPG', capturedAt: DateTime(2026, 12, 16, 9)),
      ];
      final harness = await _createHarness(
        tester,
        files,
        store: store,
        thumbnailBytes: null,
      );
      await _showPreview(tester, harness);
      expect(find.byKey(previewHistogramSectionKey), findsOneWidget);
      expect(find.byKey(photoPreviewFilmstripKey), findsOneWidget);

      await _openDisplaySheet(tester);
      expect(
        find.byKey(const ValueKey('filmstrip-visible-switch')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('histogram-visible-switch')),
            )
            .value,
        isTrue,
      );
      await tester.tap(find.byKey(const ValueKey('histogram-visible-switch')));
      await tester.pumpAndSettle();
      expect(harness.controller.histogramVisible, isFalse);
      await _closeDisplaySheet(tester);
      expect(find.byKey(previewHistogramSectionKey), findsNothing);
      expect(find.byKey(photoPreviewFilmstripKey), findsOneWidget);

      await harness.preferences.flush();
      await tester.pumpWidget(const SizedBox());
      final restored = GalleryPreferences(store: store);
      addTearDown(restored.dispose);
      await restored.ready;
      expect(restored.histogramVisible, isFalse);

      var restoredComputes = 0;
      final reopened = await _createHarness(
        tester,
        files,
        preferences: restored,
        thumbnailBytes: null,
      );
      await _showPreview(
        tester,
        reopened,
        computeHistogram: (bytes) async {
          restoredComputes++;
          return computePreviewHistogram(bytes);
        },
      );
      expect(find.byKey(previewHistogramSectionKey), findsNothing);
      expect(restoredComputes, 0);
      expect(find.byKey(photoPreviewFilmstripKey), findsOneWidget);

      await _openDisplaySheet(tester);
      await tester.tap(find.byKey(const ValueKey('histogram-visible-switch')));
      await tester.pumpAndSettle();
      await _closeDisplaySheet(tester);
      expect(find.byKey(previewHistogramSectionKey), findsOneWidget);
      expect(restoredComputes, 1);
      expect(reopened.adapter.originalRequests, 0);
    },
  );

  testWidgets(
    'disabling stops extra computation and re-enabling computes current image',
    (tester) async {
      final files = [
        _file('a', 'A.JPG', capturedAt: DateTime(2026, 12, 16, 10)),
        _file('b', 'B.JPG', capturedAt: DateTime(2026, 12, 16, 9)),
      ];
      final harness = await _createHarness(tester, files, thumbnailBytes: null);
      var computes = 0;
      await _showPreview(
        tester,
        harness,
        computeHistogram: (bytes) async {
          computes++;
          return _histogram(100 + computes);
        },
      );
      expect(computes, 1);
      expect(find.byKey(previewHistogramSectionKey), findsOneWidget);

      harness.controller.setHistogramVisible(false);
      await tester.pumpAndSettle();
      expect(find.byKey(previewHistogramSectionKey), findsNothing);
      expect(computes, 1);

      await _swipeNext(tester);
      expect(find.text('B.JPG'), findsOneWidget);
      expect(computes, 1);
      expect(find.byKey(previewHistogramSectionKey), findsNothing);

      harness.controller.setHistogramVisible(true);
      await tester.pumpAndSettle();
      expect(computes, 2);
      expect(find.byKey(previewHistogramSectionKey), findsOneWidget);
      expect(harness.adapter.originalRequests, 0);
    },
  );

  testWidgets(
    'slow histogram result arriving late never replaces the current image',
    (tester) async {
      final files = [
        _file('a', 'A.JPG', capturedAt: DateTime(2026, 12, 16, 10)),
        _file('b', 'B.JPG', capturedAt: DateTime(2026, 12, 16, 9)),
      ];
      final harness = await _createHarness(tester, files, thumbnailBytes: null);
      final queued = <Completer<PreviewHistogram?>>[];
      final seenBytes = <Uint8List>[];
      await _showPreview(
        tester,
        harness,
        loader: (file) async => PreviewImage.fromEncoded(
          bytes: file.id == 'a' ? _redPreview : _bluePreview,
          source: PreviewOrigin.cameraJpeg,
          version: harness.previews.versionFor(file),
        ),
        computeHistogram: (bytes) {
          seenBytes.add(bytes);
          final completer = Completer<PreviewHistogram?>();
          queued.add(completer);
          return completer.future;
        },
      );
      expect(queued, hasLength(1));
      expect(find.byKey(previewHistogramSectionKey), findsNothing);

      await _swipeNext(tester);
      expect(find.text('B.JPG'), findsOneWidget);
      expect(queued, hasLength(2));
      expect(identical(seenBytes[0], seenBytes[1]), isFalse);

      final stale = _histogram(10);
      queued[0].complete(stale);
      await tester.pump();
      expect(find.byKey(previewHistogramSectionKey), findsNothing);

      final current = _histogram(200);
      queued[1].complete(current);
      await tester.pumpAndSettle();
      expect(find.byKey(previewHistogramSectionKey), findsOneWidget);
      expect(identical(_section(tester).histogram, current), isTrue);
      expect(_histogramLabel(tester), '基于压缩预览');
      expect(harness.adapter.originalRequests, 0);
    },
  );

  testWidgets('rapid format switching keeps only the current version result', (
    tester,
  ) async {
    final time = DateTime(2026, 12, 16, 10);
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
    final harness = await _createHarness(tester, [
      jpeg,
      raw,
    ], thumbnailBytes: null);
    final queued = <Completer<PreviewHistogram?>>[];
    await _showPreview(
      tester,
      harness,
      loader: (file) async => PreviewImage.fromEncoded(
        bytes: file.format == CameraFileFormat.raw ? _bluePreview : _redPreview,
        source: file.format == CameraFileFormat.raw
            ? PreviewOrigin.embedded
            : PreviewOrigin.cameraJpeg,
        version: harness.previews.versionFor(file),
      ),
      computeHistogram: (bytes) {
        final completer = Completer<PreviewHistogram?>();
        queued.add(completer);
        return completer.future;
      },
    );
    expect(queued, hasLength(1));

    await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
    await tester.pumpAndSettle();
    expect(queued, hasLength(2));

    await tester.tap(find.byKey(photoPreviewFormatTabKey('jpeg')));
    await tester.pumpAndSettle();
    expect(queued, hasLength(3));

    queued[0].complete(_histogram(11));
    queued[1].complete(_histogram(22));
    await tester.pump();
    expect(find.byKey(previewHistogramSectionKey), findsNothing);

    final current = _histogram(33);
    queued[2].complete(current);
    await tester.pumpAndSettle();
    expect(find.byKey(previewHistogramSectionKey), findsOneWidget);
    expect(identical(_section(tester).histogram, current), isTrue);
    expect(_histogramLabel(tester), '基于压缩预览');
    expect(find.text('PAIR.JPG'), findsOneWidget);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets(
    'source upgrade from thumbnail to preview drops the thumbnail result',
    (tester) async {
      final file = _file('a', 'A.JPG', capturedAt: DateTime(2026, 12, 16, 10));
      final harness = await _createHarness(tester, [
        file,
      ], thumbnailBytes: _thumbnailPreview);
      final loader = Completer<PreviewImage?>();
      final queued = <Completer<PreviewHistogram?>>[];
      await _showPreview(
        tester,
        harness,
        loader: (_) => loader.future,
        computeHistogram: (bytes) {
          final completer = Completer<PreviewHistogram?>();
          queued.add(completer);
          return completer.future;
        },
      );
      expect(queued, hasLength(1), reason: 'thumbnail histogram starts first');

      loader.complete(
        PreviewImage.fromEncoded(
          bytes: _greenPreview,
          source: PreviewOrigin.cameraJpeg,
          version: harness.previews.versionFor(file),
        ),
      );
      await tester.pumpAndSettle();
      expect(queued, hasLength(2), reason: 'upgraded preview recomputes');

      queued[0].complete(_histogram(50));
      await tester.pump();
      expect(find.byKey(previewHistogramSectionKey), findsNothing);

      final current = _histogram(200);
      queued[1].complete(current);
      await tester.pumpAndSettle();
      expect(find.byKey(previewHistogramSectionKey), findsOneWidget);
      expect(identical(_section(tester).histogram, current), isTrue);
      expect(_histogramLabel(tester), '基于压缩预览');
      expect(harness.adapter.originalRequests, 0);
    },
  );

  testWidgets(
    'corrupt thumbnail hides the chart and clears the previous result',
    (tester) async {
      final files = [
        _file('a', 'A.JPG', capturedAt: DateTime(2026, 12, 16, 10)),
        _file('b', 'B.JPG', capturedAt: DateTime(2026, 12, 16, 9)),
      ];
      final harness = await _createHarness(
        tester,
        files,
        thumbnailBytes: _corruptThumbnail,
      );
      await _showPreview(
        tester,
        harness,
        loader: (file) async => file.id == 'a'
            ? PreviewImage.fromEncoded(
                bytes: _redPreview,
                source: PreviewOrigin.cameraJpeg,
                version: harness.previews.versionFor(file),
              )
            : null,
      );
      expect(find.byKey(previewHistogramSectionKey), findsOneWidget);

      await _swipeNext(tester);
      expect(find.text('B.JPG'), findsOneWidget);
      expect(find.byKey(previewHistogramSectionKey), findsNothing);
      expect(tester.takeException(), isNull);
      expect(harness.adapter.originalRequests, 0);
    },
  );

  testWidgets('missing image hides the chart and clears the previous result', (
    tester,
  ) async {
    final files = [
      _file('a', 'A.JPG', capturedAt: DateTime(2026, 12, 16, 10)),
      _file('b', 'B.JPG', capturedAt: DateTime(2026, 12, 16, 9)),
    ];
    final harness = await _createHarness(tester, files, thumbnailBytes: null);
    await _showPreview(
      tester,
      harness,
      loader: (file) async => file.id == 'a'
          ? PreviewImage.fromEncoded(
              bytes: _redPreview,
              source: PreviewOrigin.cameraJpeg,
              version: harness.previews.versionFor(file),
            )
          : null,
    );
    expect(find.byKey(previewHistogramSectionKey), findsOneWidget);

    await _swipeNext(tester);
    expect(find.text('B.JPG'), findsOneWidget);
    expect(find.byKey(previewHistogramSectionKey), findsNothing);
    expect(tester.takeException(), isNull);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets(
    'page switching stays immediate while histogram work is pending',
    (tester) async {
      final files = [
        _file('a', 'A.JPG', capturedAt: DateTime(2026, 12, 16, 10)),
        _file('b', 'B.JPG', capturedAt: DateTime(2026, 12, 16, 9)),
      ];
      final harness = await _createHarness(tester, files, thumbnailBytes: null);
      await _showPreview(
        tester,
        harness,
        loader: (file) async => PreviewImage.fromEncoded(
          bytes: file.id == 'a' ? _redPreview : _bluePreview,
          source: PreviewOrigin.cameraJpeg,
          version: harness.previews.versionFor(file),
        ),
        computeHistogram: (bytes) => Completer<PreviewHistogram?>().future,
      );

      await tester.fling(find.byType(PageView), const Offset(-280, 0), 1000);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('B.JPG'), findsOneWidget);
      expect(find.byKey(previewHistogramSectionKey), findsNothing);
      expect(tester.takeException(), isNull);
      expect(harness.adapter.originalRequests, 0);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'histogram renders in ${brightness.name} theme in portrait and landscape',
      (tester) async {
        final file = _file(
          'a',
          'A.JPG',
          capturedAt: DateTime(2026, 12, 16, 10),
        );
        final harness = await _createHarness(tester, [
          file,
        ], thumbnailBytes: null);
        await _showPreview(tester, harness, brightness: brightness);

        expect(find.byKey(previewHistogramSectionKey), findsOneWidget);
        final expectedSurface = ThemeData(brightness: brightness)
            .colorScheme
            .surface;
        final panel = tester.widget<Material>(
          find
              .descendant(
                of: find.byKey(photoPreviewInfoPanelKey),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(panel.color, expectedSurface);
        expect(
          tester.getRect(find.byKey(photoPreviewInfoPanelKey)).height,
          lessThanOrEqualTo(380),
        );
        expect(tester.takeException(), isNull);

        tester.view.physicalSize = const Size(844, 390);
        await tester.pumpAndSettle();
        expect(find.byKey(previewHistogramSectionKey), findsOneWidget);
        final canvas = tester.getRect(find.byKey(photoPreviewCanvasSurfaceKey));
        final sidePanel = tester.getRect(find.byKey(photoPreviewInfoPanelKey));
        expect(sidePanel.left, greaterThanOrEqualTo(canvas.right - 0.01));
        expect(sidePanel.width, closeTo(844 * .4, 1));
        expect(tester.takeException(), isNull);
        expect(harness.adapter.originalRequests, 0);
      },
    );
  }
}
