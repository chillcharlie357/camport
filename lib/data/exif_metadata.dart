import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../domain/models/photo_exif_metadata.dart';

/// Reads shooting and original-file metadata from a bounded JPEG/TIFF header.
///
/// The reader never throws: malformed containers, corrupt orientation, or
/// values outside the supplied prefix leave only the affected fields null.
/// Vertical (0x0112) and GPS fields are parsed from the same header without
/// logging their values.
PhotoExifMetadata? readPhotoExifMetadata(Uint8List bytes) {
  try {
    final location = _locateTiff(bytes);
    final frame = _locateJpegFrame(bytes);
    if (location != null) {
      return _TiffMetadataReader(
        bytes,
        location.start,
        location.bigEndian,
      ).read(fallbackWidth: frame?.width, fallbackHeight: frame?.height);
    }
    if (frame == null) return null;
    return PhotoExifMetadata(
      pixelWidth: frame.width,
      pixelHeight: frame.height,
    );
  } catch (_) {
    return null;
  }
}

final class _JpegFrame {
  const _JpegFrame(this.width, this.height);

  final int width;
  final int height;
}

final class _TiffLocation {
  const _TiffLocation(this.start, this.bigEndian);

  final int start;
  final bool bigEndian;
}

const _exifSignature = [0x45, 0x78, 0x69, 0x66, 0x00, 0x00];
const _maxIfdEntries = 512;
const _maxValueCount = 4096;
const _maxStringBytes = 256;

const _typeSizes = <int, int>{
  1: 1,
  2: 1,
  3: 2,
  4: 4,
  5: 8,
  6: 1,
  7: 1,
  8: 2,
  9: 4,
  10: 8,
  11: 4,
  12: 8,
  13: 4,
};

_TiffLocation? _locateTiff(Uint8List bytes) {
  if (bytes.length >= 8 && _isTiffHeader(bytes, 0)) {
    return _TiffLocation(0, bytes[0] == 0x4d);
  }
  if (bytes.length < 4 || bytes[0] != 0xff || bytes[1] != 0xd8) return null;
  var position = 2;
  for (var segment = 0; segment < 256; segment++) {
    if (position + 2 > bytes.length) return null;
    if (bytes[position] != 0xff) return null;
    var markerPosition = position + 1;
    while (markerPosition < bytes.length && bytes[markerPosition] == 0xff) {
      markerPosition++;
    }
    if (markerPosition >= bytes.length) return null;
    final marker = bytes[markerPosition];
    if (marker == 0xda || marker == 0xd9) return null;
    if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      position = markerPosition + 1;
      continue;
    }
    if (markerPosition + 3 > bytes.length) return null;
    final length = bytes[markerPosition + 1] << 8 | bytes[markerPosition + 2];
    if (length < 2) return null;
    final payload = markerPosition + 3;
    if (marker == 0xe1 &&
        _matchesExifSignature(bytes, payload) &&
        _isTiffHeader(bytes, payload + _exifSignature.length)) {
      final start = payload + _exifSignature.length;
      return _TiffLocation(start, bytes[start] == 0x4d);
    }
    final next = markerPosition + 1 + length;
    if (next > bytes.length || next <= payload) return null;
    position = next;
  }
  return null;
}

_JpegFrame? _locateJpegFrame(Uint8List bytes) {
  if (bytes.length < 4 || bytes[0] != 0xff || bytes[1] != 0xd8) return null;
  var position = 2;
  for (var segment = 0; segment < 4096; segment++) {
    if (position >= bytes.length || bytes[position] != 0xff) return null;
    var markerPosition = position + 1;
    while (markerPosition < bytes.length && bytes[markerPosition] == 0xff) {
      markerPosition++;
    }
    if (markerPosition >= bytes.length) return null;
    final marker = bytes[markerPosition];
    if (marker == 0xda || marker == 0xd9) return null;
    if (marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) {
      position = markerPosition + 1;
      continue;
    }
    if (markerPosition + 3 > bytes.length) return null;
    final length = bytes[markerPosition + 1] << 8 | bytes[markerPosition + 2];
    if (length < 2) return null;
    final payload = markerPosition + 3;
    final end = markerPosition + 1 + length;
    if (end > bytes.length || end <= payload) return null;
    if (_isStartOfFrame(marker)) {
      if (length < 8 || payload + 5 > end) return null;
      final height = bytes[payload + 1] << 8 | bytes[payload + 2];
      final width = bytes[payload + 3] << 8 | bytes[payload + 4];
      if (width <= 0 || height <= 0 || width > 200000 || height > 200000) {
        return null;
      }
      return _JpegFrame(width, height);
    }
    position = end;
  }
  return null;
}

