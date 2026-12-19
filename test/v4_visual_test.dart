import 'dart:io';
import 'dart:ui' as ui;

import 'package:camport/app/app_runtime.dart';
import 'package:camport/app/camera_transfer_app.dart';
import 'package:camport/data/adapters/camera_session_factory.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/data/local/thumbnail_disk_cache.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/features/gallery/photo_details_panel.dart';
import 'package:camport/features/gallery/photo_preview_gestures.dart';
import 'package:camport/features/gallery/photo_preview_layout.dart';
import 'package:camport/features/gallery/preview_histogram_widget.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'import_queue_reverify_test.dart' show FakeSharedStorage;
import 'qr_connection_flow_test.dart' show FlowCredentials, credential;
import 'v4_visual_fixtures.dart';

const _surface = ValueKey('visual-capture');
const _scanner = MethodChannel('dev.steenbakker.mobile_scanner/scanner/method');
const _scannerEvents = MethodChannel(
  'dev.steenbakker.mobile_scanner/scanner/event',
);
const _scannerOrientation = MethodChannel(
  'dev.steenbakker.mobile_scanner/scanner/deviceOrientation',
);
const _appInfo = MethodChannel('camport/app_info');
const _portrait = Size(390, 844);
const _landscape = Size(844, 390);

const _groups = {
  'connection': {1: '连接相机', 2: '扫码配对 · 相机权限被拒', 3: '连接失败', 13: '相机管理'},
  'browse': {
    4: '相机日历',
    5: '完整图库',
    6: '单图预览',
    7: '筛选与显示',
    12: '离线缓存',
    14: '拍摄详情',
  },
  'transfer': {8: '确认导入', 9: '导入队列', 10: '导入详情', 11: '传输失败'},
};

