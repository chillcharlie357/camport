import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:camport/app/app_runtime.dart';
import 'package:camport/data/adapters/camera_session_factory.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_capabilities.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/camera_profile.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_session.dart';
import 'package:camport/domain/ports/versioned_thumbnail_source.dart';
import 'package:camport/features/gallery/gallery_controller.dart';
import 'package:camport/platform/transfer_background.dart';

import 'gallery_test.dart' show MemoryStore;

const _profileId = 'test-camera';

CameraFile _photo(String id, DateTime? capturedAt) => CameraFile(
  id: id,
  name: '$id.JPG',
  extension: 'JPG',
  format: CameraFileFormat.jpeg,
  byteLength: 10,
  capturedAt: capturedAt,
  thumbnailKey: 'version-$id',
);

class _CameraBackground extends TransferBackground {
  _CameraBackground()
    : super(channel: const MethodChannel('test/gallery-runtime-background'));

  @override
  Future<Map<String, Object?>> prepareNetwork() async => {
    'connected': true,
    'host': '192.168.1.1',
  };

  @override
  Future<void> releaseNetwork() async {}
}

class _CameraFactory implements CameraSessionFactory {
  _CameraFactory(this.session);
  final _PagingSession session;

  @override
  String get id => 'test-camera';

  @override
  void validateSavedProfile(CameraProfile profile) {}

  @override
  Future<List<CameraProfile>> discover() async => [];

  @override
  CameraSession create({required Uint8List guid}) => session;
}

class _PagingSession implements CameraSession {
  final firstRequested = Completer<void>();
  final oldPage = Completer<CameraPage<CameraFile>>();
  int listings = 0;
  final directions = <bool>[];
  int originalRequests = 0;
  bool _connected = false;
  CameraProfile? _profile;

  @override
  bool get connected => _connected;
  @override
  CameraProfile? get profile => _profile;
  @override
  String? get cacheNamespace => 'test-camera';

  @override
  Future<CameraProfile> connect(CameraProfile profile) async {
    _connected = true;
    return _profile = profile;
  }