bool _isStartOfFrame(int marker) =>
    marker >= 0xc0 &&
    marker <= 0xcf &&
    marker != 0xc4 &&
    marker != 0xc8 &&
    marker != 0xcc;

bool _isTiffHeader(Uint8List bytes, int start) {
  if (start < 0 || start + 8 > bytes.length) return false;
  final little =
      bytes[start] == 0x49 &&
      bytes[start + 1] == 0x49 &&
      bytes[start + 2] == 0x2a &&
      bytes[start + 3] == 0x00;
  final big =
      bytes[start] == 0x4d &&
      bytes[start + 1] == 0x4d &&
      bytes[start + 2] == 0x00 &&
      bytes[start + 3] == 0x2a;
  return little || big;
}

bool _matchesExifSignature(Uint8List bytes, int offset) {
  if (offset < 0 || offset + _exifSignature.length > bytes.length) {
    return false;
  }
  for (var i = 0; i < _exifSignature.length; i++) {
    if (bytes[offset + i] != _exifSignature[i]) return false;
  }
  return true;
}

final class _IfdEntry {
  const _IfdEntry(this.tag, this.type, this.count, this.valueOffset);

  final int tag;
  final int type;
  final int count;
  final int valueOffset;
}

final class _TiffMetadataReader {
  _TiffMetadataReader(this.bytes, this.base, this.bigEndian)
    : _view = ByteData.sublistView(bytes);

  final Uint8List bytes;
  final int base;
  final bool bigEndian;
  final ByteData _view;

  Endian get _endian => bigEndian ? Endian.big : Endian.little;

  bool _inBounds(int start, int length) =>
      start >= 0 && length >= 0 && start + length <= bytes.length;

  int? _u16(int offset) =>
      _inBounds(offset, 2) ? _view.getUint16(offset, _endian) : null;

  int? _u32(int offset) =>
      _inBounds(offset, 4) ? _view.getUint32(offset, _endian) : null;

  int? _i32(int offset) =>
      _inBounds(offset, 4) ? _view.getInt32(offset, _endian) : null;

  PhotoExifMetadata read({int? fallbackWidth, int? fallbackHeight}) {
    if (_u16(base + 2) != 42) return const PhotoExifMetadata();
    final ifd0Offset = _u32(base + 4);
    if (ifd0Offset == null || ifd0Offset == 0) {
      return const PhotoExifMetadata();
    }
    final ifd0 = _readIfd(ifd0Offset) ?? const <int, _IfdEntry>{};
    final exifOffset = _pointer(ifd0[0x8769]);
    final exif = exifOffset == null
        ? const <int, _IfdEntry>{}
        : _readIfd(exifOffset) ?? const <int, _IfdEntry>{};
    final gpsOffset = _pointer(ifd0[0x8825]);
    final gps = gpsOffset == null
        ? const <int, _IfdEntry>{}
        : _readIfd(gpsOffset) ?? const <int, _IfdEntry>{};

    final orientation = _shortValue(ifd0[0x0112]) ?? _shortValue(exif[0x0112]);
    final validOrientation =
        orientation != null && orientation >= 1 && orientation <= 8
        ? orientation
        : null;
    final ifdWidth = _dimension(ifd0[0x0100]);
    final ifdHeight = _dimension(ifd0[0x0101]);
    final exifWidth = _dimension(exif[0xa002]);
    final exifHeight = _dimension(exif[0xa003]);
    final exifResolution = exifWidth != null && exifHeight != null;
    final ifdResolution = ifdWidth != null && ifdHeight != null;
    final width = exifResolution
        ? exifWidth
        : ifdResolution
        ? ifdWidth
        : fallbackWidth;
    final height = exifResolution
        ? exifHeight
        : ifdResolution
        ? ifdHeight
        : fallbackHeight;
    final hasResolution = width != null && height != null;

    final dateTime = _parseExifDate(_ascii(ifd0[0x0132]));
    final capturedAt =
        _parseExifDate(_ascii(exif[0x9003])) ??
        _parseExifDate(_ascii(exif[0x9004])) ??
        dateTime;
    final (latitude, longitude) = _readGps(gps);
    final focalLength = _positiveRational(exif[0x920a], 2000);
    final aperture = _positiveRational(exif[0x829d], 1000);
    final exposureSeconds = _positiveRational(exif[0x829a], 86400);
    final iso = _shortOrLong(exif[0x8827]);
    final exposureBias = _signedRational(exif[0x9204], 40);

    return PhotoExifMetadata(
      cameraMake: _ascii(ifd0[0x010f]),
      cameraModel: _ascii(ifd0[0x0110]),
      lensModel: _ascii(exif[0xa434]),
      capturedAt: capturedAt,
      orientation: validOrientation,
      focalLengthMm: focalLength,
      apertureNumber: aperture,
      exposureTimeSeconds: exposureSeconds,
      iso: iso != null && iso > 0 && iso <= 10_000_000 ? iso : null,
      exposureMode: _shortValue(exif[0x8822]),
      exposureCompensationEv: exposureBias,
      meteringMode: _shortValue(exif[0x9207]),
      whiteBalance: _shortValue(exif[0xa403]),
      flash: _shortValue(exif[0x9209]),
      pixelWidth: hasResolution ? width : null,
      pixelHeight: hasResolution ? height : null,
      latitude: latitude,
      longitude: longitude,
    );
  }

