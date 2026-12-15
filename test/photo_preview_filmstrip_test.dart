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
import 'package:camport/features/gallery/preview_import_result.dart';
import 'package:camport/features/gallery/preview_service.dart';
import 'package:camport/features/gallery/thumbnail_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'gallery_test.dart' show MemoryStore;

final Uint8List _thumbnailBytes = img.encodeJpg(
  img.Image(width: 32, height: 24),
);
final Uint8List _previewBytes = img.encodeJpg(
  img.Image(width: 120, height: 80),
);

final class _FilmstripCamera implements CameraAdapter {
  _FilmstripCamera(this.files);

  final List<CameraFile> files;
  int originalRequests = 0;
  final requests = <String>[];
  bool thumbnailAvailable = true;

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
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _ActivityNotifier extends ChangeNotifier {
  void ping() => notifyListeners();
}

CameraFile _file(
  String id,
  String name, {
  DateTime? capturedAt,
  int megabytes = 1,
  String? directory,
  String? thumbnailKey,
}) => CameraFile(
  id: id,
  name: name,
  extension: name.split('.').last,
  format: CameraFileFormat.fromFileName(name),
  byteLength: megabytes * 1024 * 1024,
  capturedAt: capturedAt,
  directory: directory,
  thumbnailKey: thumbnailKey ?? '$id-v1',
);

TransferJob _jobFor(
  CameraFile file, {
  String cameraId = 'cam',
  TransferState state = TransferState.completed,
  PublishState publishState = PublishState.published,
  PublicationStatus? verification,
}) => TransferJob(
  id: 'job-${file.id}',
  cameraId: cameraId,
  cameraFileId: file.id,
  sourceVersion: file.thumbnailKey,
  sourceName: file.name,
  sourceDirectory: file.directory,
  sourceCapturedAt: file.capturedAt?.toUtc(),
  destinationPath: '/saved/${file.name}',
  state: state,
  publishState: publishState,
  verification: verification,
  bytesTransferred: file.byteLength,
  totalBytes: file.byteLength,
  attemptCount: 1,
);

final class _Harness {
  _Harness(this.preferences, this.controller, this.thumbnails, this.adapter);

