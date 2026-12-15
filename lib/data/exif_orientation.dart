import 'dart:typed_data';

/// Lightweight EXIF orientation reader for JPEG and TIFF-based headers.
///
/// Sony's contents-transfer thumbnail (`GetThumb`) carries no EXIF at all, so
/// the only reliable orientation signal for a shot is the original file's
/// EXIF orientation tag (0x0112). This reader intentionally avoids decoding
/// pixels or the whole EXIF block: it walks only the header needed to reach
/// IFD0 (and the Exif sub-IFD when IFD0 does not carry the tag).
///
/// Returns an EXIF orientation in 1..8 (1 = normal) or 1 when the header is
/// absent, malformed, or not a supported container.
int readExifOrientation(Uint8List bytes) {
  return readExifOrientationOrNull(bytes) ?? 1;
}

/// Like [readExifOrientation], but returns null when the header carries no
/// orientation tag so callers can distinguish "normal" from "unknown".
int? readExifOrientationOrNull(Uint8List bytes) {
  try {
    final tiff = _tiffHeader(bytes);
    if (tiff == null) return null;
    final orientation = _orientation(bytes, tiff.start, tiff.bigEndian);
    return orientation != null && orientation >= 1 && orientation <= 8
        ? orientation
        : null;
  } catch (_) {
    return null;
  }
}

/// Located TIFF header: absolute [start] of the byte-order marker inside the
/// supplied buffer plus the byte order flag.
class _TiffHeader {
  const _TiffHeader(this.start, this.bigEndian);
  final int start;
  final bool bigEndian;
}

const _jpegSoi = 0xffd8;
const _exifHeader = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00]; // "Exif\0\0"

_TiffHeader? _tiffHeader(Uint8List bytes) {
  if (bytes.length >= 2 && (bytes[0] << 8 | bytes[1]) == _jpegSoi) {
    return _fromJpeg(bytes);
  }
  if (bytes.length >= 8) {
    if (bytes[0] == 0x49 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x2a &&
        bytes[3] == 0x00) {
      return const _TiffHeader(0, false);
    }
    if (bytes[0] == 0x4d &&
        bytes[1] == 0x4d &&
        bytes[2] == 0x00 &&
        bytes[3] == 0x2a) {
      return const _TiffHeader(0, true);
    }
  }
  return null;
}

_TiffHeader? _fromJpeg(Uint8List bytes) {
  var pos = 2;
  while (pos + 4 <= bytes.length) {
    if (bytes[pos] != 0xff) return null;
    var markerPos = pos + 1;
    while (markerPos < bytes.length && bytes[markerPos] == 0xff) {
      markerPos++;
    }
    if (markerPos >= bytes.length) return null;
    final marker = bytes[markerPos];
    // Start-of-scan: image data follows; no more metadata segments.
    if (marker == 0xda || marker == 0xd9) return null;
    // Standalone markers carry no length field.
    if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      pos = markerPos + 1;
      continue;
    }
    if (markerPos + 3 > bytes.length) return null;
    final length = bytes[markerPos + 1] << 8 | bytes[markerPos + 2];
    if (length < 2) return null;
    final payload = markerPos + 3;
    // An EXIF APP1 is often larger than the head buffer we read (it embeds a
    // full-size thumbnail), but its TIFF header and IFD0 live at the very
    // front. Parse what we have instead of demanding the whole segment.
    if (marker == 0xe1 && _startsWith(bytes, payload, _exifHeader)) {
      final start = payload + _exifHeader.length;
      if (start + 8 <= bytes.length && _isTiff(bytes, start)) {
        return _TiffHeader(start, bytes[start] == 0x4d);
      }
      return null;
    }
    final end = markerPos + 1 + length;
    if (end > bytes.length || end < payload) return null;
    pos = end;
  }
  return null;
}

bool _startsWith(Uint8List bytes, int offset, List<int> prefix) {
  if (offset < 0 || offset + prefix.length > bytes.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[offset + i] != prefix[i]) return false;
  }
  return true;
}

bool _isTiff(Uint8List bytes, int start) {
  if (start + 4 > bytes.length) return false;
  final a = bytes[start];
  final b = bytes[start + 1];
  final c = bytes[start + 2];
  final d = bytes[start + 3];
  return (a == 0x49 && b == 0x49 && c == 0x2a && d == 0x00) ||
      (a == 0x4d && b == 0x4d && c == 0x00 && d == 0x2a);
}

int? _orientation(Uint8List bytes, int start, bool bigEndian) {
  final view = ByteData.sublistView(bytes);
  final magic = bigEndian
      ? view.getUint16(start + 2)
      : view.getUint16(start + 2, Endian.little);
  if (magic != 42) return null;
  final ifd0 =
      start +
      (bigEndian
          ? view.getUint32(start + 4)
          : view.getUint32(start + 4, Endian.little));
  final direct = _readIfd(bytes, view, ifd0, bigEndian);
  if (direct != null) return direct;
  final exifIfd = _readIfdPointer(bytes, view, ifd0, bigEndian, 0x8769);
  if (exifIfd != null) {
    final nested = _readIfd(bytes, view, start + exifIfd, bigEndian);
    if (nested != null) return nested;
  }
  return null;
}

int? _readIfd(Uint8List bytes, ByteData view, int ifd, bool bigEndian) {
  if (ifd < 0 || ifd + 2 > bytes.length) return null;
  final count = bigEndian
      ? view.getUint16(ifd)
      : view.getUint16(ifd, Endian.little);
  if (count > 512) return null;
  var entry = ifd + 2;
  for (var i = 0; i < count; i++, entry += 12) {
    if (entry + 12 > bytes.length) return null;
    final tag = bigEndian
        ? view.getUint16(entry)
        : view.getUint16(entry, Endian.little);
    if (tag != 0x0112) continue;
    final type = bigEndian
        ? view.getUint16(entry + 2)
        : view.getUint16(entry + 2, Endian.little);
    final length = bigEndian
        ? view.getUint32(entry + 4)
        : view.getUint32(entry + 4, Endian.little);
    if (type != 3 || length != 1) return null;
    // A single SHORT stores its value inline in the entry's value field.
    return bigEndian
        ? view.getUint16(entry + 8)
        : view.getUint16(entry + 8, Endian.little);
  }
  return null;
}

int? _readIfdPointer(
  Uint8List bytes,
  ByteData view,
  int ifd,
  bool bigEndian,
  int wanted,
) {
  if (ifd < 0 || ifd + 2 > bytes.length) return null;
  final count = bigEndian
      ? view.getUint16(ifd)
      : view.getUint16(ifd, Endian.little);
  if (count > 512) return null;
  var entry = ifd + 2;
  for (var i = 0; i < count; i++, entry += 12) {
    if (entry + 12 > bytes.length) return null;
    final tag = bigEndian
        ? view.getUint16(entry)
        : view.getUint16(entry, Endian.little);
    if (tag != wanted) continue;
    final type = bigEndian
        ? view.getUint16(entry + 2)
        : view.getUint16(entry + 2, Endian.little);
    final length = bigEndian
        ? view.getUint32(entry + 4)
        : view.getUint32(entry + 4, Endian.little);
    if (type != 4 || length != 1) return null;
    return bigEndian
        ? view.getUint32(entry + 8)
        : view.getUint32(entry + 8, Endian.little);
  }
  return null;
}