  Map<int, _IfdEntry>? _readIfd(int relativeOffset) {
    if (relativeOffset <= 0) return null;
    final start = base + relativeOffset;
    final count = _u16(start);
    if (count == null || count == 0) return null;
    if (count > _maxIfdEntries) return null;
    final entries = <int, _IfdEntry>{};
    for (var i = 0; i < count; i++) {
      final entryOffset = start + 2 + i * 12;
      if (entryOffset + 12 > bytes.length) break;
      final tag = _u16(entryOffset);
      final type = _u16(entryOffset + 2);
      final valueCount = _u32(entryOffset + 4);
      if (tag == null || type == null || valueCount == null) continue;
      final typeSize = _typeSizes[type];
      if (typeSize == null || valueCount <= 0 || valueCount > _maxValueCount) {
        continue;
      }
      final total = typeSize * valueCount;
      int valueOffset;
      if (total <= 4) {
        valueOffset = entryOffset + 8;
      } else {
        final relativeValue = _u32(entryOffset + 8);
        if (relativeValue == null) continue;
        valueOffset = base + relativeValue;
        if (!_inBounds(valueOffset, total)) continue;
      }
      entries.putIfAbsent(
        tag,
        () => _IfdEntry(tag, type, valueCount, valueOffset),
      );
    }
    return entries;
  }

  int? _pointer(_IfdEntry? entry) {
    if (entry == null || (entry.type != 4 && entry.type != 13)) return null;
    if (entry.count < 1) return null;
    return _u32(entry.valueOffset);
  }

  int? _shortValue(_IfdEntry? entry) {
    if (entry == null || entry.type != 3 || entry.count < 1) return null;
    return _u16(entry.valueOffset);
  }

  int? _shortOrLong(_IfdEntry? entry) {
    if (entry == null || entry.count < 1) return null;
    if (entry.type == 3) return _u16(entry.valueOffset);
    if (entry.type == 4) return _u32(entry.valueOffset);
    return null;
  }

  int? _dimension(_IfdEntry? entry) {
    final value = _shortOrLong(entry);
    if (value == null || value <= 0 || value > 200000) return null;
    return value;
  }

  String? _ascii(_IfdEntry? entry) {
    if (entry == null || entry.type != 2 || entry.count < 1) return null;
    if (!_inBounds(entry.valueOffset, entry.count)) return null;
    final length = math.min(entry.count, _maxStringBytes);
    final slice = Uint8List.sublistView(
      bytes,
      entry.valueOffset,
      entry.valueOffset + length,
    );
    final end = slice.indexOf(0);
    final text = latin1.decode(
      end < 0 ? slice : Uint8List.sublistView(slice, 0, end),
      allowInvalid: true,
    );
    final cleaned = String.fromCharCodes(
      text.codeUnits.where((code) => code >= 0x20 && code != 0x7f),
    ).trim();
    return cleaned.isEmpty ? null : cleaned;
  }

