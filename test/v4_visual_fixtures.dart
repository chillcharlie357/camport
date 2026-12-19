import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_metadata_source.dart';
import 'package:camport/domain/ports/camera_preview_source.dart';
import 'package:camport/domain/ports/camera_session.dart';
import 'package:camport/domain/ports/preview_range_source.dart';
import 'package:image/image.dart' as img;

import 'exif_metadata_fixtures.dart';
import 'qr_connection_flow_test.dart'
    show FlowBackground, FlowFactory, FlowSession;

class VisualBackground extends FlowBackground {
  @override
  Future<void> update({
    required String filename,
    required int bytes,
    int? total,
  }) async {}
}

class VisualCameraFactory extends FlowFactory {
  VisualCameraFactory._(List<CameraFile> files, this.photos) {
    this.files = files;
  }

  factory VisualCameraFactory.fromBaseline() {
    final prototype = File(
      'docs/design/baselines/camport-v4/CamPort-prototype.html',
    ).readAsStringSync();
    final match = RegExp(
      r'^const photos=(\[[^\]]*\])',
      multiLine: true,
    ).firstMatch(prototype);
    if (match == null) throw StateError('Frozen prototype photo list missing.');
    final images = (jsonDecode(match.group(1)!) as List).cast<String>();
    final photos = [
      for (final index in [2, 1, 4, 0, 3, 5]) _cleanPhoto(images[index]),
    ];
    final files = [
      for (final (index, bytes) in photos.indexed) ...[
        _file(index, bytes.length, 'JPG'),
        if (index < 2) _file(index, bytes.length * 4, 'ARW'),
      ],
    ];
    return VisualCameraFactory._(files, photos);
  }

  final List<Uint8List> photos;

  static Uint8List _cleanPhoto(String dataUrl) {
    final source = img.decodeJpg(base64Decode(dataUrl.split(',').last))!;
    final resized = img.copyResize(source, width: math.min(source.width, 1000));
    return img.encodeJpg(
      img.Image.from(resized, noAnimation: true)..exif.clear(),
    );
  }

  static CameraFile _file(int index, int size, String extension) => CameraFile(
    id: '${extension.toLowerCase()}-$index',
    name: 'DSC_${2840 + index}.$extension',
    extension: extension,
    format: CameraFileFormat.fromFileName('photo.$extension'),
    byteLength: size,
    capturedAt: DateTime(2026, 11, index < 4 ? 12 : 11, 14, 30 - index),
    thumbnailKey: 'visual-v1',
    directory: '/DCIM/100MSDCF',
  );

  Uint8List photoFor(String id) => photos[int.parse(id.split('-').last)];

  @override
  CameraSession create({required Uint8List guid}) => _VisualSession(this);
}

class _VisualSession extends FlowSession
    implements CameraPreviewSource, PreviewRangeSource {
  _VisualSession(this.camera) : super(camera);

  @override
  String get cacheNamespace => 'visual-camera/card';

  final VisualCameraFactory camera;
  final _exifHead = wrapJpegExif(
    buildTiff(ifd0: standardIfd0(), exif: standardExif()),
  );

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: cursor == null ? camera.files : const []);

  @override
  Future<CameraMetadataRefresh> refreshMetadata({
    required Map<String, CameraFile> cached,
    String? cachedSignature,
    bool forceFull = false,
    CameraMetadataProgress? onProgress,
  }) async => CameraMetadataRefresh(
    files: camera.files,
    sourceSignature: metadataSignature,
  );

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async =>
      camera.photoFor(fileId);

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
  }) async => camera.photoFor(file.id);

  @override
  PreviewRangeReader openPreviewRanges(
    CameraFile file, {
    bool Function()? isNeeded,
  }) =>
      (offset, length) async => offset < _exifHead.length
      ? Uint8List.sublistView(
          _exifHead,
          offset,
          math.min(offset + length, _exifHead.length),
        )
      : null;

  @override
  Stream<TransferProgress> downloadOriginal(String fileId, String path) async* {
    camera.downloads++;
    if (fileId != 'jpg-0') throw StateError('模拟传输失败，文件未写入');
    final bytes = camera.photoFor(fileId);
    await File(path).writeAsBytes(bytes);
    yield TransferProgress(
      bytesTransferred: bytes.length,
      totalBytes: bytes.length,
    );
  }
}