void main() {
  final output = Platform.environment['CAMPORT_V4_VISUAL_DIR'];
  if (output == null) {
    test(
      'v4 visual capture is opt-in via CAMPORT_V4_VISUAL_DIR',
      () {},
      skip: true,
    );
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();
  late VisualCameraFactory camera;

  setUpAll(() async {
    final override = Platform.environment['CAMPORT_V4_VISUAL_FONT'];
    Future<void> loadFamily(String family, List<String> paths) async {
      final existing = paths.where((path) => File(path).existsSync()).toList();
      if (existing.isEmpty) return;
      final loader = FontLoader(family);
      for (final path in existing) {
        final bytes = await File(path).readAsBytes();
        loader.addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
      }
      await loader.load();
    }

    final overridden = override
        ?.split(Platform.isWindows ? ';' : ':')
        .where((path) => path.isNotEmpty)
        .toList();
    final inter = overridden ?? ['assets/fonts/Inter-VF.ttf'];
    final noto = overridden ?? ['assets/fonts/NotoSansSC-VF.ttf'];
    if (overridden != null &&
        overridden.every((path) => !File(path).existsSync())) {
      throw StateError('Set CAMPORT_V4_VISUAL_FONT to a Chinese TTF/OTF/TTC.');
    }
    await loadFamily('Inter', inter);
    await loadFamily('NotoSansSC', noto);
    for (final family in ['Roboto', 'FlutterTest']) {
      await loadFamily(family, [...inter, ...noto]);
    }
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    camera = VisualCameraFactory.fromBaseline();
    Directory(output).createSync(recursive: true);
  });

  for (final brightness in Brightness.values) {
    for (final size in const [
      _portrait,
      _landscape,
      Size(668, 1069),
      Size(1069, 668),
    ]) {
      final portrait = size.height > size.width;
      final device = size.shortestSide >= 600 ? 'tablet-' : '';
      final mode =
          '$device${brightness.name}-${portrait ? 'portrait' : 'landscape'}';
      testWidgets('renders 13 V4 scenes in $mode', (tester) async {
        final previousPreferences = SharedPreferencesAsyncPlatform.instance;
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
        GalleryPreferences.resetShared();
        addTearDown(() {
          GalleryPreferences.resetShared();
          SharedPreferencesAsyncPlatform.instance = previousPreferences;
        });
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        _mockScannerPermission(tester);
        _mockAppInfo(tester);

        final tempRoot = Directory.systemTemp.createTempSync('v4-visual-');
        final sharedRoot = Directory('/tmp/camport-v4-visual-data/$mode');
        if (sharedRoot.existsSync()) sharedRoot.deleteSync(recursive: true);
        sharedRoot.createSync(recursive: true);
        addTearDown(() {
          if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
          if (sharedRoot.existsSync()) sharedRoot.deleteSync(recursive: true);
        });
        final runtime = (await tester.runAsync(() async {
          final storage = FakeSharedStorage(sharedRoot.path);
          final runtime = AppRuntime(
            supportDirectory: Directory('${tempRoot.path}/state'),
            cacheDirectory: Directory('${tempRoot.path}/cache'),
            importDirectory: Directory('${tempRoot.path}/imports'),
            sharedStorageRoot: storage.root,
            sharedStorageBackend: storage,
            background: VisualBackground(),
            credentialStore: FlowCredentials(),
            sessionRegistry: CameraSessionRegistry([camera]),
            connectionRetryDelay: Duration.zero,
          );
          await runtime.ready;
          camera.failuresBeforeFound = 0;
          camera.downloads = 0;
          await runtime.connectFromQr(credential);
          final namespace = runtime.thumbnailNamespace!;
          for (final file in camera.files.take(6)) {
            final key = ThumbnailDiskCache.keyFor(
              namespace,
              file.id,
              file.thumbnailKey,
              file.byteLength,
              file.capturedAt,
            );
            await runtime.cache.write(key, camera.photoFor(file.id));
          }
          await runtime.disconnect();
          return runtime;
        }))!;
        final shots = _Screenshots(tester);
        try {
          await tester.pumpWidget(
            RepaintBoundary(
              key: _surface,
              child: CameraTransferApp(runtimeFactory: () async => runtime),
            ),
          );
          await tester.pumpAndSettle();
          await shots.capture(1, find.text('连接你的相机'));
          await shots.writeSingle(output, 'home-$mode.png', 1);
          await _tap(tester, find.text('扫描相机二维码'));
          await shots.capture(2, find.text('无法启动相机'));
          await _back(tester);
          await _back(tester);

          camera.failuresBeforeFound = camera.searches + 1;
          await _tap(tester, find.text('已连接相机 Wi-Fi？搜索相机'));
          await shots.capture(3, find.text('还没有找到相机'));
          await _tap(tester, find.text('重新搜索'));
          await _waitFor(tester, find.text('2026 年 11 月'));
          await shots.capture(4, find.textContaining('上次同步'));
          await shots.writeSingle(output, 'calendar-$mode.png', 4);

          await _tap(
            tester,
            find.byKey(const ValueKey('calendar-day-2026-11-12')),
          );
          await _openFilters(tester);
          await _tap(tester, find.text('合并显示同名文件'));
          await _tap(tester, find.byTooltip('关闭筛选'));
          final pair = find.byKey(const ValueKey('select-jpg-0'));
          final preview = find.byKey(const ValueKey('preview-jpg-0'));
          await _waitFor(tester, preview);
          await shots.capture(5, find.text('相机图库'));

          await _tap(tester, pair);
          await _tap(tester, preview);
          await _waitFor(tester, find.byKey(previewHistogramChartKey));
          await shots.capture(6, find.text('DSC_2840.JPG'));
          await _tap(tester, find.byKey(photoPreviewDetailsButtonKey));
          await shots.capture(14, find.byKey(photoDetailsPanelKey));
          await _tap(tester, find.byKey(photoDetailsCloseKey));
          await _exercisePreview(tester, shots, output, mode, size);
          await _back(tester);
          expect(find.text('已选 2 个文件'), findsOneWidget);

          await _openFilters(tester);
          await shots.capture(7, find.byTooltip('关闭筛选'));
          await _tap(tester, find.byTooltip('关闭筛选'));
          await _tap(tester, find.text('导入'));
          await shots.capture(8, find.text('导入 2 个原始文件？'));
          await _tap(tester, find.byTooltip('取消'));
          expect(camera.downloads, 0);

          await _seedQueue(tester, runtime, camera);
          await _tap(tester, find.byTooltip('导入队列'));
          for (final job in runtime.queue.jobs) {
            await _waitFor(
              tester,
              find.descendant(
                of: find.byKey(Key('job-thumbnail-${job.id}')),
                matching: find.byWidgetPredicate(
                  (widget) => widget is RawImage && widget.image != null,
                ),
              ),
            );
          }
          await shots.capture(9, find.text('导入队列'));
          await shots.writeSingle(output, 'queue-$mode.png', 9);
          await _tap(tester, find.text(camera.files[0].name));
          await _waitFor(tester, find.text('点击查看大图'));
          await shots.capture(10, find.text('已通过'));
          await shots.writeSingle(output, 'detail-$mode.png', 10);
          await _tap(tester, find.byKey(const Key('detail-photo-expand')));
          await shots.capture(16, find.byKey(const Key('photo-viewer-image')));
          await shots.writeSingle(output, 'viewer-$mode.png', 16);
          await _back(tester);
          await _back(tester);
          await _tap(tester, find.text(camera.files[2].name));
          await shots.capture(11, find.text('最近错误'));
          await _back(tester);
          await _back(tester);
          await _back(tester);
          await _back(tester);

          await shots.capture(13, find.text('断开连接'));
          await _tap(tester, find.text('浏览图库'));
          await _waitFor(tester, find.textContaining('上次同步'));
          await tester.runAsync(() async {
            await runtime.pauseTransfers();
            await runtime.disconnect();
          });
          await shots.capture(12, find.text('缓存可能已过期，重连后自动同步'));
          await shots.writeSheets(output, mode, portrait: portrait);
        } finally {
          shots.dispose();
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.runAsync(runtime.close);
        }
      });
    }
  }
}

void _mockScannerPermission(WidgetTester tester) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    _scanner,
    (call) async => switch (call.method) {
      'state' => 0,
      'request' => false,
      _ => null,
    },
  );
  for (final channel in [_scannerEvents, _scannerOrientation]) {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
  }
  addTearDown(() {
    for (final channel in [_scanner, _scannerEvents, _scannerOrientation]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });
}

