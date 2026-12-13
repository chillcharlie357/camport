import 'dart:typed_data';

import '../models/camera_file.dart';

/// A displayable image supplied by the camera for a RAW file, never RAW pixels.
enum RawPreviewQuality { thumbnail, embeddedPreview }

final class RawPreview {
  const RawPreview({required this.bytes, required this.quality});

  final Uint8List bytes;
  final RawPreviewQuality quality;
}

/// Optional capability. Null means reuse the gallery thumbnail if available.
abstract interface class RawPreviewSource {
  Future<RawPreview?> loadRawPreview(CameraFile file);
}
