import 'dart:typed_data';

import '../models/camera_file.dart';

typedef PreviewRangeReader = Future<Uint8List?> Function(
  int offset,
  int length,
);

abstract interface class PreviewRangeSource {
  PreviewRangeReader openPreviewRanges(
    CameraFile file, {
    bool Function()? isNeeded,
  });
}

/// Optional capability for cameras whose partial read ignores nonzero offsets
/// and always returns bytes from the start of the file.
///
/// Embedded preview readers can scan a growing prefix instead of treating the
/// repeated header as image bytes.
abstract interface class PreviewPrefixCapability {
  bool get previewRequiresPrefixRead;
}
