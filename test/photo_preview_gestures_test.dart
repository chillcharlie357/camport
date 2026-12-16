import 'dart:async';
import 'dart:typed_data';

import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/ports/camera_preview_source.dart';
import 'package:camport/features/gallery/gallery_controller.dart';
import 'package:camport/features/gallery/photo_details_panel.dart';
import 'package:camport/features/gallery/photo_preview_filmstrip.dart';
import 'package:camport/features/gallery/photo_preview_gestures.dart';
import 'package:camport/features/gallery/photo_preview_layout.dart';
import 'package:camport/features/gallery/photo_preview_screen.dart';
import 'package:camport/features/gallery/preview_service.dart';
import 'package:camport/features/gallery/thumbnail_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'gallery_screen_test.dart' show openGallery;
import 'gallery_test.dart' show MemoryStore;

final Uint8List _thumbnailBytes = img.encodeJpg(
  img.Image(width: 512, height: 384),
);
final Uint8List _previewBytes = img.encodeJpg(
  img.Image(width: 800, height: 1700),
);

final class _GestureCamera implements CameraAdapter {
  _GestureCamera(this.files, {Uint8List? thumbnailBytes})
    : thumbnailBytes = thumbnailBytes ?? _thumbnailBytes;

  final List<CameraFile> files;
  final Uint8List thumbnailBytes;
  final missingThumbnails = <String>{};
  int originalRequests = 0;

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: files);

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async =>
      missingThumbnails.contains(fileId) ? null : thumbnailBytes;

  @override
  Stream<TransferProgress> downloadOriginal(
    String fileId,
    String destinationPath,
  ) {
    originalRequests++;
    throw StateError('Preview gestures must never request originals');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _PreviewGestureCamera extends _GestureCamera
    implements CameraPreviewSource {
  _PreviewGestureCamera(super.files, {required this.previewBytes});

  final Uint8List previewBytes;

  @override
  PreviewDevice previewDevice(CameraFile file) => (
    model: 'Test Camera',
    firmware: '1.0',
    mode: 'still',
    format: file.format,
  );

  @override
  List<PreviewMethod> verifiedPreviewMethods(PreviewDevice device) => const [
    PreviewMethod.cameraJpeg,
  ];

  @override
  Future<Uint8List?> requestPreview(
    CameraFile file,
    PreviewMethod method, {
    required int maxEdge,
    required int maxBytes,
  }) async => previewBytes;
}

CameraFile _photo(String id, String name, DateTime capturedAt) => CameraFile(
  id: id,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: 1024 * 1024,
  capturedAt: capturedAt,
  directory: 'DCIM/100MSDCF',
  thumbnailKey: '$id-v1',
);

List<CameraFile> _photos(int count) => [
  for (var index = 0; index < count; index++)
    _photo('$index', 'SHOT_$index.JPG', DateTime(2026, 12, 15, 12, -index)),
];

final class _GestureHarness {
  _GestureHarness(
    this.controller,
    this.thumbnails,
    this.camera,
    this.previews,
    this.previewBytes,
  );

  final GalleryController controller;
  final ThumbnailRepository thumbnails;
  final _GestureCamera camera;
  final PreviewService previews;
  final Uint8List previewBytes;

  PreviewImage preview(CameraFile file) => PreviewImage.fromEncoded(
    bytes: previewBytes,
    source: file.format == CameraFileFormat.raw
        ? PreviewOrigin.embedded
        : PreviewOrigin.cameraJpeg,
    version: previews.versionFor(file),
  );
}

Future<_GestureHarness> _createHarness(
  WidgetTester tester,
  List<CameraFile> files, {
  Uint8List? thumbnailBytes,
  Uint8List? previewBytes,
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final preferences = GalleryPreferences(store: MemoryStore());
  addTearDown(preferences.dispose);
  await preferences.ready;
  preferences.setMergeRawJpeg(true);
  final camera = _GestureCamera(
    files,
    thumbnailBytes: thumbnailBytes ?? _thumbnailBytes,
  );
  addTearDown(() => expect(camera.originalRequests, 0));
  final controller = GalleryController(
    adapter: camera,
    preferences: preferences,
    initialFiles: files,
    autoLoad: false,
  );
  addTearDown(controller.dispose);
  final thumbnails = ThumbnailRepository(
    adapter: camera,
    namespace: 'photo-preview-gestures',
  );
  addTearDown(thumbnails.dispose);
  final previews = PreviewService(
    thumbnails: thumbnails,
    pairedRawFor: controller.pairedRawFor,
  );
  addTearDown(previews.dispose);
  return _GestureHarness(
    controller,
    thumbnails,
    camera,
    previews,
    previewBytes ?? _previewBytes,
  );
}

Future<void> _showPreview(
  WidgetTester tester,
  _GestureHarness harness, {
  Brightness brightness = Brightness.light,
  Size size = const Size(390, 844),
  Future<PreviewImage?> Function(CameraFile)? loader,
}) async {
  tester.view.physicalSize = size;
  await tester.pumpWidget(
    MaterialApp(
      theme: brightness == Brightness.dark
          ? ThemeData.dark()
          : ThemeData.light(),
      home: _previewScreen(harness, loader: loader),
    ),
  );
  await tester.pumpAndSettle();
}

PhotoPreviewScreen _previewScreen(
  _GestureHarness harness, {
  Future<PreviewImage?> Function(CameraFile)? loader,
}) => PhotoPreviewScreen(
  entry: harness.controller.visibleEntries.first,
  controller: harness.controller,
  thumbnails: harness.thumbnails,
  previews: harness.previews,
  loadCurrentPreview: loader ?? (file) async => harness.preview(file),
  computeHistogram: (_) async => null,
  isDemo: false,
);

final _canvas = find.byKey(photoPreviewCanvasSurfaceKey);
final _strip = find.byKey(photoPreviewFilmstripKey);
final _details = find.byKey(photoDetailsPanelKey);

Finder _image(String name, [String source = '压缩预览']) =>
    find.bySemanticsLabel('$name $source');

Animation<double> _routeAnimation(WidgetTester tester) => ModalRoute.of(
  tester.element(find.byType(PhotoPreviewScreen, skipOffstage: false)),
)!.animation!;

Future<void> _singleTap(WidgetTester tester, Offset position) async {
  await tester.tapAt(position);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pumpAndSettle();
}

Future<void> _doubleTap(WidgetTester tester, Offset position) async {
  await tester.tapAt(position);
  await tester.pump(const Duration(milliseconds: 60));
  await tester.tapAt(position);
  await tester.pump();
}

Future<void> _swipe(WidgetTester tester, Offset delta) async {
  await tester.timedDragFrom(
    tester.getCenter(_canvas),
    delta,
    const Duration(milliseconds: 420),
  );
  await tester.pumpAndSettle();
}

Future<TestGesture> _beginDownDrag(WidgetTester tester) async {
  final finger = await tester.startGesture(tester.getCenter(_canvas));
  await finger.moveBy(const Offset(0, 24));
  await tester.pump(const Duration(milliseconds: 20));
  await finger.moveBy(const Offset(0, 28));
  await tester.pump(const Duration(milliseconds: 20));
  return finger;
}

Future<void> _decodeImages(WidgetTester tester, Finder images) async {
  final elements = images.evaluate().toList();
  expect(elements, isNotEmpty);
  await tester.runAsync(() async {
    for (final element in elements) {
      await precacheImage((element.widget as Image).image, element);
    }
  });
  await tester.pump();
}

Future<void> _waitForFinder(WidgetTester tester, Finder finder) async {
  for (var attempt = 0; attempt < 200 && finder.evaluate().isEmpty; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  expect(finder, findsOneWidget);
}

void main() {
  testWidgets('single tap toggles preview chrome and restores it', (
    tester,
  ) async {
    final file = _photo('a', 'A.JPG', DateTime(2026, 12, 15, 12));
    final harness = await _createHarness(tester, [file]);
    await _showPreview(tester, harness);
    final canvas = find.byKey(photoPreviewCanvasSurfaceKey);
    final initialCanvas = tester.getRect(canvas);

    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byKey(photoPreviewInfoPanelKey), findsOneWidget);
    expect(find.byTooltip('放大查看'), findsOneWidget);

    await _singleTap(tester, tester.getCenter(canvas));

    expect(find.byType(AppBar), findsNothing);
    expect(find.byKey(photoPreviewInfoPanelKey), findsNothing);
    expect(find.byTooltip('放大查看'), findsNothing);
    expect(tester.getRect(canvas), isNot(initialCanvas));

    await _singleTap(tester, tester.getCenter(canvas));

    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byKey(photoPreviewInfoPanelKey), findsOneWidget);
    expect(find.byTooltip('放大查看'), findsOneWidget);
    expect(tester.getRect(canvas), initialCanvas);
    expect(harness.camera.originalRequests, 0);
  });

  for (final brightness in Brightness.values) {
    for (final size in [const Size(390, 844), const Size(844, 390)]) {
      final landscape = size.width > size.height;
      testWidgets(
        '${brightness.name} ${landscape ? 'landscape' : 'portrait'} keeps '
        'the photo and layout through immersion and details',
        (tester) async {
          final files = _photos(2);
          final harness = await _createHarness(tester, files);
          await _showPreview(
            tester,
            harness,
            brightness: brightness,
            size: size,
          );

          final panel = find.byKey(photoPreviewInfoPanelKey);
          final canvas = tester.getRect(_canvas);
          final info = tester.getRect(panel);
          expect(
            tester.widget<ColoredBox>(_canvas).color,
            photoPreviewCanvasColor,
          );
          expect(
            landscape ? info.left : info.top,
            greaterThanOrEqualTo(landscape ? canvas.right : canvas.bottom),
          );
          await _swipe(tester, const Offset(-280, 0));
          expect(_image(files.last.name), findsOneWidget);

          await _singleTap(tester, tester.getCenter(_canvas));
          expect(panel, findsNothing);
          expect(_strip.hitTestable(), findsNothing);
          final immersive = tester.getSize(_canvas);
          expect(
            immersive.width * immersive.height,
            greaterThan(canvas.width * canvas.height),
          );
          expect(_image(files.last.name), findsOneWidget);
          await _swipe(tester, const Offset(0, -110));
          expect(_details, findsOneWidget);
          await tester.tap(find.byKey(photoDetailsCloseKey));
          await tester.pumpAndSettle();
          expect(panel, findsNothing);
          await _singleTap(tester, tester.getCenter(_canvas));
          expect(tester.getRect(panel), info);
          expect(find.text('2 / 2'), findsOneWidget);
        },
      );
    }
  }

  testWidgets('double tap animates around the touched point and resets', (
    tester,
  ) async {
    final harness = await _createHarness(tester, _photos(1));
    await _showPreview(tester, harness);
    final image = _image('SHOT_0.JPG');
    final fit = tester.getRect(image);
    final focal = fit.topLeft + Offset(fit.width * .28, fit.height * .39);

    await _doubleTap(tester, focal);
    await tester.pump(const Duration(milliseconds: 70));
    expect(
      tester.getRect(image).width,
      allOf(greaterThan(fit.width), lessThan(fit.width * 2)),
    );
    await tester.pumpAndSettle();

    final zoomed = tester.getRect(image);
    expect(zoomed.width, closeTo(fit.width * 2, .01));
    final samePoint = zoomed.topLeft + (focal - fit.topLeft) * 2;
    expect((samePoint - focal).distance, lessThan(.01));
    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byTooltip('缩小查看'), findsOneWidget);

    await _doubleTap(tester, focal);
    await tester.pumpAndSettle();
    expect(tester.getRect(image), fit);
    expect(find.byTooltip('放大查看'), findsOneWidget);
  });

  testWidgets('two-finger zoom and pan keep the route and page locked', (
    tester,
  ) async {
    final camera = _PreviewGestureCamera(
      _photos(3),
      previewBytes: _previewBytes,
    );
    await openGallery(tester, adapter: camera, cameraName: '相机');
    await tester.tap(find.byKey(const ValueKey('preview-0')));
    await tester.pumpAndSettle();
    await _waitForFinder(tester, _image('SHOT_0.JPG', '压缩预览'));
    final photo = _image('SHOT_0.JPG', '压缩预览');
    final fit = tester.getRect(photo);
    final center = tester.getCenter(_canvas);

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
    final zoomed = tester.getRect(photo);
    expect(zoomed.width, greaterThan(fit.width));

    await _swipe(tester, const Offset(-220, 0));
    expect(tester.getCenter(photo).dx, lessThan(zoomed.center.dx));
    await _swipe(tester, const Offset(0, 150));
    expect(tester.getCenter(photo).dy, greaterThan(zoomed.center.dy));
    expect(find.text('1 / 3'), findsOneWidget);
    expect(_details, findsNothing);

    await _doubleTap(tester, center);
    await tester.pumpAndSettle();
    expect(tester.getRect(photo), fit);
    await _swipe(tester, const Offset(-260, 0));
    expect(find.text('2 / 3'), findsOneWidget);
    expect(camera.originalRequests, 0);
  });

  testWidgets('fit paging stops at both ends and recovers from reversal', (
    tester,
  ) async {
    final harness = await _createHarness(tester, _photos(3));
    await _showPreview(tester, harness);
    await _swipe(tester, const Offset(260, 0));
    expect(find.text('1 / 3'), findsOneWidget);
    await _swipe(tester, const Offset(-260, 0));
    expect(find.text('2 / 3'), findsOneWidget);

    final finger = await tester.startGesture(tester.getCenter(_canvas));
    for (final distance in [-30.0, -100.0, 60.0, 70.0]) {
      await finger.moveBy(Offset(distance, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 150));
    await finger.up();
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    expect(_image('SHOT_1.JPG'), findsOneWidget);
    expect(_details, findsNothing);

    await _swipe(tester, const Offset(-260, 0));
    expect(find.text('3 / 3'), findsOneWidget);
    await _swipe(tester, const Offset(-260, 0));
    expect(find.text('3 / 3'), findsOneWidget);
    await _swipe(tester, const Offset(260, 0));
    expect(find.text('2 / 3'), findsOneWidget);
  });

  testWidgets('cancelled and reversed vertical drags spring back', (
    tester,
  ) async {
    final harness = await _createHarness(tester, _photos(1));
    await _showPreview(tester, harness);
    final image = _image('SHOT_0.JPG');
    final resting = tester.getRect(image);
    final cancelled = await _beginDownDrag(tester);
    await cancelled.moveBy(const Offset(0, 80));
    await tester.pump();
    final displaced = tester.getRect(image).top;
    expect(displaced, greaterThan(resting.top + 72));
    await cancelled.cancel();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      tester.getRect(image).top,
      allOf(greaterThan(resting.top), lessThan(displaced)),
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(image).top, closeTo(resting.top, .02));

    final reversed = await _beginDownDrag(tester);
    await reversed.moveBy(const Offset(0, 86));
    await tester.pump(const Duration(milliseconds: 16));
    await reversed.moveBy(const Offset(0, -108));
    await tester.pump(const Duration(milliseconds: 16));
    await reversed.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(image).top, closeTo(resting.top, .02));
    expect(_details, findsNothing);
  });

  testWidgets(
    'filmstrip scroll survives chrome toggling and up opens details',
    (tester) async {
      final harness = await _createHarness(tester, _photos(18));
      harness.controller.setFilmstripSize(FilmstripSize.large);
      await _showPreview(tester, harness);
      final first = find.byKey(photoPreviewFilmstripTileKey('0'));
      final initialLeft = tester.getTopLeft(first).dx;

      await tester.timedDrag(
        _strip,
        const Offset(-54, 0),
        const Duration(milliseconds: 420),
      );
      await tester.pumpAndSettle();
      final scrolledLeft = tester.getTopLeft(first).dx;
      expect(scrolledLeft, lessThan(initialLeft - 20));
      expect(find.text('1 / 18'), findsOneWidget);
      expect(_details, findsNothing);

      await _singleTap(tester, tester.getCenter(_canvas));
      expect(_strip.hitTestable(), findsNothing);
      await _singleTap(tester, tester.getCenter(_canvas));
      expect(tester.getTopLeft(first).dx, scrolledLeft);
      expect(
        tester.getSize(first),
        photoPreviewFilmstripTileSize(FilmstripSize.large, landscape: false),
      );

      await _swipe(tester, const Offset(0, -110));
      expect(_details, findsOneWidget);
      await tester.tap(find.byKey(photoDetailsCloseKey));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(first).dx, scrolledLeft);
      harness.controller.setFilmstripVisible(false);
      await tester.pumpAndSettle();
      await _singleTap(tester, tester.getCenter(_canvas));
      await _singleTap(tester, tester.getCenter(_canvas));
      expect(_strip, findsNothing);
    },
  );

  for (final missingThumb in [false, true]) {
    testWidgets('gallery route fades in and swipes back with '
        '${missingThumb ? 'an unavailable thumbnail' : 'a thumbnail'}', (
      tester,
    ) async {
      final file = _photos(1).single;
      final camera = _GestureCamera([file]);
      if (missingThumb) camera.missingThumbnails.add(file.id);
      await openGallery(tester, adapter: camera, cameraName: '相机');
      final tile = find.byKey(const ValueKey('preview-0'));
      expect(tile.hitTestable(), findsOneWidget);
      final galleryHero = find.descendant(
        of: tile,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Hero && widget.tag == photoPreviewHeroTag(file.id),
        ),
      );
      expect(galleryHero, missingThumb ? findsNothing : findsOneWidget);

      await tester.tap(tile);
      await tester.pump();
      final animation = _routeAnimation(tester);
      await tester.pump(const Duration(milliseconds: 90));
      expect(animation.value, allOf(greaterThan(0), lessThan(1)));
      await tester.pumpAndSettle();
      final previewHeroMode = tester.widget<HeroMode>(
        find
            .ancestor(of: find.byType(Hero), matching: find.byType(HeroMode))
            .first,
      );
      expect(previewHeroMode.enabled, !missingThumb);
      if (missingThumb) {
        expect(find.text('暂无缩略图'), findsOneWidget);
      } else {
        expect(_image(file.name, '缩略图'), findsOneWidget);
      }

      await tester.timedDrag(
        _canvas,
        const Offset(0, 140),
        const Duration(milliseconds: 420),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(animation.value, allOf(greaterThan(0), lessThan(1)));
      await tester.pumpAndSettle();
      expect(_canvas, findsNothing);
      expect(tile.hitTestable(), findsOneWidget);
      expect(camera.originalRequests, 0);
    });
  }

  testWidgets('dismissal fades back to a photo outside the gallery viewport', (
    tester,
  ) async {
    final camera = _GestureCamera(_photos(24));
    await openGallery(tester, adapter: camera, cameraName: '相机');
    final target = find.byKey(const ValueKey('preview-20'));
    expect(target.hitTestable(), findsNothing);
    await tester.tap(find.byKey(const ValueKey('preview-0')));
    await tester.pumpAndSettle();
    for (var page = 0; page < 20; page++) {
      await _swipe(tester, const Offset(-260, 0));
    }
    expect(_image('SHOT_20.JPG', '缩略图'), findsOneWidget);
    final previewHeroMode = tester.widget<HeroMode>(
      find
          .ancestor(of: find.byType(Hero), matching: find.byType(HeroMode))
          .first,
    );
    expect(previewHeroMode.enabled, isFalse);

    await tester.fling(_canvas, const Offset(0, 66), 1400);
    await tester.pumpAndSettle();
    expect(_canvas, findsNothing);
    expect(target.hitTestable(), findsOneWidget);
    expect(camera.originalRequests, 0);
  });

  testWidgets('format switching and the decoded preview crossfade', (
    tester,
  ) async {
    final time = DateTime(2026, 12, 15, 12);
    final jpeg = _photo('jpg', 'PAIR.JPG', time);
    final raw = _photo('raw', 'PAIR.ARW', time);
    final harness = await _createHarness(tester, [jpeg, raw]);
    final rawPreview = Completer<PreviewImage?>();
    await harness.thumbnails.loadForPreview(raw);
    await _showPreview(
      tester,
      harness,
      loader: (file) async =>
          file == raw ? rawPreview.future : harness.preview(jpeg),
    );
    final outgoing = find.byKey(const ValueKey('compressed-preview-image'));
    await _decodeImages(tester, outgoing);

    final rawTab = find.byKey(photoPreviewFormatTabKey('raw'));
    await tester.ensureVisible(rawTab);
    await tester.tap(rawTab);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final outgoingFade = tester.widget<FadeTransition>(
      find.ancestor(of: outgoing, matching: find.byType(FadeTransition)).first,
    );
    expect(outgoingFade.opacity.value, allOf(greaterThan(0), lessThan(1)));
    await tester.pumpAndSettle();
    expect(_image(jpeg.name), findsNothing);
    expect(_image(raw.name, '缩略图'), findsOneWidget);

    rawPreview.complete(harness.preview(raw));
    await tester.pump();
    await tester.pump();
    await _decodeImages(
      tester,
      find.byKey(const ValueKey('raw-preview-image')),
    );
    await tester.pump(const Duration(milliseconds: 60));
    final fade = find.byType(PhotoPreviewFrameFade);
    final layers = tester.widgetList<Opacity>(
      find.descendant(of: fade, matching: find.byType(Opacity)),
    );
    expect(
      layers.map((layer) => layer.opacity),
      everyElement(allOf(greaterThan(0), lessThan(1))),
    );
    expect(layers, hasLength(2));
    await tester.pumpAndSettle();
    expect(_image(raw.name, '内嵌预览'), findsOneWidget);
    expect(find.text('内嵌预览 · 非原片'), findsOneWidget);
  });

  testWidgets('reduced motion skips route, zoom, page and spring animations', (
    tester,
  ) async {
    final dispatcher = tester.binding.platformDispatcher;
    dispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
      disableAnimations: true,
    );
    addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
    final camera = _PreviewGestureCamera(
      _photos(2),
      previewBytes: _previewBytes,
    );
    await openGallery(tester, adapter: camera, cameraName: '相机');
    final tile = find.byKey(const ValueKey('preview-0'));
    await tester.tap(tile);
    await tester.pump();
    expect(_routeAnimation(tester).value, 1);
    expect(find.byType(Hero), findsNothing);

    await _waitForFinder(tester, _image('SHOT_0.JPG', '压缩预览'));
    final image = _image('SHOT_0.JPG', '压缩预览');
    final fit = tester.getRect(image);
    await _doubleTap(tester, fit.center);
    expect(tester.getRect(image).width, closeTo(fit.width * 2, .01));
    await _doubleTap(tester, fit.center);
    expect(tester.getRect(image), fit);
    final finger = await _beginDownDrag(tester);
    expect(tester.getRect(image).top, greaterThan(fit.top));
    await finger.cancel();
    await tester.pump();
    expect(tester.getRect(image), fit);

    await tester.tap(find.byTooltip('下一张'));
    await tester.pump();
    expect(find.text('2 / 2'), findsOneWidget);
    await tester.fling(_canvas, const Offset(0, 110), 1000);
    await tester.pump();
    expect(_canvas, findsNothing);
    expect(camera.originalRequests, 0);
  });

  testWidgets(
    'reduced motion shows upgraded frames and format changes at once',
    (tester) async {
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(dispatcher.clearAccessibilityFeaturesTestValue);
      final time = DateTime(2026, 12, 15, 12);
      final jpeg = _photo('jpg', 'PAIR.JPG', time);
      final raw = _photo('raw', 'PAIR.ARW', time);
      final harness = await _createHarness(tester, [jpeg, raw]);
      final pending = Completer<PreviewImage?>();
      await harness.thumbnails.loadForPreview(raw);
      await _showPreview(
        tester,
        harness,
        loader: (file) async =>
            file == raw ? pending.future : harness.preview(jpeg),
      );
      final rawTab = find.byKey(photoPreviewFormatTabKey('raw'));
      await tester.ensureVisible(rawTab);
      await tester.tap(rawTab);
      await tester.pump();
      expect(_image(jpeg.name), findsNothing);
      expect(_image(raw.name, '缩略图'), findsOneWidget);
      pending.complete(harness.preview(raw));
      await tester.pump();
      await _decodeImages(
        tester,
        find.byKey(const ValueKey('raw-preview-image')),
      );
      expect(_image(raw.name, '内嵌预览'), findsOneWidget);
      final frame = find.byType(PhotoPreviewFrameFade);
      expect(
        find.descendant(of: frame, matching: find.byType(Opacity)),
        findsNothing,
      );
    },
  );

  testWidgets(
    'rotating a zoomed photo ignores the previous page’s late frame',
    (tester) async {
      final files = _photos(2);
      final harness = await _createHarness(tester, files);
      final latePreview = Completer<PreviewImage?>();
      await harness.thumbnails.loadForPreview(files.first);
      await _showPreview(
        tester,
        harness,
        loader: (file) async =>
            file == files.first ? latePreview.future : harness.preview(file),
      );
      await _swipe(tester, const Offset(-260, 0));
      final current = _image(files.last.name);
      await _doubleTap(tester, tester.getCenter(_canvas));
      await tester.pumpAndSettle();
      await _swipe(tester, const Offset(0, -125));

      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      final zoomed = tester.getRect(current);
      expect(zoomed.width, closeTo(tester.getSize(_canvas).width * 2, .01));
      expect(zoomed.contains(tester.getCenter(_canvas)), isTrue);
      latePreview.complete(harness.preview(files.first));
      await tester.pumpAndSettle();
      expect(tester.getRect(current), zoomed);
      expect(_image(files.first.name).hitTestable(), findsNothing);
      expect(find.text('2 / 2'), findsOneWidget);
      expect(_details, findsNothing);

      await _doubleTap(tester, tester.getCenter(_canvas));
      await tester.pumpAndSettle();
      expect(tester.getRect(current), tester.getRect(_canvas));
      await _swipe(tester, const Offset(300, 0));
      expect(find.text('1 / 2'), findsOneWidget);
    },
  );

  testWidgets(
    'low-resolution previews cap double tap and zoom controls at fit scale',
    (tester) async {
      final small = img.encodeJpg(img.Image(width: 160, height: 120));
      final harness = await _createHarness(
        tester,
        _photos(1),
        thumbnailBytes: small,
        previewBytes: small,
      );
      await _showPreview(tester, harness);
      final image = _image('SHOT_0.JPG');
      final fit = tester.getRect(image);
      expect(find.byTooltip('放大查看'), findsOneWidget);

      await _doubleTap(tester, fit.center);
      await tester.pumpAndSettle();
      expect(tester.getRect(image), fit);
      expect(find.byTooltip('放大查看'), findsOneWidget);

      await tester.tap(find.byTooltip('放大查看'));
      await tester.pumpAndSettle();
      expect(tester.getRect(image), fit);
      expect(find.byTooltip('放大查看'), findsOneWidget);
      expect(harness.camera.originalRequests, 0);
    },
  );

  test('zoom limit follows decoded pixels and caps at the fixed maximum', () {
    const viewport = Size(390, 844);
    expect(
      photoPreviewZoomLimit(
        viewport: viewport,
        imageWidth: 160,
        imageHeight: 120,
      ),
      1.0,
    );
    expect(
      photoPreviewDoubleTapScale(
        viewport: viewport,
        imageWidth: 160,
        imageHeight: 120,
      ),
      1.0,
    );
    expect(
      photoPreviewZoomLimit(
        viewport: viewport,
        imageWidth: 800,
        imageHeight: 1700,
      ),
      closeTo(800 / 390, 0.001),
    );
    expect(
      photoPreviewDoubleTapScale(
        viewport: viewport,
        imageWidth: 800,
        imageHeight: 1700,
      ),
      2.0,
    );
    expect(
      photoPreviewZoomLimit(
        viewport: viewport,
        imageWidth: 4000,
        imageHeight: 3000,
      ),
      photoPreviewMaxZoom,
    );
    expect(
      photoPreviewDoubleTapScale(
        viewport: viewport,
        imageWidth: 585,
        imageHeight: 900,
      ),
      closeTo(1.5, 0.001),
    );
    final zoomed = photoPreviewZoomMatrix(
      focalPoint: viewport.center(Offset.zero),
      viewport: viewport,
      scale: 2,
      maxScale: 1.5,
    );
    expect(zoomed.getMaxScaleOnAxis(), closeTo(1.5, 0.001));
    final clamped = photoPreviewClampMatrix(
      Matrix4.diagonal3Values(3, 3, 1),
      viewport,
      maxScale: 1.5,
    );
    expect(clamped.getMaxScaleOnAxis(), closeTo(1.5, 0.001));
  });
}
