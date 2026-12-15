import 'dart:async';
import 'dart:typed_data';

import 'package:camport/data/local/camera_metadata_repository.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/ports/camera_metadata_source.dart';

CameraFile calendarPhoto(String id, DateTime? capturedAt, {String? name}) {
  final fileName = name ?? '$id.JPG';
  return CameraFile(
    id: id,
    name: fileName,
    extension: fileName.split('.').last,
    format: CameraFileFormat.fromFileName(fileName),
    byteLength: 100,
    capturedAt: capturedAt,
    thumbnailKey: 'thumb-$id',
    directory: '/DCIM/$id',
  );
}

final class MemoryMetadataStore implements CameraMetadataStore {
  MemoryMetadataStore([this.snapshot]);

  CameraMetadataSnapshot? snapshot;
  Object? readError;
  Object? writeError;
  int reads = 0;
  final writes = <CameraMetadataSnapshot>[];

  @override
  Future<CameraMetadataSnapshot?> read(String cameraId) async {
    reads++;
    if (readError case final error?) throw error;
    return snapshot?.cameraId == cameraId ? snapshot : null;
  }

  @override
  Future<void> write(CameraMetadataSnapshot next) async {
    if (writeError case final error?) throw error;
    writes.add(next);
    snapshot = next;
  }

  @override
  Future<void> delete(String cameraId) async {
    if (snapshot?.cameraId == cameraId) snapshot = null;
  }
}

typedef MetadataRequest = ({
  Map<String, CameraFile> cached,
  String? signature,
  bool forceFull,
});

final class FakeCalendarAdapter
    implements CameraAdapter, CameraMetadataSource, CameraMetadataIdentity {
  FakeCalendarAdapter({List<CameraFile>? files}) : files = files ?? const [];

  List<CameraFile> files;
  CameraMetadataRefresh? progress;
  Object? refreshError;
  Completer<CameraMetadataRefresh>? gate;
  Completer<CameraMetadataRefresh>? _consumedGate;
  String? sourceSignature;
  @override
  String? metadataSignature = 'cached-sig';
  @override
  Object? metadataSession = 'session-1';
  Uint8List? thumbnail;
  Object? thumbnailError;
  final refreshRequests = <MetadataRequest>[];
  final thumbnailRequests = <String>[];
  int refreshes = 0;
  int originalDownloads = 0;

  @override
  Future<CameraMetadataRefresh> refreshMetadata({
    required Map<String, CameraFile> cached,
    String? cachedSignature,
    bool forceFull = false,
    CameraMetadataProgress? onProgress,
  }) {
    refreshes++;
    refreshRequests.add((
      cached: Map<String, CameraFile>.from(cached),
      signature: cachedSignature,
      forceFull: forceFull,
    ));
    if (progress case final partial?) onProgress?.call(partial);
    if (refreshError case final error?) return Future.error(error);
    final pending = gate;
    if (pending != null && !identical(pending, _consumedGate)) {
      _consumedGate = pending;
      final session = metadataSession;
      return pending.future.then((result) {
        if (session == metadataSession && result.complete) {
          metadataSignature = result.sourceSignature;
        }
        return result;
      });
    }
    metadataSignature = sourceSignature ?? metadataSignature;
    return Future.value(
      CameraMetadataRefresh(files: files, sourceSignature: metadataSignature),
    );
  }

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: files);

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async {
    thumbnailRequests.add(fileId);
    if (thumbnailError case final error?) throw error;
    return thumbnail;
  }

  @override
  Stream<TransferProgress> downloadOriginal(
    String fileId,
    String destinationPath,
  ) {
    originalDownloads++;
    throw StateError('Originals must never be downloaded while browsing');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
