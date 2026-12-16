import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camport/app/app_runtime.dart';
import 'package:camport/app/app_theme.dart';
import 'package:camport/data/adapters/camera_session_factory.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_session.dart';
import 'package:camport/domain/ports/camera_preview_source.dart';
import 'package:camport/domain/ports/preview_range_source.dart';
import 'package:camport/features/connection/connect_screen.dart';
import 'package:camport/features/gallery/preview_histogram_widget.dart';
import 'package:camport/platform/transfer_background.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'app_runtime_test.dart' show FakeSharedStorageBackend;
import 'exif_metadata_fixtures.dart';
import 'orientation_fixtures.dart' show portraitJpeg;
import 'qr_connection_flow_test.dart'
    show FlowBackground, FlowCredentials, FlowFactory, FlowSession, credential;

final _newer = DateTime(2025, 11, 12, 11, 0);
final _older = DateTime(2025, 11, 11, 11, 0);

class _JourneyBackground extends FlowBackground {
  @override
  Future<void> update({
    required String filename,
    required int bytes,
    int? total,
  }) async {}
}

CameraFile _photo(String id, String name, DateTime capturedAt) => CameraFile(
  id: id,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: 256 * 1024,
  capturedAt: capturedAt,
  directory: 'DCIM/100MSDCF',
  thumbnailKey: '$id-v1',
);

class _JourneyCamera extends FlowFactory {
  _JourneyCamera() {
    files = [
      _photo('pair-jpeg', 'PAIR.JPG', _newer),
      _photo('pair-raw', 'PAIR.ARW', _newer),
      _photo('older', 'OLDER.JPG', _older),
      _photo('other', 'OTHER.JPG', _older),
    ];
  }

  final originalRequests = <String>[];
  final thumbnail = portraitJpeg(width: 480, height: 270);
  final preview = portraitJpeg(width: 2400, height: 1350);

  late final originals = {
    for (final file in files)
      file.id: Uint8List(file.byteLength)..setAll(0, _fileHeader(file)),
  };

  List<int> _fileHeader(CameraFile file) {
    final tiff = buildTiff(ifd0: standardIfd0(), exif: standardExif());
    if (file.format == CameraFileFormat.raw) return tiff;
    return [...wrapJpegExif(tiff, includeEoi: false), ...thumbnail.skip(2)];
  }

  @override
  CameraSession create({required Uint8List guid}) => _JourneySession(this);
}

class _JourneySession extends FlowSession
    implements PreviewRangeSource, CameraPreviewSource {
  _JourneySession(this.camera) : super(camera);

  final _JourneyCamera camera;

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: camera.files);

  @override
  String? get cacheNamespace => 'v4-journey-camera';

  @override
  Future<CameraFile> describeFile(String fileId) async =>
      camera.files.singleWhere((file) => file.id == fileId);

  @override
  PreviewDevice previewDevice(CameraFile file) => (
    model: 'ZV-E10',
    firmware: 'fixture',
    mode: 'fixture',
    format: file.format,
  );

  @override
  List<PreviewMethod> verifiedPreviewMethods(PreviewDevice device) =>
      device.format == CameraFileFormat.jpeg ? [PreviewMethod.cameraJpeg] : [];

  @override
  Future<Uint8List?> requestPreview(
    CameraFile file,
    PreviewMethod method, {
    required int maxEdge,
    required int maxBytes,
  }) async => file.format == CameraFileFormat.jpeg ? camera.preview : null;

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async => camera.thumbnail;

  @override
  PreviewRangeReader openPreviewRanges(
    CameraFile file, {
    bool Function()? isNeeded,
  }) => (offset, length) async {
    final bytes = camera.originals[file.id]!;
    if (offset >= bytes.length) return null;
    return Uint8List.sublistView(
      bytes,
      offset,
      math.min(offset + length, bytes.length),
    );
  };

  @override
  Stream<TransferProgress> downloadOriginal(
    String fileId,
    String destinationPath,
  ) async* {
    camera.originalRequests.add(fileId);
    final bytes = camera.originals[fileId]!;
    await File(destinationPath).writeAsBytes(bytes, flush: true);
    yield TransferProgress(
      bytesTransferred: bytes.length,
      totalBytes: bytes.length,
    );
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  required String reason,
}) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue, reason: reason);
}

Future<void> _untilVisible(WidgetTester tester, Finder target) async {
  await _pumpUntil(
    tester,
    () => target.evaluate().isNotEmpty,
    reason: 'Expected $target',
  );
  expect(target, findsOneWidget);
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  expect(target, findsOneWidget);
  await tester.ensureVisible(target);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(target);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump();
}

