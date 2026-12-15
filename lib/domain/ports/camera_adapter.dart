import 'dart:typed_data';

import 'camera_http_transport.dart' show CameraHttpTransport;
import '../models/camera_capabilities.dart';
import '../models/camera_file.dart';
import '../models/camera_page.dart';
import '../models/camera_profile.dart';
import '../models/transfer_progress.dart';

/// The camera no longer has the object referenced by a cached file entry.
final class CameraFileMissingException implements Exception {
  const CameraFileMissingException(this.fileId);

  final String fileId;

  @override
  String toString() => '相机上已删除该文件（$fileId）';
}

enum CameraFileVersionChangeReason {
  versionChanged('version_changed'),
  sessionChanged('session_changed'),
  listingChanged('listing_changed');

  const CameraFileVersionChangeReason(this.loggingName);

  /// Stable snake_case value used by diagnostic logs.
  final String loggingName;
}

/// The caller holds a file snapshot that no longer matches the camera.
///
/// This is raised locally before or after a camera request. It is not a camera
/// transport failure and should be recovered by reconciling the gallery.
final class CameraFileVersionChangedException implements Exception {
  const CameraFileVersionChangedException(this.fileId, this.reason);

  final String fileId;
  final CameraFileVersionChangeReason reason;

  @override
  String toString() => '文件版本已变化，请重新载入图库（${reason.loggingName}）';
}

/// Describes the capabilities and media operations supported by a camera.
///
/// Protocol adapters should receive a [CameraHttpTransport] through their
/// constructor so request construction remains outside widgets.
abstract interface class CameraAdapter {
  /// Maximum longest edge, in source pixels, for a returned thumbnail.
  static const int maxThumbnailEdge = 512;

  Future<CameraProfile> connect(CameraProfile profile);

  Future<CameraCapabilities> discoverCapabilities();

  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  });

  /// Returns encoded preview bytes with a longest source-image edge no greater
  /// than [maxThumbnailEdge] pixels. Original media must never be returned.
  Future<Uint8List?> loadThumbnail(String fileId);

  Stream<TransferProgress> downloadOriginal(
    String fileId,
    String destinationPath,
  );
}
