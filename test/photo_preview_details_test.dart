import 'dart:async';
import 'dart:typed_data';

import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/ports/preview_range_source.dart';
import 'package:camport/features/gallery/gallery_controller.dart';
import 'package:camport/features/gallery/photo_details_panel.dart';
import 'package:camport/features/gallery/photo_preview_layout.dart';
import 'package:camport/features/gallery/photo_preview_screen.dart';
import 'package:camport/features/gallery/preview_import_result.dart';
import 'package:camport/features/gallery/preview_service.dart';
import 'package:camport/features/gallery/thumbnail_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'exif_metadata_fixtures.dart';
import 'gallery_test.dart' show MemoryStore;

final Uint8List _previewBytes = img.encodeJpg(
  img.Image(width: 120, height: 80),
);

final class _DetailsCamera implements CameraAdapter, PreviewRangeSource {
  _DetailsCamera(this.files);

  final List<CameraFile> files;
  final heads = <String, Uint8List?>{};
  final pendingReads = <String, Completer<Uint8List?>>{};
  final rangeRequests = <String>[];
  int originalRequests = 0;

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: files);

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async => null;

  @override
  Stream<TransferProgress> downloadOriginal(String id, String destination) {
    originalRequests++;
    throw StateError('Shooting details must never request originals');
  }

  @override
  PreviewRangeReader openPreviewRanges(
    CameraFile file, {
    bool Function()? isNeeded,
  }) => (offset, length) async {
    rangeRequests.add('${file.id}@$offset+$length');
    final pending = pendingReads[file.id];
    if (pending != null) return pending.future;
    return heads[file.id];
  };

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CameraFile _file(
  String id,
  String name, {
  DateTime? capturedAt,
  int megabytes = 5,
  String? directory = 'DCIM/100MSDCF',
}) => CameraFile(
  id: id,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: megabytes * 1024 * 1024,
  capturedAt: capturedAt,
  thumbnailKey: '$id-v1',
  directory: directory,
);

TransferJob _queueJob(
  CameraFile file, {
  required TransferState state,
  required String destinationPath,
  PublishState publishState = PublishState.pending,
  PublicationStatus? verification,
  String? lastError,
}) => TransferJob(
  id: 'job-${file.id}',
  cameraId: '',
  cameraFileId: file.id,
  sourceVersion: file.thumbnailKey,
  sourceName: file.name,
  sourceDirectory: file.directory,
  sourceCapturedAt: file.capturedAt?.toUtc(),
  destinationPath: destinationPath,
  state: state,
  publishState: publishState,
  verification: verification,
  bytesTransferred: state == TransferState.completed ? file.byteLength : 0,
  totalBytes: file.byteLength,
  attemptCount: 1,
  lastError: lastError,
);

final class _Harness {
  _Harness(this.controller, this.thumbnails, this.adapter);

  final GalleryController controller;
  final ThumbnailRepository thumbnails;
  final _DetailsCamera adapter;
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
  final adapter = _DetailsCamera(files);
  final controller = GalleryController(
    adapter: adapter,
    preferences: preferences,
    initialFiles: files,
    autoLoad: false,
  );
  addTearDown(controller.dispose);
  final thumbnails = ThumbnailRepository(
    adapter: adapter,
    namespace: 'photo-preview-details',
  );
  addTearDown(thumbnails.dispose);
  return _Harness(controller, thumbnails, adapter);
}