Future<void> _back(WidgetTester tester) async {
  final button =
      [
            find.byType(BackButton),
            find.byTooltip('返回'),
            find.byTooltip('Back'),
            find.byTooltip('返回图库'),
          ]
          .map((finder) => finder.hitTestable())
          .firstWhere((finder) => finder.evaluate().isNotEmpty);
  final route = ModalRoute.of(tester.element(button))!;
  var exited = false;
  unawaited(route.completed.then((_) => exited = true));
  await tester.tap(button);
  await _pumpUntil(
    tester,
    () => exited,
    reason: 'Expected the previous page to return',
  );
}

Finder _day(String date) => find.byKey(ValueKey('calendar-day-$date'));
Finder _select(String id) => find.byKey(ValueKey('select-$id'));
Finder _histogramSource(String label) => find.byWidgetPredicate(
  (widget) =>
      widget is Semantics &&
      widget.key == previewHistogramSourceKey &&
      widget.properties.value == label,
);

void main() {
  testWidgets(
    'scan, browse, reconnect and import exactly the requested originals',
    (tester) async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      GalleryPreferences.resetShared();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 932);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('camport-v4-flow-'),
      ))!;
      final camera = _JourneyCamera();
      final background = _JourneyBackground();
      final storage = FakeSharedStorageBackend('${root.path}/shared');
      final runtime = (await tester.runAsync(() async {
        final runtime = AppRuntime(
          supportDirectory: Directory('${root.path}/state'),
          cacheDirectory: Directory('${root.path}/cache'),
          importDirectory: Directory('${root.path}/imports'),
          background: background,
          sharedStorageRoot: storage.root,
          sharedStorageBackend: storage,
          credentialStore: FlowCredentials(),
          sessionRegistry: CameraSessionRegistry([camera]),
          connectionRetryDelay: Duration.zero,
        );
        await runtime.ready;
        return runtime;
      }))!;
      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            darkTheme: AppTheme.dark,
            home: ConnectScreen(
              runtime: runtime,
              scanQr: (_) async => credential,
            ),
          ),
        );
        await _tap(tester, find.text('扫描相机二维码'));
        await _untilVisible(tester, find.text('相机日历'));
        await _untilVisible(tester, find.textContaining('上次同步'));
        expect(find.text('Sony ZV-E10'), findsOneWidget);
        expect(find.bySemanticsLabel('2025-11-12 · 2 个文件'), findsOneWidget);
        expect(find.bySemanticsLabel('2025-11-11 · 2 个文件'), findsOneWidget);

        final stalled = camera.handshake = Completer<void>();
        background.interruptions.add(BackgroundTransferEvent.networkLost);
        await _untilVisible(tester, find.text('离线缓存'));
        expect(find.textContaining('缓存可能已过期'), findsOneWidget);
        expect(find.textContaining('共 4 个文件'), findsOneWidget);
        expect(camera.originalRequests, isEmpty);
        camera.handshake = null;
        stalled.complete();
        await _untilVisible(tester, find.text('已连接'));
        await _untilVisible(tester, find.textContaining('共 4 个文件'));
        expect(background.joins, 2);
        expect(camera.originalRequests, isEmpty);

        await _tap(tester, find.text('筛选与显示'));
        await _tap(tester, find.text('JPEG'));
        await _tap(tester, find.byTooltip('关闭筛选'));
        expect(find.bySemanticsLabel('2025-11-12 · 1 个文件'), findsOneWidget);
        expect(find.bySemanticsLabel('2025-11-11 · 2 个文件'), findsOneWidget);
        await _tap(tester, find.text('筛选与显示'));
        await _tap(tester, find.text('全部'));
        await _tap(tester, find.byTooltip('关闭筛选'));

        await _tap(tester, _day('2025-11-11'));
        await _untilVisible(tester, _select('older'));
        await _tap(tester, _select('older'));
        expect(find.text('已选 1 个文件'), findsOneWidget);
        await _back(tester);
        expect(find.text('已选 1 个文件'), findsOneWidget);
        await _tap(tester, _day('2025-11-12'));
        await _untilVisible(tester, _select('pair-raw'));
        await _tap(tester, find.byTooltip('更多'));
        await _tap(tester, find.text('筛选与显示'));
        await _tap(tester, find.text('合并显示同名文件'));
        await _tap(tester, find.byTooltip('关闭筛选'));
        await _tap(tester, _select('pair-jpeg'));
        expect(find.text('已选 3 个文件'), findsOneWidget);
        await _tap(tester, find.byKey(const ValueKey('preview-pair-jpeg')));
        await _untilVisible(tester, find.text('PAIR.JPG'));
        await _tap(tester, find.text('RAW'));
        expect(find.text('PAIR.ARW'), findsOneWidget);
        await _tap(tester, find.text('JPEG'));
        await _untilVisible(tester, _histogramSource('基于压缩预览'));
        await _untilVisible(tester, find.byKey(previewHistogramChartKey));
        expect(find.bySemanticsLabel('RGB · 预览直方图'), findsOneWidget);
        expect(
          tester
              .widget<Semantics>(find.byKey(previewHistogramSourceKey))
              .properties
              .value,
          '基于压缩预览',
        );
        await _tap(tester, find.byTooltip('拍摄详情'));
        await _untilVisible(tester, find.text('E 16-50mm F3.5-5.6 OSS'));
        await _tap(tester, find.byTooltip('关闭拍摄详情'));
        await _tap(tester, find.byTooltip('放大查看'));
        expect(find.byTooltip('缩小查看'), findsOneWidget);
        await _tap(tester, find.byTooltip('缩小查看'));
        expect(camera.originalRequests, isEmpty);

        final dispatcher = tester.platformDispatcher;
        addTearDown(dispatcher.clearPlatformBrightnessTestValue);
        addTearDown(dispatcher.clearTextScaleFactorTestValue);
        dispatcher.textScaleFactorTestValue = 1.35;
        for (final brightness in Brightness.values) {
          dispatcher.platformBrightnessTestValue = brightness;
          for (final size in [const Size(932, 430), const Size(430, 932)]) {
            tester.view.physicalSize = size;
            await tester.pump();
            expect(find.text('PAIR.JPG'), findsOneWidget);
            expect(find.text('已选 3 个文件'), findsOneWidget);
            expect(tester.takeException(), isNull);
          }
        }
        dispatcher.clearTextScaleFactorTestValue();
        await tester.pump();
        expect(camera.originalRequests, isEmpty);

        await _tap(tester, find.byTooltip('下载当前格式'));
        await _untilVisible(tester, find.byTooltip('已保存原片'));
        expect(camera.originalRequests, ['pair-jpeg']);
        expect(find.text('已选 3 个文件'), findsOneWidget);
        await _back(tester);
        await _back(tester);
        expect(find.text('已选 3 个文件'), findsOneWidget);

        await _tap(tester, find.text('导入'));
        await _untilVisible(tester, find.text('导入 2 个原始文件？'));
        expect(find.text('512.0 KB'), findsOneWidget);
        expect(find.textContaining('JPEG × 1'), findsOneWidget);
        expect(find.textContaining('RAW × 1'), findsOneWidget);
        expect(find.text('跳过 1 个已保存或已在队列的文件。'), findsOneWidget);
        await _tap(tester, find.byTooltip('取消'));
        expect(find.text('已选 3 个文件'), findsOneWidget);
        expect(camera.originalRequests, ['pair-jpeg']);
        await _tap(tester, find.text('导入'));
        await _tap(tester, find.text('加入导入队列'));
        await _untilVisible(tester, find.text('导入队列'));
        await _pumpUntil(
          tester,
          () => find.text('已完成').evaluate().length == 3,
          reason: 'Expected three completed file rows',
        );
        expect(
          camera.originalRequests,
          unorderedEquals(['pair-jpeg', 'pair-raw', 'older']),
        );
        expect(find.text('OTHER.JPG'), findsNothing);
        await _tap(tester, find.text('PAIR.ARW'));
        expect(find.text('已发布'), findsOneWidget);
        expect(find.text('已通过'), findsOneWidget);
        expect(
          find.textContaining('content://media/external_primary/downloads/'),
          findsOneWidget,
        );
        for (final (name, id, folder) in [
          ('PAIR.JPG', 'pair-jpeg', 'Pictures'),
          ('PAIR.ARW', 'pair-raw', 'Download'),
          ('OLDER.JPG', 'older', 'Pictures'),
        ]) {
          final bytes = await tester.runAsync(
            () => File('${storage.root}/$folder/CamPort/$name').readAsBytes(),
          );
          expect(
            bytes,
            camera.originals[id],
            reason: 'Published bytes for $name',
          );
        }
        await _back(tester);
        await _back(tester);
        expect(find.text('已选 0 个文件'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        final closed = runtime.close();
        var finished = false;
        final cleanup = closed.whenComplete(() => finished = true);
        await _pumpUntil(
          tester,
          () => finished,
          reason: 'Expected the runtime to close',
        );
        await cleanup;
        await tester.runAsync(() => root.delete(recursive: true));
      }
    },
  );
}