void _mockAppInfo(WidgetTester tester) {
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    _appInfo,
    (call) async =>
        call.method == 'version' ? '0.1.0' : throw MissingPluginException(),
  );
  addTearDown(() => messenger.setMockMethodCallHandler(_appInfo, null));
}

Future<void> _waitFor(WidgetTester tester, Finder target) async {
  for (var attempt = 0; attempt < 300; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (target.evaluate().isNotEmpty) return;
  }
  expect(target, findsWidgets);
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await _waitFor(tester, target);
  final hits = target.hitTestable().evaluate().toList();
  final visible = hits.isEmpty
      ? target.last
      : target.hitTestable().at(hits.length - 1);
  await tester.ensureVisible(visible);
  await tester.pump();
  await tester.tap(visible);
  await tester.pump();
  await _settle(tester);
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
  await tester.tap(button);
  await _settle(tester);
}

Future<void> _openFilters(WidgetTester tester) async {
  await _tap(tester, find.byTooltip('更多'));
  await _tap(tester, find.text('筛选与显示'));
}

Future<void> _settle(WidgetTester tester) async {
  for (var tick = 0; tick < 20; tick++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (tick >= 7 && !tester.binding.hasScheduledFrame) return;
  }
}

Future<void> _exercisePreview(
  WidgetTester tester,
  _Screenshots shots,
  String output,
  String mode,
  Size size,
) async {
  final canvas = find.byKey(photoPreviewCanvasSurfaceKey);
  final center = tester.getCenter(canvas);
  final photo = tester
      .widgetList<RawImage>(
        find.descendant(of: canvas, matching: find.byType(RawImage)),
      )
      .firstWhere((widget) => widget.image != null)
      .image!;
  final limit = photoPreviewZoomLimit(
    viewport: tester.getSize(canvas),
    imageWidth: photo.width,
    imageHeight: photo.height,
  );
  await tester.tapAt(center);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tapAt(center);
  await tester.pumpAndSettle();
  if (limit > 1.001) {
    expect(find.byTooltip('缩小查看'), findsOneWidget);
    await _tap(tester, find.byTooltip('缩小查看'));
  } else {
    expect(find.byTooltip('放大查看'), findsOneWidget);
  }
  final rotated = Size(size.height, size.width);
  tester.view.physicalSize = rotated;
  tester.platformDispatcher.textScaleFactorTestValue = 1.5;
  try {
    await shots.capture(15, find.text('DSC_2840.JPG'));
    final rotatedMode = mode.replaceFirst(
      size.height > size.width ? 'portrait' : 'landscape',
      size.height > size.width ? 'landscape' : 'portrait',
    );
    await shots.writeSingle(output, 'large-text-$rotatedMode.png', 15);
  } finally {
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    tester.view.physicalSize = size;
    await _settle(tester);
  }
}

Future<void> _seedQueue(
  WidgetTester tester,
  AppRuntime runtime,
  VisualCameraFactory camera,
) async {
  await tester.runAsync(() async {
    final target = runtime.importDestination('pictures');
    await runtime.queue.add(
      cameraId: camera.cameraId,
      thumbnailNamespace: runtime.thumbnailNamespace,
      files: [camera.files[0], camera.files[2]],
      target: target,
    );
    await runtime.queue.start();
    expect(runtime.queue.jobs.map((job) => job.state), [
      TransferState.completed,
      TransferState.failed,
    ]);
    await runtime.queue.add(
      cameraId: camera.cameraId,
      thumbnailNamespace: runtime.thumbnailNamespace,
      files: [camera.files[1], camera.files[4], camera.files[5]],
      target: runtime.importDestination('downloads'),
    );
  });
  await tester.pump();
}

