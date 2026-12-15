import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;

import '../domain/models/camera_file.dart';
import 'exif_orientation.dart';
import 'png_orientation.dart';

typedef PreviewPixels = ({
  Uint8List bytes,
  int width,
  int height,
  CameraFileFormat format,
});

PreviewPixels? inspectPreview(Uint8List bytes) {
  if (bytes.length < 24) return null;
  final view = ByteData.sublistView(bytes);
  if (view.getUint64(0) == 0x89504e470d0a1a0a &&
      view.getUint32(12) == 0x49484452 &&
      view.getUint32(bytes.length - 8) == 0x49454e44) {
    return (
      bytes: bytes,
      width: view.getUint32(16),
      height: view.getUint32(20),
      format: CameraFileFormat.png,
    );
  }
  if (view.getUint16(0) != 0xffd8 ||
      view.getUint16(bytes.length - 2) != 0xffd9) {
    return null;
  }
  var offset = 2;
  while (offset + 4 <= bytes.length && bytes[offset++] == 0xff) {
    while (offset < bytes.length && bytes[offset] == 0xff) {
      offset++;
    }
    if (offset + 3 > bytes.length) return null;
    final marker = bytes[offset++];
    final length = view.getUint16(offset);
    if (length < 2 || offset + length > bytes.length) return null;
    if (marker == 0xda || marker == 0xd9) return null;
    if (marker >= 0xc0 && marker <= 0xc2 && length >= 8) {
      return (
        bytes: bytes,
        width: view.getUint16(offset + 5),
        height: view.getUint16(offset + 3),
        format: CameraFileFormat.jpeg,
      );
    }
    offset += length;
  }
  return null;
}

Future<PreviewPixels?> preparePreview(
  Uint8List bytes,
  int maxEdge, {
  String? checksum,
  int orientation = 1,
  bool trustedDisplayImage = false,
}) async {
  final header = inspectPreview(bytes);
  final maxPixels = checksum == null ? 12 * 1024 * 1024 : 48 * 1024 * 1024;
  if (header == null ||
      header.width < 1 ||
      header.height < 1 ||
      header.width * header.height > maxPixels ||
      header.width > 16384 ||
      header.height > 16384) {
    return null;
  }
  final edge = math.max(header.width, header.height);
  if (trustedDisplayImage && checksum == null && edge <= maxEdge) {
    return header;
  }
  return Isolate.run(() {
    if (checksum != null && sha256.convert(bytes).toString() != checksum) {
      return null;
    }
    img.Image? image;
    var rotate = orientation;
    if (header.format == CameraFileFormat.jpeg) {
      var scale = 1;
      while (scale < 8 && edge ~/ (2 * scale) >= maxEdge) {
        scale *= 2;
      }
      image = img.JpegDecoder(maxPixels: maxPixels, scale: scale).decode(bytes);
      if (readExifOrientationOrNull(bytes) != null) rotate = 1;
    } else {
      final png = splitPngOrientation(bytes);
      final decoder = img.PngDecoder(maxPixels: maxPixels);
      if (decoder.startDecode(png.bytes) == null || decoder.numFrames() != 1) {
        return null;
      }
      image = decoder.decodeFrame(0);
      rotate = png.orientation;
    }
    if (image == null) return null;
    if (rotate > 1 && rotate <= 8) {
      image.exif.imageIfd.orientation = rotate;
      image = img.bakeOrientation(image);
    }
    if (image.width > maxEdge || image.height > maxEdge) {
      image = img.copyResize(
        image,
        width: image.width >= image.height ? maxEdge : null,
        height: image.height > image.width ? maxEdge : null,
        interpolation: img.Interpolation.linear,
      );
    }
    image.exif = img.ExifData();
    return (
      bytes: img.encodeJpg(image, quality: 85),
      width: image.width,
      height: image.height,
      format: CameraFileFormat.jpeg,
    );
  });
}
