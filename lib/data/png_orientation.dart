import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:image/image.dart' as img;

typedef DisplayPng = ({Uint8List bytes, int orientation});

/// Reads the validated eXIf orientation tag without copying pixel bytes.
int readPngOrientation(Uint8List bytes) {
  final view = ByteData.sublistView(bytes);
  if (bytes.length < 8 || view.getUint64(0) != 0x89504e470d0a1a0a) return 1;
  const exif = 0x65584966;
  const end = 0x49454e44;
  var offset = 8;
  while (offset + 12 <= bytes.length) {
    final length = view.getUint32(offset);
    final type = view.getUint32(offset + 4);
    final crcOffset = offset + 8 + length;
    final next = crcOffset + 4;
    if (type == end || next > bytes.length) break;
    if (type == exif) {
      if (length < 8) return 1;
      final chunk = Uint8List.sublistView(bytes, offset + 4, crcOffset);
      if (getCrc32(chunk) != view.getUint32(crcOffset)) return 1;
      final data = img.ExifData.fromInputBuffer(
        img.InputBuffer(Uint8List.sublistView(chunk, 4)),
      );
      final tag = data.imageIfd[0x0112];
      if (tag is! img.IfdValueShort || tag.length != 1) return 1;
      final orientation = tag.toInt();
      return orientation >= 2 && orientation <= 8 ? orientation : 1;
    }
    offset = next;
  }
  return 1;
}

DisplayPng splitPngOrientation(Uint8List bytes) {
  final unchanged = (bytes: bytes, orientation: 1);
  final view = ByteData.sublistView(bytes);
  if (bytes.length < 8 || view.getUint64(0) != 0x89504e470d0a1a0a) {
    return unchanged;
  }
  const exif = 0x65584966;
  const end = 0x49454e44;
  var offset = 8;
  while (offset + 12 <= bytes.length) {
    final length = view.getUint32(offset);
    final type = view.getUint32(offset + 4);
    final crcOffset = offset + 8 + length;
    final next = crcOffset + 4;
    if (type == end || next > bytes.length) break;
    if (type == exif) {
      final chunk = Uint8List.sublistView(bytes, offset + 4, crcOffset);
      if (length < 8 || getCrc32(chunk) != view.getUint32(crcOffset)) {
        return unchanged;
      }
      final data = img.ExifData.fromInputBuffer(
        img.InputBuffer(Uint8List.sublistView(chunk, 4)),
      );
      final tag = data.imageIfd[0x0112];
      if (tag is! img.IfdValueShort || tag.length != 1) return unchanged;
      final orientation = tag.toInt();
      if (orientation < 2 || orientation > 8) return unchanged;
      final display = Uint8List(bytes.length - length - 12)
        ..setRange(0, offset, bytes)
        ..setRange(offset, offset + bytes.length - next, bytes, next);
      return (bytes: display, orientation: orientation);
    }
    offset = next;
  }
  return unchanged;
}