class _Screenshots {
  _Screenshots(this.tester);

  final WidgetTester tester;
  final _frames = <int, ui.Image>{};

  Future<void> capture(int scene, Finder marker) async {
    await _waitFor(tester, marker);
    await _settle(tester);
    _applyFontFallback();
    await _settle(tester);
    expect(tester.takeException(), isNull, reason: 'scene $scene');
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(_surface),
    );
    _frames[scene] = (await tester.runAsync(
      () => boundary.toImage(pixelRatio: 1.5),
    ))!;
  }

  void _applyFontFallback() {
    final root = tester.renderObject<RenderObject>(find.byKey(_surface));
    void visit(RenderObject object) {
      if (object is RenderParagraph) {
        final patched = _withFallbackFamily(object.text);
        if (patched != null) object.text = patched;
      }
      object.visitChildren(visit);
    }

    visit(root);
  }

  Future<void> writeSheets(
    String output,
    String mode, {
    required bool portrait,
  }) async {
    final missing = [
      for (var scene = 1; scene <= 13; scene++)
        if (!_frames.containsKey(scene)) scene,
    ];
    expect(missing, isEmpty, reason: 'V4 scenes 1-13 must all be captured');
    await tester.runAsync(() async {
      for (final group in _groups.entries) {
        final cells = group.value.entries.toList();
        final columns = portrait ? 3 : 2;
        final frame = _frames[cells.first.key]!;
        const gutter = 16;
        const labelHeight = 44;
        final rows = (cells.length + columns - 1) ~/ columns;
        final width = columns * (frame.width + gutter) + gutter;
        final height = rows * (frame.height + labelHeight + gutter) + gutter;
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        canvas.drawColor(const Color(0xffe0e5eb), BlendMode.src);
        for (final (index, cell) in cells.indexed) {
          final left = (gutter + (index % columns) * (frame.width + gutter))
              .toDouble();
          final top =
              (gutter +
                      (index ~/ columns) *
                          (frame.height + labelHeight + gutter))
                  .toDouble();
          final label = TextPainter(
            text: TextSpan(
              text: '${cell.key.toString().padLeft(2, '0')}  ${cell.value}',
              style: const TextStyle(
                fontFamily: 'Roboto',
                color: Color(0xff162433),
                fontSize: 24,
              ),
            ),
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: frame.width.toDouble());
          label.paint(canvas, Offset(left + 4, top + 5));
          label.dispose();
          canvas.drawImage(
            _frames[cell.key]!,
            Offset(left, top + labelHeight),
            Paint(),
          );
        }
        final picture = recorder.endRecording();
        final sheet = await picture.toImage(width, height);
        picture.dispose();
        await _writePng(sheet, '$output/${group.key}-$mode.png');
        sheet.dispose();
      }
    });
  }

  Future<void> writeSingle(String output, String name, int scene) async {
    await tester.runAsync(() => _writePng(_frames[scene]!, '$output/$name'));
  }

  Future<void> _writePng(ui.Image image, String path) async {
    final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
    await File(path).writeAsBytes(png.buffer.asUint8List());
  }

  void dispose() {
    for (final frame in _frames.values) {
      frame.dispose();
    }
  }
}

InlineSpan? _withFallbackFamily(InlineSpan span) {
  if (span is WidgetSpan) return null;
  if (span is! TextSpan) return null;
  final style = span.style;
  final family = style?.fontFamily;
  final needsFamily = family == null || family.isEmpty;
  final children = span.children;
  List<InlineSpan>? patchedChildren;
  if (children != null) {
    for (var index = 0; index < children.length; index++) {
      final patched = _withFallbackFamily(children[index]);
      if (patched != null) {
        patchedChildren ??= List<InlineSpan>.of(children);
        patchedChildren[index] = patched;
      }
    }
  }
  if (!needsFamily && patchedChildren == null) return null;
  final nextStyle = needsFamily
      ? (style ?? const TextStyle()).copyWith(fontFamily: 'Roboto')
      : style;
  return TextSpan(
    text: span.text,
    children: patchedChildren ?? children,
    style: nextStyle,
    recognizer: span.recognizer,
    mouseCursor: span.mouseCursor,
    onEnter: span.onEnter,
    onExit: span.onExit,
    semanticsLabel: span.semanticsLabel,
    semanticsIdentifier: span.semanticsIdentifier,
    locale: span.locale,
    spellOut: span.spellOut,
  );
}
