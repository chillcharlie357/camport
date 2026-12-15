import 'dart:typed_data';

import '../models/camera_file.dart';

enum PreviewMethod { cameraJpeg, largeThumbnail, embedded }

typedef PreviewDevice = ({
  String model,
  String firmware,
  String mode,
  CameraFileFormat format,
});

abstract interface class CameraPreviewSource {
  PreviewDevice previewDevice(CameraFile file);

  List<PreviewMethod> verifiedPreviewMethods(PreviewDevice device);

  Future<Uint8List?> requestPreview(
    CameraFile file,
    PreviewMethod method, {
    required int maxEdge,
    required int maxBytes,
  });
}