Future<void> _showPreview(
  WidgetTester tester,
  _Harness harness, {
  Brightness brightness = Brightness.light,
  Size size = const Size(390, 844),
  Future<PreviewImportResult> Function(List<CameraFile>)? onImport,
  Future<Uint8List> Function(String path)? readSavedPhoto,
  Iterable<TransferJob> Function()? importedJobs,
  Listenable? activity,
  Future<PreviewImportResult> Function(CameraFile, TransferJob)?
  onRetryDownload,
  bool Function()? isConnected,
}) async {
  tester.view.physicalSize = size;
  final theme = brightness == Brightness.dark
      ? ThemeData.dark()
      : ThemeData.light();
  final service = PreviewService(
    thumbnails: harness.thumbnails,
    pairedRawFor: harness.controller.pairedRawFor,
  );
  addTearDown(service.dispose);
  Future<PreviewImage?> loader(CameraFile file) async =>
      PreviewImage.fromEncoded(
        bytes: _previewBytes,
        source: PreviewOrigin.cameraJpeg,
        version: service.versionFor(file),
      );
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: PhotoPreviewScreen(
        entry: harness.controller.visibleEntries.first,
        controller: harness.controller,
        thumbnails: harness.thumbnails,
        previews: service,
        loadCurrentPreview: loader,
        isDemo: false,
        onImport: onImport,
        readSavedPhoto: readSavedPhoto,
        importedJobs: importedJobs,
        activity: activity,
        onRetryDownload: onRetryDownload,
        isConnected: isConnected,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openDetails(WidgetTester tester, {bool settle = true}) async {
  await tester.tap(find.byKey(photoPreviewDetailsButtonKey));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _closeDetails(WidgetTester tester, {bool settle = true}) async {
  await tester.tap(find.byKey(photoDetailsCloseKey));
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Finder _detailRow(String label, String value) => find.descendant(
  of: find.byKey(photoDetailsPanelKey),
  matching: find.bySemanticsLabel('$label：$value'),
);

Finder _anyDetailRow(String label) => find.descendant(
  of: find.byKey(photoDetailsPanelKey),
  matching: find.bySemanticsLabel(RegExp('^$label：')),
);

void _expectSummary(WidgetTester tester, List<String> labels) {
  final summary = find.byKey(photoExposureSummaryKey);
  expect(summary, findsOneWidget);
  for (final label in labels) {
    expect(
      find.descendant(of: summary, matching: find.text(label)),
      findsOneWidget,
      reason: label,
    );
  }
}

void _expectBoundedHeaderReads(_Harness harness, List<CameraFile> files) {
  expect(harness.adapter.originalRequests, 0);
  final sizes = {for (final file in files) file.id: file.byteLength};
  expect(harness.adapter.rangeRequests, isNotEmpty);
  for (final request in harness.adapter.rangeRequests) {
    final match = RegExp(r'^(.+)@(\d+)\+(\d+)$').firstMatch(request);
    expect(match, isNotNull, reason: request);
    final id = match!.group(1)!;
    final offset = int.parse(match.group(2)!);
    final length = int.parse(match.group(3)!);
    expect(offset, 0, reason: request);
    expect(length, lessThanOrEqualTo(65536), reason: request);
    expect(length, lessThanOrEqualTo(sizes[id]!), reason: request);
  }
}

void main() {
  testWidgets(
    'shows familiar exposure units first and opens full shooting details',
    (tester) async {
      final jpeg = _file(
        'jpeg',
        'DSC_0042.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
      );
      final harness = await _createHarness(tester, [jpeg]);
      harness.adapter.heads['jpeg'] = realisticJpegExif();
      await _showPreview(tester, harness);

      _expectSummary(tester, const ['35 mm', 'ƒ/8', '1/250 s', 'ISO 200']);
      expect(find.byKey(photoDetailsPanelKey), findsNothing);
      expect(find.byKey(photoPreviewDetailsButtonKey), findsOneWidget);

      await _openDetails(tester);
      expect(find.byKey(photoDetailsPanelKey), findsOneWidget);
      for (final (label, value) in const [
        ('拍摄时间', '2026-11-12 16:32'),
        ('相机型号', 'SONY ILCE-6400'),
        ('镜头', 'E 16-50mm F3.5-5.6 OSS'),
        ('曝光模式', '光圈优先'),
        ('曝光补偿', '−0.3 EV'),
        ('测光模式', '多重测光'),
        ('白平衡', '自动'),
        ('闪光灯', '未闪光'),
        ('文件格式', 'JPEG'),
        ('文件大小', '5.0 MB'),
        ('原片分辨率', '6000 × 4000'),
        ('像素数', '2400 万像素'),
        ('宽高比', '3 : 2'),
        ('存储卡目录', 'DCIM/100MSDCF'),
        ('原片状态', '未下载'),
        ('GPS 坐标', '46.6943° N, 12.0854° E'),
      ]) {
        expect(
          _detailRow(label, value),
          findsOneWidget,
          reason: '$label=$value',
        );
      }
      expect(_anyDetailRow('保存位置'), findsNothing);
      expect(find.textContaining('120 × 80'), findsNothing);
      expect(find.bySemanticsLabel('拍摄详情'), findsWidgets);

      await _closeDetails(tester);
      expect(find.byKey(photoDetailsPanelKey), findsNothing);
      expect(find.byKey(photoExposureSummaryKey), findsOneWidget);
      expect(harness.adapter.rangeRequests, ['jpeg@0+65536']);
      _expectBoundedHeaderReads(harness, [jpeg]);
    },
  );

  testWidgets('upward swipe on the exposure row opens details', (tester) async {
    final jpeg = _file(
      'jpeg',
      'DSC_0042.JPG',
      capturedAt: DateTime(2026, 11, 12, 16, 32),
    );
    final harness = await _createHarness(tester, [jpeg]);
    harness.adapter.heads['jpeg'] = realisticJpegExif();
    await _showPreview(tester, harness);

    final summary = find.byKey(photoExposureSummaryKey);
    expect(summary, findsOneWidget);
    await tester.drag(summary, const Offset(0, -90));
    await tester.pumpAndSettle();
    expect(find.byKey(photoDetailsPanelKey), findsOneWidget);
    expect(_detailRow('曝光模式', '光圈优先'), findsOneWidget);
    _expectBoundedHeaderReads(harness, [jpeg]);
  });

  testWidgets(
    'details stay scoped to the current original and never borrow fields',
    (tester) async {
      final time = DateTime(2026, 11, 12, 16, 32);
      final jpeg = _file('jpeg', 'PAIR.JPG', capturedAt: time, megabytes: 5);
      final raw = _file('raw', 'PAIR.ARW', capturedAt: time, megabytes: 24);
      final harness = await _createHarness(tester, [jpeg, raw]);
      harness.adapter.heads['jpeg'] = realisticJpegExif();
      harness.adapter.heads['raw'] = buildTiff(
        ifd0: standardIfd0(make: 'SONY', model: 'ILCE-7M4'),
        exif: standardExif(
          iso: 1600,
          focalLength: (70, 1),
          lensModel: null,
          exposureBias: (1, 3),
          pixelWidth: 7008,
          pixelHeight: 4672,
        ),
      );
      await _showPreview(tester, harness);

      _expectSummary(tester, const ['35 mm', 'ƒ/8', '1/250 s', 'ISO 200']);
      await _openDetails(tester);
      expect(_detailRow('相机型号', 'SONY ILCE-6400'), findsOneWidget);
      expect(_detailRow('镜头', 'E 16-50mm F3.5-5.6 OSS'), findsOneWidget);
      expect(_detailRow('GPS 坐标', '46.6943° N, 12.0854° E'), findsOneWidget);
      await _closeDetails(tester);

      await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
      await tester.pumpAndSettle();
      expect(find.text('PAIR.ARW'), findsOneWidget);
      _expectSummary(tester, const ['70 mm', 'ƒ/8', '1/250 s', 'ISO 1600']);

      await _openDetails(tester);
      expect(_detailRow('相机型号', 'SONY ILCE-7M4'), findsOneWidget);
      expect(_detailRow('曝光补偿', '+0.3 EV'), findsOneWidget);
      expect(_detailRow('原片分辨率', '7008 × 4672'), findsOneWidget);
      expect(_detailRow('文件格式', 'RAW（ARW）'), findsOneWidget);
      expect(_anyDetailRow('镜头'), findsNothing);
      expect(find.text('拍摄位置'), findsNothing);
      expect(_anyDetailRow('GPS 坐标'), findsNothing);
      expect(find.text('SONY ILCE-6400'), findsNothing);
      expect(find.text('46.6943° N, 12.0854° E'), findsNothing);
      expect(find.textContaining('120 × 80'), findsNothing);
      _expectBoundedHeaderReads(harness, [jpeg, raw]);
    },
  );

  testWidgets(
    'missing or corrupt EXIF hides empty groups without preview substitution',
    (tester) async {
      final corrupt = _file('corrupt', 'CORRUPT.JPG', megabytes: 3);
      final harness = await _createHarness(tester, [corrupt]);
      harness.adapter.heads['corrupt'] = Uint8List.fromList([
        0xff,
        0xd8,
        0x01,
        0x02,
        0x03,
        0x04,
      ]);
      await _showPreview(tester, harness);

      expect(find.byKey(photoExposureSummaryKey), findsNothing);
      await _openDetails(tester);
      expect(find.text('相机与镜头'), findsNothing);
      expect(find.text('曝光与色彩'), findsNothing);
      expect(find.text('拍摄位置'), findsNothing);
      expect(find.text('原片信息'), findsOneWidget);
      for (final (label, value) in const [
        ('文件格式', 'JPEG'),
        ('文件大小', '3.0 MB'),
        ('原片状态', '未下载'),
      ]) {
        expect(_detailRow(label, value), findsOneWidget, reason: label);
      }
      expect(_anyDetailRow('原片分辨率'), findsNothing);
      expect(_anyDetailRow('像素数'), findsNothing);
      expect(_anyDetailRow('宽高比'), findsNothing);
      expect(_anyDetailRow('GPS 坐标'), findsNothing);
      expect(find.textContaining('120 × 80'), findsNothing);
      _expectBoundedHeaderReads(harness, [corrupt]);
    },
  );

  testWidgets(
    'corrupt orientation keeps the remaining trusted fields visible',
    (tester) async {
      final jpeg = _file(
        'jpeg',
        'ORIENT.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
      );
      final harness = await _createHarness(tester, [jpeg]);
      harness.adapter.heads['jpeg'] = wrapJpegExif(
        buildTiff(
          ifd0: standardIfd0(orientation: 9),
          exif: standardExif(iso: 800, exposureBias: (1, 3)),
          gps: standardGps(),
        ),
      );
      await _showPreview(tester, harness);

      _expectSummary(tester, const ['35 mm', 'ƒ/8', '1/250 s', 'ISO 800']);
      await _openDetails(tester);
      expect(_detailRow('曝光补偿', '+0.3 EV'), findsOneWidget);
      expect(_detailRow('原片分辨率', '6000 × 4000'), findsOneWidget);
      expect(tester.takeException(), isNull);
      _expectBoundedHeaderReads(harness, [jpeg]);
    },
  );

  testWidgets(
    'stale metadata from a previous image does not overwrite the current file',
    (tester) async {
      final first = _file(
        'first',
        'FIRST.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
      );
      final second = _file(
        'second',
        'SECOND.JPG',
        capturedAt: DateTime(2026, 11, 11, 16, 32),
      );
      final harness = await _createHarness(tester, [first, second]);
      final pendingFirst = Completer<Uint8List?>();
      harness.adapter.pendingReads['first'] = pendingFirst;
      harness.adapter.heads['second'] = realisticJpegExif();
      final stale = wrapJpegExif(
        buildTiff(
          ifd0: standardIfd0(model: 'STALE-BODY'),
          exif: standardExif(iso: 6400, focalLength: (85, 1)),
          gps: standardGps(),
        ),
      );
      await _showPreview(tester, harness);
      expect(find.text('FIRST.JPG'), findsOneWidget);
      expect(harness.adapter.rangeRequests, ['first@0+65536']);
      expect(find.byKey(photoExposureSummaryKey), findsNothing);

      await tester.fling(find.byType(PageView), const Offset(-280, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.text('SECOND.JPG'), findsOneWidget);
      _expectSummary(tester, const ['35 mm', 'ƒ/8', '1/250 s', 'ISO 200']);
      expect(harness.adapter.rangeRequests, [
        'first@0+65536',
        'second@0+65536',
      ]);

      pendingFirst.complete(stale);
      await tester.pumpAndSettle();
      _expectSummary(tester, const ['35 mm', 'ƒ/8', '1/250 s', 'ISO 200']);
      expect(find.text('ISO 6400'), findsNothing);
      expect(find.text('85 mm'), findsNothing);
      await _openDetails(tester);
      expect(_detailRow('相机型号', 'SONY ILCE-6400'), findsOneWidget);
      expect(find.text('SONY STALE-BODY'), findsNothing);
      _expectBoundedHeaderReads(harness, [first, second]);
    },
  );

  testWidgets(
    'stale metadata from a previous format does not overwrite the current format',
    (tester) async {
      final time = DateTime(2026, 11, 12, 16, 32);
      final jpeg = _file('jpeg', 'PAIR.JPG', capturedAt: time, megabytes: 5);
      final raw = _file('raw', 'PAIR.ARW', capturedAt: time, megabytes: 24);
      final harness = await _createHarness(tester, [jpeg, raw]);
      final pendingJpeg = Completer<Uint8List?>();
      harness.adapter.pendingReads['jpeg'] = pendingJpeg;
      harness.adapter.heads['raw'] = buildTiff(
        ifd0: standardIfd0(model: 'ILCE-7M4'),
        exif: standardExif(
          iso: 1600,
          focalLength: (70, 1),
          exposureBias: (1, 3),
        ),
      );
      await _showPreview(tester, harness);
      expect(harness.adapter.rangeRequests, ['jpeg@0+65536']);

      await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
      await tester.pumpAndSettle();
      expect(find.text('PAIR.ARW'), findsOneWidget);
      _expectSummary(tester, const ['70 mm', 'ƒ/8', '1/250 s', 'ISO 1600']);

      pendingJpeg.complete(realisticJpegExif());
      await tester.pumpAndSettle();
      _expectSummary(tester, const ['70 mm', 'ƒ/8', '1/250 s', 'ISO 1600']);
      expect(find.text('ISO 200'), findsNothing);
      expect(find.text('35 mm'), findsNothing);
      await _openDetails(tester);
      expect(_detailRow('相机型号', 'SONY ILCE-7M4'), findsOneWidget);
      expect(_detailRow('曝光补偿', '+0.3 EV'), findsOneWidget);
      expect(find.text('SONY ILCE-6400'), findsNothing);
      _expectBoundedHeaderReads(harness, [jpeg, raw]);
    },
  );

  testWidgets(
    'save status and path only show after a verified completed import',
    (tester) async {
      const savedPath = '/storage/Download/CamPort/DSC_0042.JPG';
      final jpeg = _file(
        'jpeg',
        'DSC_0042.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
      );
      final harness = await _createHarness(tester, [jpeg]);
      harness.adapter.heads['jpeg'] = realisticJpegExif();
      final gate = Completer<PreviewImportResult>();
      final imported = <List<String>>[];
      final jobs = <TransferJob>[];
      final activity = ValueNotifier(0);
      addTearDown(activity.dispose);
      TransferJob? retriedJob;
      await _showPreview(
        tester,
        harness,
        activity: activity,
        importedJobs: () => jobs,
        onImport: (files) {
          imported.add([for (final file in files) file.id]);
          return gate.future;
        },
        onRetryDownload: (file, job) async {
          retriedJob = job;
          jobs
            ..clear()
            ..add(
              _queueJob(
                file,
                state: TransferState.completed,
                publishState: PublishState.published,
                verification: PublicationStatus.matched,
                destinationPath: savedPath,
              ),
            );
          activity.value++;
          return PreviewImportResult(
            completed: {file.id: savedPath},
            queued: const [],
            failed: const {},
          );
        },
        readSavedPhoto: (_) async => _previewBytes,
      );

      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pump();
      expect(imported, [
        ['jpeg'],
      ]);
      expect(find.text('正在传输当前原片…'), findsOneWidget);
      await _openDetails(tester, settle: false);
      expect(_detailRow('原片状态', '正在传输原片…'), findsOneWidget);
      expect(_anyDetailRow('保存位置'), findsNothing);
      await _closeDetails(tester, settle: false);
      expect(find.textContaining('保存位置：'), findsNothing);

      gate.complete(
        const PreviewImportResult(completed: {}, queued: ['jpeg'], failed: {}),
      );
      await tester.pumpAndSettle();
      expect(find.text('排队中'), findsOneWidget);
      await _openDetails(tester);
      expect(_detailRow('原片状态', '已加入导入队列 · 继续传输中'), findsOneWidget);
      expect(_anyDetailRow('保存位置'), findsNothing);
      await _closeDetails(tester);
      expect(find.textContaining('保存位置：'), findsNothing);

      jobs.add(
        _queueJob(
          jpeg,
          state: TransferState.failed,
          destinationPath: savedPath,
          lastError: '空间不足',
        ),
      );
      activity.value++;
      await tester.pumpAndSettle();
      expect(find.text('下载失败：空间不足'), findsOneWidget);
      await _openDetails(tester);
      expect(_detailRow('原片状态', '导入失败：空间不足'), findsOneWidget);
      expect(_anyDetailRow('保存位置'), findsNothing);
      await _closeDetails(tester);
      expect(find.textContaining('保存位置：'), findsNothing);

      await tester.tap(find.byKey(photoPreviewRetryKey));
      await tester.pumpAndSettle();
      expect(retriedJob?.id, 'job-jpeg');
      expect(imported, [
        ['jpeg'],
      ]);
      expect(find.text('保存位置：$savedPath'), findsOneWidget);
      await _openDetails(tester);
      expect(_detailRow('原片状态', '已保存原片'), findsOneWidget);
      expect(_detailRow('保存位置', savedPath), findsOneWidget);
      _expectBoundedHeaderReads(harness, [jpeg]);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'portrait bottom sheet scrolls with theme colors and semantics in ${brightness.name} theme',
      (tester) async {
        final jpeg = _file(
          'jpeg',
          'DSC_0042.JPG',
          capturedAt: DateTime(2026, 11, 12, 16, 32),
        );
        final harness = await _createHarness(tester, [jpeg]);
        harness.adapter.heads['jpeg'] = realisticJpegExif();
        await _showPreview(tester, harness, brightness: brightness);
        await _openDetails(tester);

        final theme = ThemeData(brightness: brightness);
        final panel = tester.widget<Material>(find.byKey(photoDetailsPanelKey));
        expect(panel.color, theme.colorScheme.surface);
        final panelRect = tester.getRect(find.byKey(photoDetailsPanelKey));
        final canvasRect = tester.getRect(
          find.byKey(photoPreviewCanvasSurfaceKey),
        );
        expect(panelRect.left, closeTo(0, 0.5));
        expect(panelRect.right, closeTo(390, 0.5));
        expect(panelRect.bottom, lessThanOrEqualTo(844));
        expect(panelRect.bottom, greaterThan(canvasRect.bottom));
        expect(panelRect.height, lessThanOrEqualTo(844 * .88));
        expect(
          find.byWidgetPredicate(
            (widget) => widget is ColoredBox && widget.color == Colors.black54,
          ),
          findsOneWidget,
        );
        expect(_detailRow('曝光模式', '光圈优先'), findsOneWidget);
        expect(find.byTooltip('关闭拍摄详情'), findsOneWidget);
        expect(find.bySemanticsLabel('拍摄详情'), findsWidgets);

        final scrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(photoDetailsScrollKey),
            matching: find.byType(Scrollable),
          ),
        );
        expect(scrollable.position.maxScrollExtent, greaterThan(0));
        await tester.drag(
          find.byKey(photoDetailsScrollKey),
          const Offset(0, -200),
        );
        await tester.pump();
        expect(scrollable.position.pixels, greaterThan(0));

        await tester.tapAt(const Offset(195, 80));
        await tester.pumpAndSettle();
        expect(find.byKey(photoDetailsPanelKey), findsNothing);
        _expectBoundedHeaderReads(harness, [jpeg]);
      },
    );

    testWidgets(
      'landscape right details pane scrolls in ${brightness.name} theme',
      (tester) async {
        final jpeg = _file(
          'jpeg',
          'DSC_0042.JPG',
          capturedAt: DateTime(2026, 11, 12, 16, 32),
        );
        final harness = await _createHarness(tester, [jpeg]);
        harness.adapter.heads['jpeg'] = realisticJpegExif();
        await _showPreview(
          tester,
          harness,
          brightness: brightness,
          size: const Size(844, 390),
        );
        await _openDetails(tester);

        expect(find.byKey(photoPreviewInfoPanelKey), findsNothing);
        final canvasRect = tester.getRect(
          find.byKey(photoPreviewCanvasSurfaceKey),
        );
        final panelRect = tester.getRect(find.byKey(photoDetailsPanelKey));
        expect(panelRect.left, greaterThanOrEqualTo(canvasRect.right - 0.5));
        expect(panelRect.right, closeTo(844, 0.5));
        expect(panelRect.width, closeTo(844 * .4, 1.5));
        expect(panelRect.top, closeTo(canvasRect.top, 0.5));
        expect(
          find.byWidgetPredicate(
            (widget) => widget is ColoredBox && widget.color == Colors.black54,
          ),
          findsNothing,
        );

        final scrollable = tester.state<ScrollableState>(
          find.descendant(
            of: find.byKey(photoDetailsScrollKey),
            matching: find.byType(Scrollable),
          ),
        );
        expect(scrollable.position.maxScrollExtent, greaterThan(0));
        await tester.drag(
          find.byKey(photoDetailsScrollKey),
          const Offset(0, -120),
        );
        await tester.pump();
        expect(scrollable.position.pixels, greaterThan(0));
        expect(_detailRow('曝光模式', '光圈优先'), findsOneWidget);
        expect(find.text('原片信息'), findsOneWidget);

        await _closeDetails(tester);
        expect(find.byKey(photoPreviewInfoPanelKey), findsOneWidget);
        _expectBoundedHeaderReads(harness, [jpeg]);
      },
    );
  }

  testWidgets(
    'rotation keeps details open across bottom sheet and right pane',
    (tester) async {
      final jpeg = _file(
        'jpeg',
        'DSC_0042.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
      );
      final harness = await _createHarness(tester, [jpeg]);
      harness.adapter.heads['jpeg'] = realisticJpegExif();
      await _showPreview(tester, harness);
      await _openDetails(tester);
      expect(
        tester.getRect(find.byKey(photoDetailsPanelKey)).width,
        closeTo(390, 0.5),
      );

      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(find.byKey(photoDetailsPanelKey), findsOneWidget);
      expect(find.byKey(photoPreviewInfoPanelKey), findsNothing);
      final landscapeRect = tester.getRect(find.byKey(photoDetailsPanelKey));
      final canvasRect = tester.getRect(
        find.byKey(photoPreviewCanvasSurfaceKey),
      );
      expect(landscapeRect.left, greaterThanOrEqualTo(canvasRect.right - 0.5));
      expect(landscapeRect.width, closeTo(844 * .4, 1.5));
      expect(_detailRow('曝光模式', '光圈优先'), findsOneWidget);

      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(find.byKey(photoDetailsPanelKey), findsOneWidget);
      expect(
        tester.getRect(find.byKey(photoDetailsPanelKey)).width,
        closeTo(390, 0.5),
      );
      expect(
        find.byWidgetPredicate(
          (widget) => widget is ColoredBox && widget.color == Colors.black54,
        ),
        findsOneWidget,
      );
      expect(_detailRow('曝光模式', '光圈优先'), findsOneWidget);
      _expectBoundedHeaderReads(harness, [jpeg]);
    },
  );

  testWidgets(
    'verified completed queue job shows saved status and path in details',
    (tester) async {
      const savedPath = '/storage/Download/CamPort/DSC_0042.JPG';
      final jpeg = _file(
        'jpeg',
        'DSC_0042.JPG',
        capturedAt: DateTime(2026, 11, 12, 16, 32),
      );
      final harness = await _createHarness(tester, [jpeg]);
      harness.adapter.heads['jpeg'] = realisticJpegExif();
      final jobs = <TransferJob>[
        TransferJob(
          id: 'job-jpeg',
          cameraId: '',
          cameraFileId: jpeg.id,
          sourceVersion: jpeg.thumbnailKey,
          sourceName: jpeg.name,
          sourceDirectory: jpeg.directory,
          sourceCapturedAt: jpeg.capturedAt?.toUtc(),
          destinationPath: savedPath,
          state: TransferState.completed,
          publishState: PublishState.published,
          verification: PublicationStatus.matched,
          bytesTransferred: jpeg.byteLength,
          totalBytes: jpeg.byteLength,
          attemptCount: 1,
        ),
      ];
      await _showPreview(
        tester,
        harness,
        importedJobs: () => jobs,
        readSavedPhoto: (_) async => _previewBytes,
      );
      expect(find.text('保存位置：$savedPath'), findsOneWidget);

      await _openDetails(tester);
      expect(_detailRow('原片状态', '已保存原片'), findsOneWidget);
      expect(_detailRow('保存位置', savedPath), findsOneWidget);

      jobs.first = jobs.first.copyWith(
        verification: PublicationStatus.lengthMismatch,
      );
      await _closeDetails(tester);
      await _showPreview(
        tester,
        harness,
        importedJobs: () => jobs,
        readSavedPhoto: (_) async => _previewBytes,
      );
      expect(find.textContaining('保存位置：'), findsNothing);
      expect(find.byKey(const ValueKey('saved-original-image')), findsNothing);
      await _openDetails(tester);
      expect(_detailRow('原片状态', '导入失败：尚未确认发布成功，未标记为已保存'), findsOneWidget);
      expect(_anyDetailRow('保存位置'), findsNothing);
      _expectBoundedHeaderReads(harness, [jpeg]);
    },
  );
}
