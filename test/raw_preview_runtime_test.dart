import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:camport/app/app_runtime.dart';
import 'package:camport/data/adapters/camera_session_factory.dart';
import 'package:camport/data/local/thumbnail_disk_cache.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/camera_profile.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/ports/camera_session.dart';
import 'package:camport/domain/ports/raw_preview_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'app_runtime_test.dart'
    show InterruptedPublishDestination, RuntimeBackground, RuntimeSource;

class _Network extends RuntimeBackground {
  @override
  Future<Map<String, Object?>> prepareNetwork() async => {'connected': true};
}

class _Factory implements CameraSessionFactory {
  _Factory(this.session);
  final _Session session;
  @override
  String get id => 'simulated';
  @override
  CameraSession create({required Uint8List guid}) => session;
  @override
  Future<List<CameraProfile>> discover() async => [];
  @override
  void validateSavedProfile(CameraProfile profile) {}
}

class _Session extends RuntimeSource
    implements CameraSession, RawPreviewSource {
  @override
  CameraProfile? profile;
  @override
  bool get connected => profile != null;
  @override
  String get cacheNamespace => 'simulated/card';
  @override
  Future<CameraProfile> connect(CameraProfile profile) async =>
      this.profile = profile;
  @override
  Future<void> close() async => profile = null;
  @override
  void expectFile(String fileId, {String? sourceVersion, int? byteLength}) {}

  String? version = 'v1';
  int? size;
  final requested = Completer<void>();
  final response = Completer<RawPreview>();
  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(
    items: [
      CameraFile(
        id: '1:2',
        name: 'DSC.ARW',
        extension: 'ARW',
        format: CameraFileFormat.raw,
        byteLength: size ?? bytes.length,
        thumbnailKey: version,
      ),
    ],
  );
  @override
  Future<RawPreview?> loadRawPreview(CameraFile file) {
    if (!requested.isCompleted) requested.complete();
    return response.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('relisted RAW rejects a late preview and only manual import saves original bytes', () async {
    final root = await Directory.systemTemp.createTemp('raw-preview');
    addTearDown(() => root.delete(recursive: true));
    final camera = _Session();
    final target = InterruptedPublishDestination(
      Directory('${root.path}/simulated'),
    )..throwAfterPublishing = false;
    final runtime = AppRuntime(
      supportDirectory: Directory('${root.path}/state'),
      cacheDirectory: Directory('${root.path}/cache'),
      importDirectory: Directory('${root.path}/imports'),
      sessionRegistry: CameraSessionRegistry([_Factory(camera)]),
      background: _Network(),
      resolveDestination: (_) => target,
    );
    addTearDown(runtime.close);
    await runtime.ready;
    final profile = await runtime.connectProfile(
      CameraProfile(
        id: 'camera-1',
        displayName: '相机',
        connectionKind: ConnectionKind.cameraAccessPoint,
        connectionConfiguration: {'adapter': 'simulated'},
      ),
    );
    final gallery = runtime.galleryAdapter(profile.id);
    final previews = gallery as RawPreviewSource;
    final old = (await gallery.listFiles()).items.single;
    final pending = previews.loadRawPreview(old);
    await camera.requested.future;
    camera.version = 'v2';
    final current = (await gallery.listFiles()).items.single;
    final image = img.encodeJpg(img.Image(width: 80, height: 60));
    camera.response.complete(
      RawPreview(bytes: image, quality: RawPreviewQuality.embeddedPreview),
    );
    final versionChanged = throwsA(
      isA<CameraFileVersionChangedException>().having(
        (error) => error.reason,
        'reason',
        CameraFileVersionChangeReason.versionChanged,
      ),
    );
    await expectLater(pending, versionChanged);
    await expectLater(previews.loadRawPreview(old), versionChanged);
    expect((await previews.loadRawPreview(current))?.bytes, image);
    expect(camera.downloads, 0);
    expect(runtime.importDirectory.listSync(), isEmpty);

    expect(target.directory.existsSync(), isFalse);
    await runtime.importFiles(profile.id, [current], target: target);
    for (
      var i = 0;
      i < 1000 && runtime.queue.jobs.single.state != TransferState.completed;
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    final job = runtime.queue.jobs.single;
    expect(job.state, TransferState.completed);
    expect(
      job.thumbnailCacheKey,
      ThumbnailDiskCache.keyFor(
        camera.cacheNamespace,
        current.id,
        current.thumbnailKey,
        current.byteLength,
        current.capturedAt,
      ),
    );
    expect(await target.isPublished(job), isTrue);
    expect(await File(job.destinationPath).readAsBytes(), camera.bytes);
    expect(camera.downloads, 1);

    camera.version = null;
    final unversioned = (await gallery.listFiles()).items.single;
    camera.size = 8192;
    await gallery.listFiles();
    await expectLater(previews.loadRawPreview(unversioned), versionChanged);
  });
}