  final GalleryPreferences preferences;
  final GalleryController controller;
  final ThumbnailRepository thumbnails;
  final _FilmstripCamera adapter;
}

Future<_Harness> _createHarness(
  WidgetTester tester,
  List<CameraFile> files, {
  MemoryStore? store,
  GalleryPreferences? preferences,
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
  final adapter = _FilmstripCamera(files);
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
    namespace: 'filmstrip-test',
  );
  addTearDown(thumbnails.dispose);
  return _Harness(prefs, controller, thumbnails, adapter);
}

Future<void> _showPreview(
  WidgetTester tester,
  _Harness harness, {
  int entryIndex = 0,
  Brightness brightness = Brightness.light,
  Size size = const Size(390, 844),
  Iterable<TransferJob> Function()? importedJobs,
  Listenable? activity,
  Future<PreviewImportResult> Function(List<CameraFile>)? onImport,
  Future<PreviewImage?> Function(CameraFile)? loader,
}) async {
  tester.view.physicalSize = size;
  final theme = brightness == Brightness.dark
      ? ThemeData.dark()
      : ThemeData.light();
  final service = PreviewService(
    thumbnails: harness.thumbnails,
    pairedRawFor: harness.controller.pairedRawFor,
    cameraId: harness.controller.cameraId,
  );
  addTearDown(service.dispose);
  Future<PreviewImage?> defaultLoader(CameraFile file) async =>
      PreviewImage.fromEncoded(
        bytes: _previewBytes,
        source: PreviewOrigin.cameraJpeg,
        version: service.versionFor(file),
      );
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: PhotoPreviewScreen(
        entry: harness.controller.visibleEntries[entryIndex],
        controller: harness.controller,
        thumbnails: harness.thumbnails,
        previews: service,
        loadCurrentPreview: loader ?? defaultLoader,
        importedJobs: importedJobs,
        activity: activity,
        isDemo: false,
        onImport: onImport,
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

List<String> _tileIds(WidgetTester tester) => tester
    .widget<PhotoPreviewFilmstrip>(find.byType(PhotoPreviewFilmstrip))
    .entries
    .map((entry) => entry.members.first.id)
    .toList();

void main() {
  testWidgets('filmstrip is visible by default at medium size', (tester) async {
    final files = [
      _file('a', 'A.JPG', capturedAt: DateTime(2026, 11, 12, 10)),
      _file('b', 'B.JPG', capturedAt: DateTime(2026, 11, 12, 11)),
      _file('c', 'C.JPG', capturedAt: DateTime(2026, 11, 12, 12)),
    ];
    final harness = await _createHarness(tester, files, merge: false);
    await _showPreview(tester, harness);

    expect(find.byKey(photoPreviewFilmstripKey), findsOneWidget);
    final strip = tester.widget<PhotoPreviewFilmstrip>(
      find.byType(PhotoPreviewFilmstrip),
    );
    expect(strip.size, FilmstripSize.medium);
    expect(strip.entries, hasLength(3));
    final tile = find.byKey(photoPreviewFilmstripTileKey('c'));
    expect(tile, findsOneWidget);
    final tileSize = tester.getSize(tile);
    final expected = photoPreviewFilmstripTileSize(
      FilmstripSize.medium,
      landscape: false,
    );
    expect(tileSize.width, closeTo(expected.width, 0.01));
    expect(tileSize.height, closeTo(expected.height, 0.01));
    expect(find.byKey(photoPreviewFilmstripCurrentKey('c')), findsOneWidget);
    expect(find.byKey(photoPreviewFilmstripCurrentKey('b')), findsNothing);
    expect(find.byKey(photoPreviewFilmstripSelectedKey('c')), findsNothing);
    expect(find.byKey(photoPreviewFilmstripSavedKey('c')), findsNothing);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets('semantic tap on a filmstrip tile jumps to that photo', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final files = [
      _file('a', 'A.JPG', capturedAt: DateTime(2026, 11, 12, 10)),
      _file('b', 'B.JPG', capturedAt: DateTime(2026, 11, 12, 11)),
      _file('c', 'C.JPG', capturedAt: DateTime(2026, 11, 12, 12)),
    ];
    final harness = await _createHarness(tester, files, merge: false);
    await _showPreview(tester, harness);
    expect(find.text('C.JPG'), findsOneWidget);

    final tile = find.semantics.byLabel('胶片带第 2 张 B.JPG');
    expect(tile, findsOne);
    tester.semantics.tap(tile);
    await tester.pumpAndSettle();

    expect(find.text('B.JPG'), findsOneWidget);
    expect(find.byKey(photoPreviewFilmstripCurrentKey('b')), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('can hide and choose sizes; preference survives restart', (
    tester,
  ) async {
    final store = MemoryStore();
    final files = [
      _file('a', 'A.JPG', capturedAt: DateTime(2026, 11, 12, 10)),
      _file('b', 'B.JPG', capturedAt: DateTime(2026, 11, 12, 11)),
      _file('c', 'C.JPG', capturedAt: DateTime(2026, 11, 12, 12)),
    ];
    var harness = await _createHarness(
      tester,
      files,
      store: store,
      merge: false,
    );
    await _showPreview(tester, harness);

    await _openDisplaySheet(tester);
    await tester.tap(find.byKey(const ValueKey('filmstrip-visible-switch')));
    await tester.pumpAndSettle();
    expect(harness.preferences.filmstripVisible, isFalse);
    await _closeDisplaySheet(tester);
    expect(find.byKey(photoPreviewFilmstripKey), findsNothing);

    await _openDisplaySheet(tester);
    await tester.tap(find.byKey(const ValueKey('filmstrip-visible-switch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('filmstrip-size-small')));
    await tester.pumpAndSettle();
    await _closeDisplaySheet(tester);
    final small = photoPreviewFilmstripTileSize(
      FilmstripSize.small,
      landscape: false,
    );
    expect(
      tester.getSize(find.byKey(photoPreviewFilmstripTileKey('c'))).width,
      closeTo(small.width, 0.01),
    );
    await harness.preferences.flush();

    await tester.pumpWidget(const SizedBox());
    final restored = GalleryPreferences(store: store);
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.filmstripVisible, isTrue);
    expect(restored.filmstripSize, FilmstripSize.small);
    harness = await _createHarness(
      tester,
      files,
      preferences: restored,
      merge: false,
    );
    await _showPreview(tester, harness);
    expect(
      tester
          .widget<PhotoPreviewFilmstrip>(find.byType(PhotoPreviewFilmstrip))
          .size,
      FilmstripSize.small,
    );
    expect(
      tester.getSize(find.byKey(photoPreviewFilmstripTileKey('c'))).width,
      closeTo(small.width, 0.01),
    );

    await _openDisplaySheet(tester);
    await tester.tap(find.byKey(const ValueKey('filmstrip-size-large')));
    await tester.pumpAndSettle();
    await _closeDisplaySheet(tester);
    final large = photoPreviewFilmstripTileSize(
      FilmstripSize.large,
      landscape: false,
    );
    final largeTile = tester.getSize(
      find.byKey(photoPreviewFilmstripTileKey('c')),
    );
    expect(largeTile.width, closeTo(large.width, 0.01));
    expect(largeTile.height, closeTo(large.height, 0.01));
    expect(largeTile.width, greaterThan(small.width));

    await _openDisplaySheet(tester);
    await tester.tap(find.byKey(const ValueKey('filmstrip-visible-switch')));
    await tester.pumpAndSettle();
    await _closeDisplaySheet(tester);
    expect(find.byKey(photoPreviewFilmstripKey), findsNothing);
    await restored.flush();

    final third = GalleryPreferences(store: store);
    addTearDown(third.dispose);
    await third.ready;
    expect(third.filmstripVisible, isFalse);
    expect(third.filmstripSize, FilmstripSize.large);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets('failed persistence can be retried from the preview sheet', (
    tester,
  ) async {
    final store = MemoryStore()..failWrite = true;
    final files = [
      _file('a', 'A.JPG', capturedAt: DateTime(2026, 11, 12, 10)),
      _file('b', 'B.JPG', capturedAt: DateTime(2026, 11, 12, 11)),
    ];
    final harness = await _createHarness(
      tester,
      files,
      store: store,
      merge: false,
    );
    await _showPreview(tester, harness);

    await _openDisplaySheet(tester);
    await tester.tap(find.byKey(const ValueKey('filmstrip-visible-switch')));
    await tester.pumpAndSettle();
    expect(harness.controller.persistenceError, isNotNull);
    expect(find.byKey(const ValueKey('filmstrip-retry-save')), findsOneWidget);

    store.failWrite = false;
    await tester.tap(find.byKey(const ValueKey('filmstrip-retry-save')));
    await tester.pump();
    await harness.preferences.flush();
    await tester.pumpAndSettle();
    expect(harness.controller.persistenceError, isNull);

    await _closeDisplaySheet(tester);
    expect(find.byKey(photoPreviewFilmstripKey), findsNothing);
    final restored = GalleryPreferences(store: store);
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.filmstripVisible, isFalse);
  });

  testWidgets('filmstrip follows gallery filter, sort and merge results', (
    tester,
  ) async {
    final time = DateTime(2026, 11, 12, 16, 32);
    final jpeg = _file(
      'jpeg',
      'PAIR.JPG',
      capturedAt: time,
      directory: 'card/DCIM',
    );
    final raw = _file(
      'raw',
      'PAIR.ARW',
      capturedAt: time,
      directory: 'card/DCIM',
    );
    final older = _file(
      'older',
      'OLDER.JPG',
      capturedAt: DateTime(2026, 11, 11, 9),
    );
    final png = _file(
      'png',
      'SHOT.PNG',
      capturedAt: DateTime(2026, 11, 12, 18),
    );
    final harness = await _createHarness(tester, [
      jpeg,
      raw,
      older,
      png,
    ], merge: true);
    await _showPreview(tester, harness);

    expect(_tileIds(tester), ['png', 'jpeg', 'older']);
    expect(find.byKey(photoPreviewFilmstripTileKey('raw')), findsNothing);
    expect(find.byKey(photoPreviewFilmstripTileKey('jpeg')), findsOneWidget);

    harness.controller.setTimeOrder(GalleryTimeOrder.oldestFirst);
    await tester.pumpAndSettle();
    expect(_tileIds(tester), ['older', 'jpeg', 'png']);
    expect(
      tester.getRect(find.byKey(photoPreviewFilmstripTileKey('older'))).left,
      lessThan(
        tester.getRect(find.byKey(photoPreviewFilmstripTileKey('jpeg'))).left,
      ),
    );
    expect(find.byKey(photoPreviewFilmstripCurrentKey('png')), findsOneWidget);

    harness.controller.selectFormat(CameraFileFormat.jpeg);
    await tester.pumpAndSettle();
    expect(_tileIds(tester), ['older', 'jpeg']);
    expect(find.byKey(photoPreviewFilmstripTileKey('png')), findsNothing);
    expect(find.byKey(photoPreviewFilmstripTileKey('raw')), findsNothing);

    harness.controller.selectFormat(null);
    await tester.pumpAndSettle();
    harness.controller.setMergeRawJpeg(false);
    await tester.pumpAndSettle();
    expect(_tileIds(tester), ['older', 'jpeg', 'raw', 'png']);
    expect(find.byKey(photoPreviewFilmstripTileKey('raw')), findsOneWidget);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets('current, selected, partial and saved markers are distinct', (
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
      capturedAt: DateTime(2026, 11, 11, 9),
      megabytes: 8,
    );
    final jobs = <TransferJob>[_jobFor(other)];
    final activity = _ActivityNotifier();
    addTearDown(activity.dispose);
    final harness = await _createHarness(tester, [
      jpeg,
      raw,
      other,
    ], merge: true);
    await _showPreview(
      tester,
      harness,
      importedJobs: () => jobs,
      activity: activity,
    );

    expect(find.byKey(photoPreviewFilmstripCurrentKey('jpeg')), findsOneWidget);
    expect(find.byKey(photoPreviewFilmstripSavedKey('other')), findsOneWidget);
    expect(find.byKey(photoPreviewFilmstripSelectedKey('jpeg')), findsNothing);
    expect(find.byKey(photoPreviewFilmstripPartialKey('jpeg')), findsNothing);

    harness.controller.toggleSelection(jpeg);
    await tester.pump();
    expect(find.byKey(photoPreviewFilmstripPartialKey('jpeg')), findsOneWidget);
    expect(find.byKey(photoPreviewFilmstripSelectedKey('jpeg')), findsNothing);
    expect(find.byKey(photoPreviewFilmstripCurrentKey('jpeg')), findsOneWidget);

    harness.controller.toggleSelection(raw);
    await tester.pump();
    expect(
      find.byKey(photoPreviewFilmstripSelectedKey('jpeg')),
      findsOneWidget,
    );
    expect(find.byKey(photoPreviewFilmstripPartialKey('jpeg')), findsNothing);

    jobs
      ..clear()
      ..add(_jobFor(other, state: TransferState.copying))
      ..add(_jobFor(jpeg, publishState: PublishState.pending))
      ..add(_jobFor(jpeg, verification: PublicationStatus.lengthMismatch));
    activity.ping();
    await tester.pump();
    expect(find.byKey(photoPreviewFilmstripSavedKey('other')), findsNothing);
    expect(find.byKey(photoPreviewFilmstripSavedKey('jpeg')), findsNothing);

    jobs.add(_jobFor(other));
    activity.ping();
    await tester.pump();
    expect(find.byKey(photoPreviewFilmstripSavedKey('other')), findsOneWidget);

    jobs
      ..clear()
      ..add(_jobFor(other, cameraId: 'other-camera'));
    activity.ping();
    await tester.pump();
    expect(find.byKey(photoPreviewFilmstripSavedKey('other')), findsNothing);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets('saving only RAW does not mark the JPEG filmstrip entry saved', (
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
    final jobs = <TransferJob>[];
    final activity = _ActivityNotifier();
    addTearDown(activity.dispose);
    final harness = await _createHarness(tester, [jpeg, raw], merge: true);
    await _showPreview(
      tester,
      harness,
      importedJobs: () => jobs,
      activity: activity,
    );

    await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
    await tester.pumpAndSettle();
    jobs.add(_jobFor(raw));
    activity.ping();
    await tester.pump();
    expect(find.text('已保存原片'), findsOneWidget);
    expect(find.byKey(photoPreviewFilmstripSavedKey('jpeg')), findsNothing);

    await tester.tap(find.byKey(photoPreviewFormatTabKey('jpeg')));
    await tester.pumpAndSettle();
    expect(find.byTooltip('下载当前格式'), findsOneWidget);
    expect(find.text('待下载'), findsOneWidget);
    expect(find.byKey(photoPreviewFilmstripSavedKey('jpeg')), findsNothing);
    expect(find.byKey(photoPreviewFilmstripCurrentKey('jpeg')), findsOneWidget);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets('tapping a thumbnail switches the current photo', (tester) async {
    final files = [
      for (var index = 0; index < 5; index++)
        _file(
          'f$index',
          'F$index.JPG',
          capturedAt: DateTime(2026, 11, 12, 12, 10 + index),
        ),
    ];
    final harness = await _createHarness(tester, files, merge: false);
    await _showPreview(tester, harness);

    expect(find.text('F4.JPG'), findsOneWidget);
    expect(find.byKey(photoPreviewFilmstripCurrentKey('f4')), findsOneWidget);
    await tester.tap(find.byKey(photoPreviewFilmstripTileKey('f2')));
    await tester.pumpAndSettle();
    expect(find.text('F2.JPG'), findsOneWidget);
    expect(find.text('3 / 5'), findsOneWidget);
    expect(find.byKey(photoPreviewFilmstripCurrentKey('f2')), findsOneWidget);
    expect(find.byKey(photoPreviewFilmstripCurrentKey('f4')), findsNothing);

    await tester.tap(find.byKey(photoPreviewFilmstripTileKey('f2')));
    await tester.pumpAndSettle();
    expect(find.text('3 / 5'), findsOneWidget);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets('saved marker follows completed in-preview save results', (
    tester,
  ) async {
    final files = [
      _file('a', 'A.JPG', capturedAt: DateTime(2026, 11, 12, 10)),
      _file('b', 'B.JPG', capturedAt: DateTime(2026, 11, 12, 11)),
      _file('c', 'C.JPG', capturedAt: DateTime(2026, 11, 12, 12)),
    ];
    final harness = await _createHarness(tester, files, merge: false);
    await _showPreview(
      tester,
      harness,
      onImport: (members) async => PreviewImportResult(
        completed: {members.single.id: '/saved/${members.single.name}'},
        queued: const [],
        failed: const {},
      ),
    );

    expect(find.byKey(photoPreviewFilmstripSavedKey('c')), findsNothing);
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pumpAndSettle();
    expect(find.byKey(photoPreviewFilmstripSavedKey('c')), findsOneWidget);
    expect(find.byKey(photoPreviewFilmstripSavedKey('b')), findsNothing);
    expect(find.byKey(photoPreviewFilmstripSavedKey('a')), findsNothing);
    expect(harness.adapter.originalRequests, 0);
  });

  testWidgets(
    'current tile scrolls into view and rapid navigation keeps the last choice',
    (tester) async {
      final files = [
        for (var index = 0; index < 30; index++)
          _file(
            'f$index',
            'F$index.JPG',
            capturedAt: DateTime(2026, 11, 12, 12, 30 - index),
          ),
      ];
      final harness = await _createHarness(tester, files, merge: false);
      await _showPreview(tester, harness, entryIndex: 20);

      expect(find.text('F20.JPG'), findsOneWidget);
      expect(find.text('21 / 30'), findsOneWidget);
      var stripRect = tester.getRect(find.byKey(photoPreviewFilmstripKey));
      var currentRect = tester.getRect(
        find.byKey(photoPreviewFilmstripCurrentKey('f20')),
      );
      expect(currentRect.left, greaterThanOrEqualTo(stripRect.left - 0.01));
      expect(currentRect.right, lessThanOrEqualTo(stripRect.right + 0.01));
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(photoPreviewFilmstripKey),
          matching: find.byType(Scrollable),
        ),
      );
      expect(scrollable.position.pixels, greaterThan(0));
      final beforeSwipe = scrollable.position.pixels;

      await tester.fling(find.byType(PageView), const Offset(-280, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.text('F21.JPG'), findsOneWidget);
      expect(
        find.byKey(photoPreviewFilmstripCurrentKey('f21')),
        findsOneWidget,
      );
      expect(scrollable.position.pixels, greaterThan(beforeSwipe));
      stripRect = tester.getRect(find.byKey(photoPreviewFilmstripKey));
      currentRect = tester.getRect(
        find.byKey(photoPreviewFilmstripCurrentKey('f21')),
      );
      expect(currentRect.left, greaterThanOrEqualTo(stripRect.left - 0.01));
      expect(currentRect.right, lessThanOrEqualTo(stripRect.right + 0.01));

      await tester.drag(
        find.byKey(photoPreviewFilmstripKey),
        const Offset(-5000, 0),
      );
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, scrollable.position.maxScrollExtent);
      await tester.fling(find.byType(PageView), const Offset(-280, 0), 1000);
      await tester.pumpAndSettle();
      expect(find.text('F22.JPG'), findsOneWidget);
      stripRect = tester.getRect(find.byKey(photoPreviewFilmstripKey));
      currentRect = tester.getRect(
        find.byKey(photoPreviewFilmstripCurrentKey('f22')),
      );
      expect(currentRect.left, greaterThanOrEqualTo(stripRect.left - 0.01));
      expect(currentRect.right, lessThanOrEqualTo(stripRect.right + 0.01));

      await tester.tap(find.byKey(photoPreviewFilmstripTileKey('f19')));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.tap(find.byKey(photoPreviewFilmstripTileKey('f22')));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.tap(find.byKey(photoPreviewFilmstripTileKey('f20')));
      await tester.pumpAndSettle();
      expect(find.text('F20.JPG'), findsOneWidget);
      expect(find.text('21 / 30'), findsOneWidget);
      expect(
        find.byKey(photoPreviewFilmstripCurrentKey('f20')),
        findsOneWidget,
      );
      stripRect = tester.getRect(find.byKey(photoPreviewFilmstripKey));
      currentRect = tester.getRect(
        find.byKey(photoPreviewFilmstripCurrentKey('f20')),
      );
      expect(currentRect.left, greaterThanOrEqualTo(stripRect.left - 0.01));
      expect(currentRect.right, lessThanOrEqualTo(stripRect.right + 0.01));
      expect(harness.adapter.originalRequests, 0);
    },
  );

  testWidgets(
    'long lists keep fixed-width tiles and load only the visible neighborhood',
    (tester) async {
      final files = [
        for (var index = 0; index < 60; index++)
          _file(
            'f$index',
            'F$index.JPG',
            capturedAt: DateTime(2026, 11, 12, 12, 59 - index),
          ),
      ];
      final harness = await _createHarness(tester, files, merge: false);
      await _showPreview(tester, harness);

      final expected = photoPreviewFilmstripTileSize(
        FilmstripSize.medium,
        landscape: false,
      );
      final first = tester.getSize(
        find.byKey(photoPreviewFilmstripTileKey('f0')),
      );
      final second = tester.getSize(
        find.byKey(photoPreviewFilmstripTileKey('f1')),
      );
      expect(first.width, closeTo(expected.width, 0.01));
      expect(second.width, closeTo(expected.width, 0.01));
      expect(first.height, closeTo(expected.height, 0.01));
      expect(second.height, closeTo(expected.height, 0.01));
      expect(harness.adapter.requests.length, lessThan(20));
      expect(harness.adapter.requests, contains('f0'));
      expect(harness.adapter.requests, isNot(contains('f40')));
      expect(harness.adapter.originalRequests, 0);

      await tester.drag(
        find.byKey(photoPreviewFilmstripKey),
        const Offset(-5000, 0),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(photoPreviewFilmstripTileKey('f59')), findsOneWidget);
      expect(harness.adapter.requests, contains('f59'));
      expect(harness.adapter.requests.length, lessThan(40));
      expect(harness.adapter.originalRequests, 0);
    },
  );

  testWidgets('missing thumbnails keep compact filmstrip placeholders', (
    tester,
  ) async {
    final files = [
      for (var index = 0; index < 4; index++)
        _file(
          'm$index',
          'M$index.JPG',
          capturedAt: DateTime(2026, 11, 12, 12, 10 + index),
        ),
    ];
    final harness = await _createHarness(tester, files, merge: false);
    harness.adapter.thumbnailAvailable = false;
    await _showPreview(tester, harness, loader: (_) async => null);

    expect(tester.takeException(), isNull);
    final tile = find.byKey(photoPreviewFilmstripTileKey('m3'));
    expect(tile, findsOneWidget);
    expect(
      find.descendant(of: tile, matching: find.byIcon(Icons.image_outlined)),
      findsOneWidget,
    );
    expect(find.text('暂无缩略图'), findsOneWidget);
    expect(harness.adapter.originalRequests, 0);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'filmstrip renders in ${brightness.name} theme across orientations',
      (tester) async {
        final files = [
          for (var index = 0; index < 6; index++)
            _file(
              'r$index',
              'R$index.JPG',
              capturedAt: DateTime(2026, 11, 12, 12, 59 - index),
            ),
        ];
        final harness = await _createHarness(tester, files, merge: false);
        await _showPreview(
          tester,
          harness,
          brightness: brightness,
          size: const Size(390, 844),
        );

        expect(find.byKey(photoPreviewFilmstripKey), findsOneWidget);
        expect(tester.takeException(), isNull);
        var canvas = tester.getRect(find.byKey(photoPreviewCanvasSurfaceKey));
        var panel = tester.getRect(find.byKey(photoPreviewInfoPanelKey));
        var strip = tester.getRect(find.byKey(photoPreviewFilmstripKey));
        expect(panel.top, greaterThanOrEqualTo(canvas.bottom - 0.01));
        expect(strip.top, greaterThanOrEqualTo(canvas.bottom - 0.01));
        expect(panel.top, greaterThanOrEqualTo(strip.bottom - 0.01));
        expect(strip.width, closeTo(390, 0.5));

        tester.view.physicalSize = const Size(844, 390);
        await tester.pumpAndSettle();
        expect(find.byKey(photoPreviewFilmstripKey), findsOneWidget);
        expect(tester.takeException(), isNull);
        canvas = tester.getRect(find.byKey(photoPreviewCanvasSurfaceKey));
        panel = tester.getRect(find.byKey(photoPreviewInfoPanelKey));
        strip = tester.getRect(find.byKey(photoPreviewFilmstripKey));
        expect(panel.left, greaterThanOrEqualTo(canvas.right - 0.01));
        expect(strip.top, greaterThanOrEqualTo(canvas.bottom - 0.01));
        expect(strip.left, closeTo(canvas.left, 0.5));
        expect(strip.right, closeTo(canvas.right, 0.5));
        expect(canvas.height, greaterThan(160));
        final expectedLandscape = photoPreviewFilmstripTileSize(
          FilmstripSize.medium,
          landscape: true,
        );
        expect(
          tester.getSize(find.byKey(photoPreviewFilmstripTileKey('r0'))).width,
          closeTo(expectedLandscape.width, 0.01),
        );

        harness.controller.setFilmstripSize(FilmstripSize.large);
        await tester.pumpAndSettle();
        canvas = tester.getRect(find.byKey(photoPreviewCanvasSurfaceKey));
        expect(canvas.height, greaterThan(160));
        expect(tester.takeException(), isNull);
        expect(harness.adapter.originalRequests, 0);
      },
    );
  }
}