  double? _positiveRational(_IfdEntry? entry, double max) {
    final value = _rational(entry, signed: false);
    if (value == null || !value.isFinite || value <= 0 || value > max) {
      return null;
    }
    return value;
  }

  double? _signedRational(_IfdEntry? entry, double maxMagnitude) {
    final value = _rational(entry, signed: true);
    if (value == null || !value.isFinite || value.abs() > maxMagnitude) {
      return null;
    }
    return value;
  }

  double? _rational(_IfdEntry? entry, {required bool signed}) {
    if (entry == null || entry.count < 1) return null;
    if (entry.type != 5 && !(signed && entry.type == 10)) return null;
    if (!_inBounds(entry.valueOffset, 8)) return null;
    final isSigned = entry.type == 10;
    final numerator = isSigned
        ? _i32(entry.valueOffset)
        : _u32(entry.valueOffset);
    final denominator = isSigned
        ? _i32(entry.valueOffset + 4)
        : _u32(entry.valueOffset + 4);
    if (numerator == null || denominator == null || denominator == 0) {
      return null;
    }
    return numerator / denominator;
  }

  (double?, double?) _readGps(Map<int, _IfdEntry> gps) {
    if (gps.isEmpty) return (null, null);
    final latitude = _gpsCoordinate(
      gps[0x0002],
      gps[0x0001],
      positiveRef: 'N',
      negativeRef: 'S',
      maxDegrees: 90,
    );
    final longitude = _gpsCoordinate(
      gps[0x0004],
      gps[0x0003],
      positiveRef: 'E',
      negativeRef: 'W',
      maxDegrees: 180,
    );
    if (latitude == null || longitude == null) return (null, null);
    return (latitude, longitude);
  }

  double? _gpsCoordinate(
    _IfdEntry? valueEntry,
    _IfdEntry? refEntry, {
    required String positiveRef,
    required String negativeRef,
    required double maxDegrees,
  }) {
    if (valueEntry == null || valueEntry.type != 5 || valueEntry.count < 3) {
      return null;
    }
    if (!_inBounds(valueEntry.valueOffset, 24)) return null;
    final components = <double>[];
    for (var i = 0; i < 3; i++) {
      final numerator = _u32(valueEntry.valueOffset + i * 8);
      final denominator = _u32(valueEntry.valueOffset + i * 8 + 4);
      if (numerator == null || denominator == null || denominator == 0) {
        return null;
      }
      final component = numerator / denominator;
      if (!component.isFinite || component < 0) return null;
      components.add(component);
    }
    final degrees = components[0];
    final minutes = components[1];
    final seconds = components[2];
    if (minutes >= 60 || seconds >= 60) return null;
    if (degrees > maxDegrees) return null;
    final total = degrees + minutes / 60 + seconds / 3600;
    if (!total.isFinite || total < 0 || total > maxDegrees) return null;
    final ref = _ascii(refEntry)?.toUpperCase();
    if (ref == negativeRef) return -total;
    if (ref == positiveRef) return total;
    return null;
  }
}

DateTime? _parseExifDate(String? value) {
  if (value == null) return null;
  final match = RegExp(
    r'^(\d{4})[:\-](\d{2})[:\-](\d{2})(?:[ T](\d{2}):(\d{2})(?::(\d{2}))?)?',
  ).firstMatch(value.trim());
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final hour = int.tryParse(match.group(4) ?? '0') ?? 0;
  final minute = int.tryParse(match.group(5) ?? '0') ?? 0;
  final second = int.tryParse(match.group(6) ?? '0') ?? 0;
  if (year < 1900 ||
      year > 2200 ||
      month < 1 ||
      month > 12 ||
      day < 1 ||
      day > 31 ||
      hour < 0 ||
      hour > 23 ||
      minute < 0 ||
      minute > 59 ||
      second < 0 ||
      second > 59) {
    return null;
  }
  final parsed = DateTime(year, month, day, hour, minute, second);
  if (parsed.year != year ||
      parsed.month != month ||
      parsed.day != day ||
      parsed.hour != hour ||
      parsed.minute != minute ||
      parsed.second != second) {
    return null;
  }
  return parsed;
}