  @override
  Future<CameraCapabilities> discoverCapabilities() async =>
      const CameraCapabilities(
        canListFiles: true,
        hasThumbnails: true,
        canDownloadOriginals: true,
        canRemoteControl: false,
        hasLiveView: false,
      );

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) {
    listings++;
    directions.add(newestFirst);
    if (listings == 1) {
      firstRequested.complete();
      return oldPage.future;
    }
    return Future.value(
      CameraPage(
        items: [
          _photo('fresh', DateTime(2026, 11, 12)),
          _photo('unknown', null),
        ],
      ),
    );
  }

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async =>
      Uint8List.fromList([1, 2, 3]);

  @override
  Stream<TransferProgress> downloadOriginal(
    String fileId,
    String destinationPath,
  ) {
    originalRequests++;
    return const Stream.empty();
  }

  @override
  Future<void> close() async => _connected = false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _GeneratedSession extends _PagingSession {
  _GeneratedSession(this.total);
  final int total;
  final remainingPages = Completer<void>();

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async {
    final start = cursor == null ? 0 : int.parse(cursor);
    if (start > 0) await remainingPages.future;
    final end = (start + 20).clamp(0, total);
    return CameraPage(
      items: List.generate(end - start, (offset) {
        final index = start + offset;
        return CameraFile(
          id: 'file-$index',
          name: 'DSC_$index.JPG',
          extension: 'JPG',
          format: CameraFileFormat.jpeg,
          byteLength: 100,
          capturedAt: index % 100 == 0
              ? null
              : DateTime(2026, 11, 10 + index % 3),
        );
      }),
      nextCursor: end == total ? null : '$end',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(AppRuntime, GalleryController)> open(_PagingSession session) async {
    final root = await Directory.systemTemp.createTemp('gallery-runtime-');
    final runtime = AppRuntime(
      supportDirectory: Directory('${root.path}/state'),
      cacheDirectory: Directory('${root.path}/cache'),
      importDirectory: Directory('${root.path}/saved-originals'),
      background: _CameraBackground(),
      sessionRegistry: CameraSessionRegistry([_CameraFactory(session)]),
    );
    final preferences = GalleryPreferences(store: MemoryStore());
    GalleryController? gallery;
    addTearDown(() async {
      gallery?.dispose();
      preferences.dispose();
      await runtime.close();
      await root.delete(recursive: true);
    });
    await runtime.ready;
    await preferences.ready;
    await runtime.connectProfile(
      CameraProfile(
        id: _profileId,
        displayName: 'Test camera',
        connectionKind: ConnectionKind.cameraAccessPoint,
        connectionConfiguration: const {'adapter': 'test-camera'},
      ),
    );
    final adapter = runtime.galleryAdapter(_profileId);
    gallery = GalleryController(adapter: adapter, preferences: preferences);
    return (runtime, gallery);
  }

  for (final (total, counts) in [
    (24, [8, 8, 7, 1]),
    (1000, [330, 330, 330, 10]),
    (10000, [3300, 3300, 3300, 100]),
  ]) {
    test(
      '$total files expose the first page before the full date index is ready',
      () async {
        final session = _GeneratedSession(total);
        final (runtime, gallery) = await open(session);
        final firstPage = Completer<void>();
        void ready() {
          if (!gallery.isLoading && !firstPage.isCompleted) {
            firstPage.complete();
          }
        }

        gallery.addListener(ready);
        ready();
        await firstPage.future;
        gallery.removeListener(ready);
        expect(gallery.scannedCount, 20);
        expect(gallery.hasMore, isTrue);
        expect(gallery.dateFilters.first.count, 20);
        expect(gallery.visibleFiles.first.id, 'file-2');
        gallery.selectDate('unknown');
        expect(gallery.visibleFiles.single.id, 'file-0');
        session.remainingPages.complete();
        await Future<void>.delayed(Duration.zero);
        expect(gallery.loadMoreError, isNull);
        expect(gallery.scanStatus, '全库结果 · 共 $total 个文件');
        expect(gallery.scannedCount, total);
        expect(gallery.dateFilters.map((d) => d.key), [
          null,
          '2026-11-12',
          '2026-11-11',
          '2026-11-10',
          'unknown',
        ]);
        expect(gallery.dateFilters.map((d) => d.count), [total, ...counts]);
        expect(gallery.visibleFiles, hasLength(counts.last));
        gallery.selectDate(null);
        expect(gallery.visibleFiles.first.capturedAt!.day, 12);
        expect(gallery.visibleFiles.last.capturedAt, isNull);
        gallery.setTimeOrder(GalleryTimeOrder.oldestFirst);
        expect(gallery.visibleFiles.first.capturedAt!.day, 10);
        expect(gallery.visibleFiles.last.capturedAt, isNull);
        expect(session.originalRequests, 0);
        expect(await runtime.importDirectory.list().toList(), isEmpty);
      },
    );
  }

  test(
    'disconnect drops a pending page and a retry cannot reopen it',
    () async {
      final session = _GeneratedSession(24);
      final (runtime, gallery) = await open(session);
      await Future<void>.delayed(Duration.zero);
      expect(gallery.scannedCount, 20);
      gallery.toggleSelection(gallery.visibleFiles.first);
      await runtime.disconnect();
      session.remainingPages.complete();
      await Future<void>.delayed(Duration.zero);
      expect(gallery.scanStatus, '扫描暂停 · 已扫描 20 个文件，结果未完整');
      expect(gallery.selectedCount, 1);
      await gallery.loadMoreFiles();
      expect(runtime.connected, isFalse);
      expect(gallery.scannedCount, 20);
    },
  );

  test('changing order supersedes even a pending first page', () async {
    final session = _PagingSession();
    final (_, gallery) = await open(session);
    await session.firstRequested.future;
    gallery.setTimeOrder(GalleryTimeOrder.oldestFirst);
    await Future<void>.delayed(Duration.zero);
    session.oldPage.complete(CameraPage(items: [_photo('stale', null)]));
    await Future<void>.delayed(Duration.zero);
    expect(session.directions, [true, false]);
    expect(gallery.visibleFiles.first.id, 'fresh');
    expect(gallery.scanStatus, '全库结果 · 共 2 个文件');
  });

  test('runtime gallery ignores a late page and only reads metadata and thumbnails', () async {
    final session = _PagingSession();
    final (runtime, gallery) = await open(session);
    final adapter = runtime.galleryAdapter(_profileId);
    await session.firstRequested.future;
    await gallery.loadFiles();
    expect(gallery.scannedCount, 2);
    expect(gallery.dateFilters.map((date) => (date.key, date.count)), [
      (null, 2),
      ('2026-11-12', 1),
      ('unknown', 1),
    ]);

    session.oldPage.complete(
      CameraPage(items: [_photo('stale', DateTime(2026, 11, 9))]),
    );
    await Future<void>.delayed(Duration.zero);
    expect(gallery.visibleFiles.map((file) => file.id), ['fresh', 'unknown']);
    expect(
      await (adapter as VersionedThumbnailSource).loadVersionedThumbnail(
        gallery.visibleFiles.first,
      ),
      [1, 2, 3],
    );
    expect(session.originalRequests, 0);
    expect(await runtime.importDirectory.list().toList(), isEmpty);
  });
}
