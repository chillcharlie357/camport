import 'dart:math' as math;
import 'dart:typed_data';

import '../domain/models/camera_file.dart';
import '../domain/ports/preview_range_source.dart';
import 'exif_orientation.dart';

typedef EmbeddedPreview = ({Uint8List bytes, int orientation});
typedef PreviewRangeObserver = void Function(Duration elapsed);
typedef _Location = ({int offset, int length});
typedef _JpegCandidates = ({_Location? mpf, _Location? exif});
typedef EmbeddedJpegScan = ({
  List<({int offset, int length})> locations,
  int? requiredBytes,
});

enum _TiffStatus { found, invalid, needMore }

final class _TiffParseResult {
  const _TiffParseResult._(this.status, {this.location, this.requiredBytes});

  const _TiffParseResult.found(_Location location)
    : this._(_TiffStatus.found, location: location);

  const _TiffParseResult.invalid() : this._(_TiffStatus.invalid);

  const _TiffParseResult.needMore(int requiredBytes)
    : this._(_TiffStatus.needMore, requiredBytes: requiredBytes);

  final _TiffStatus status;
  final _Location? location;
  final int? requiredBytes;
}

final class EmbeddedPreviewReader {
  EmbeddedPreviewReader(this.source, {this.onRange, this.isNeeded});

  static const maxBytes = 2 * 1024 * 1024;
  static const chunkSize = 256 * 1024;
  static const _headSize = 8192;
  static const _jpegPrefixSize = 128 * 1024;
  final PreviewRangeSource source;
  final PreviewRangeObserver? onRange;
  final bool Function()? isNeeded;

  static int? rawPreviewEnd(Uint8List head) {
    final location = _tiffPreview(head);
    if (location == null || location.offset < 8 || location.length < 4) {
      return null;
    }
    return location.offset + location.length;
  }

  /// Locates an embedded JPEG preview inside a prefix already read from the
  /// start of the file. This lets a camera that only supports offset-0 reads
  /// fetch the complete preview in one request instead of growing the prefix
  /// chunk by chunk.
  static ({int offset, int length})? jpegPreviewLocation(Uint8List prefix) {
    final locations = scanJpegPrefix(prefix).locations;
    return locations.isEmpty ? null : locations.first;
  }

  /// Scans a JPEG prefix from the start of the file and returns all syntactically
  /// valid embedded-preview candidates (MPF before Exif). When the prefix ends
  /// inside a segment or TIFF structure, [EmbeddedJpegScan.requiredBytes] is the
  /// minimum prefix length needed to continue as long as no candidate was found.
  static EmbeddedJpegScan scanJpegPrefix(Uint8List prefix) {
    if (prefix.length < 2) {
      return (locations: const [], requiredBytes: 2);
    }
    if (prefix[0] != 0xff || prefix[1] != 0xd8) {
      return (locations: const [], requiredBytes: null);
    }
    if (prefix.length < 4) {
      return (locations: const [], requiredBytes: 4);
    }
    final mpf = <_Location>[];
    final exif = <_Location>[];
    var position = 2;
    for (var segment = 0; segment < 64; segment++) {
      if (position + 4 > prefix.length) {
        return (locations: _locations(mpf, exif), requiredBytes: position + 4);
      }
      if (prefix[position] != 0xff) break;
      final marker = prefix[position + 1];
      if (marker == 0xda || marker == 0xd9) break;
      final size = prefix[position + 2] * 256 + prefix[position + 3];
      if (size < 2) break;
      final end = position + 2 + size;
      final payload = position + 4;
      if (end < payload) break;

      if (marker == 0xe2 && size >= 14) {
        if (payload + 4 > prefix.length) {
          if (end > prefix.length) {
            return (
              locations: _locations(mpf, exif),
              requiredBytes: payload + 4,
            );
          }
        } else {
          final signature = ByteData.sublistView(prefix).getUint32(payload);
          if (signature == 0x4d504600) {
            final start = payload + 4;
            final availableEnd = math.min(end, prefix.length);
            if (start >= availableEnd) {
              if (end > prefix.length) {
                return (
                  locations: _locations(mpf, exif),
                  requiredBytes: start + 8,
                );
              }
            } else {
              final parsed = _parseTiff(
                Uint8List.sublistView(prefix, start, availableEnd),
                mpf: true,
                truncated: end > prefix.length,
              );
              if (parsed.status == _TiffStatus.needMore) {
                return (
                  locations: _locations(mpf, exif),
                  requiredBytes: start + (parsed.requiredBytes ?? 8),
                );
              }
              final found = parsed.location;
              if (found != null &&
                  found.offset >= 8 &&
                  found.length >= 4 &&
                  start + found.offset >= end) {
                mpf.add((offset: start + found.offset, length: found.length));
              }
            }
          }
        }
      } else if (marker == 0xe1 && size >= 16) {
        if (payload + 4 > prefix.length) {
          if (end > prefix.length) {
            return (
              locations: _locations(mpf, exif),
              requiredBytes: payload + 4,
            );
          }
        } else {
          final signature = ByteData.sublistView(prefix).getUint32(payload);
          if (signature == 0x45786966) {
            if (payload + 6 > prefix.length) {
              if (end > prefix.length) {
                return (
                  locations: _locations(mpf, exif),
                  requiredBytes: payload + 6,
                );
              }
            } else if (prefix[payload + 4] == 0 && prefix[payload + 5] == 0) {
              final start = payload + 6;
              final availableEnd = math.min(end, prefix.length);
              if (start >= availableEnd) {
                if (end > prefix.length) {
                  return (
                    locations: _locations(mpf, exif),
                    requiredBytes: start + 8,
                  );
                }
              } else {
                final parsed = _parseTiff(
                  Uint8List.sublistView(prefix, start, availableEnd),
                  exif: true,
                  truncated: end > prefix.length,
                );
                if (parsed.status == _TiffStatus.needMore) {
                  return (
                    locations: _locations(mpf, exif),
                    requiredBytes: start + (parsed.requiredBytes ?? 8),
                  );
                }
                final found = parsed.location;
                if (found != null &&
                    found.offset >= 8 &&
                    found.length >= 4 &&
                    start + found.offset + found.length <= end) {
                  exif.add((
                    offset: start + found.offset,
                    length: found.length,
                  ));
                }
              }
            }
          }
        }
      }

      if (end > prefix.length) {
        return (locations: _locations(mpf, exif), requiredBytes: end);
      }
      position = end;
    }
    return (locations: _locations(mpf, exif), requiredBytes: null);
  }

  Future<EmbeddedPreview?> read(CameraFile file) async {
    final raw = file.format == CameraFileFormat.raw;
    if (!raw && file.format != CameraFileFormat.jpeg) return null;
    var remaining = math.min(maxBytes, file.byteLength ~/ 4);
    if (remaining < 512) return null;
    final prefixOnly =
        source is PreviewPrefixCapability &&
        (source as PreviewPrefixCapability).previewRequiresPrefixRead;
    final readRange = source.openPreviewRanges(file, isNeeded: isNeeded);
    Future<Uint8List?> range(int offset, int length) async {
      if (isNeeded?.call() == false ||
          offset < 0 ||
          length < 1 ||
          length > remaining ||
          offset + length > file.byteLength) {
        return null;
      }
      remaining -= length;
      final watch = Stopwatch()..start();
      try {
        final bytes = await readRange(offset, length);
        if (isNeeded?.call() == false) return null;
        return bytes?.length == length ? bytes : null;
      } finally {
        onRange?.call(watch.elapsed);
      }
    }

    final headSize = prefixOnly && !raw ? _jpegPrefixSize : _headSize;
    final head = await range(0, math.min(headSize, remaining));
    if (head == null) return null;
    final available = head;
    final locations = <_Location>[];
    if (raw) {
      final location = _tiffPreview(head);
      if (location != null) locations.add(location);
    } else if (prefixOnly) {
      locations.addAll(scanJpegPrefix(head).locations);
    } else {
      final candidates = await _jpegPreview(head, range);
      if (candidates.mpf != null) locations.add(candidates.mpf!);
      if (candidates.exif != null) locations.add(candidates.exif!);
    }
    for (final location in locations) {
      if (location.offset < 8 ||
          location.length < 4 ||
          location.offset > file.byteLength - location.length) {
        continue;
      }
      final start = location.offset;
      final length = location.length;
      if (prefixOnly &&
          start + length > head.length &&
          start + length > remaining) {
        continue;
      }
      final reused = start < available.length
          ? math.min(available.length - start, length)
          : 0;
      if (length - reused > remaining) continue;
      final image = Uint8List(length);
      if (reused > 0) image.setRange(0, reused, available, start);
      if (reused >= 2 && (image[0] != 0xff || image[1] != 0xd8)) continue;
      var copied = reused;
      var valid = true;
      while (copied < length) {
        final count = math.min(chunkSize, length - copied);
        final chunk = await range(start + copied, count);
        if (chunk == null) {
          valid = false;
          break;
        }
        image.setRange(copied, copied + count, chunk);
        copied += count;
        if (image[0] != 0xff || image[1] != 0xd8) {
          valid = false;
          break;
        }
      }
      if (!valid ||
          image[0] != 0xff ||
          image[1] != 0xd8 ||
          image[length - 2] != 0xff ||
          image.last != 0xd9) {
        continue;
      }
      return (bytes: image, orientation: readExifOrientation(head));
    }
    return null;
  }
}

Future<_JpegCandidates> _jpegPreview(
  Uint8List head,
  Future<Uint8List?> Function(int, int) range,
) async {
  if (head[0] != 0xff || head[1] != 0xd8) return (mpf: null, exif: null);
  var data = head;
  var base = 0;
  var position = 2;
  var seeks = 0;
  _Location? mpf;
  _Location? exif;
  for (var segment = 0; segment < 64; segment++) {
    if (position + 4 > data.length) {
      if (++seeks > 8) break;
      base += position;
      final next = await range(base, 8192);
      if (next == null) break;
      data = next;
      position = 0;
    }
    if (data[position] != 0xff) break;
    final marker = data[position + 1];
    if (marker == 0xda || marker == 0xd9) break;
    final size = data[position + 2] * 256 + data[position + 3];
    if (size < 2) break;
    final end = position + 2 + size;
    final payload = position + 4;
    if (payload > data.length) {
      position = end;
      continue;
    }
    final signature = payload + 4 <= data.length
        ? ByteData.sublistView(data).getUint32(payload)
        : 0;
    final found = _segmentCandidates(
      data,
      base: base,
      marker: marker,
      size: size,
      end: end,
      payload: payload,
      signature: signature,
    );
    mpf ??= found.mpf;
    exif ??= found.exif;
    position = end;
  }
  return (mpf: mpf, exif: exif);
}

_JpegCandidates _segmentCandidates(
  Uint8List data, {
  required int base,
  required int marker,
  required int size,
  required int end,
  required int payload,
  required int signature,
}) {
  if (marker == 0xe2 && size >= 14 && signature == 0x4d504600) {
    final start = payload + 4;
    if (start >= data.length) return (mpf: null, exif: null);
    final found = _tiffPreview(
      Uint8List.sublistView(data, start, math.min(end, data.length)),
      mpf: true,
    );
    if (found != null && start + found.offset >= end) {
      return (
        mpf: (offset: base + start + found.offset, length: found.length),
        exif: null,
      );
    }
  } else if (marker == 0xe1 &&
      size >= 16 &&
      signature == 0x45786966 &&
      payload + 6 <= data.length &&
      data[payload + 4] == 0 &&
      data[payload + 5] == 0) {
    final start = payload + 6;
    final found = _tiffPreview(
      Uint8List.sublistView(data, start, math.min(end, data.length)),
      exif: true,
    );
    if (found != null && start + found.offset + found.length <= end) {
      return (
        mpf: null,
        exif: (offset: base + start + found.offset, length: found.length),
      );
    }
  }
  return (mpf: null, exif: null);
}

_Location? _tiffPreview(Uint8List data, {bool mpf = false, bool exif = false}) {
  final parsed = _parseTiff(data, mpf: mpf, exif: exif, truncated: false);
  return parsed.status == _TiffStatus.found ? parsed.location : null;
}

List<({int offset, int length})> _locations(
  List<_Location> mpf,
  List<_Location> exif,
) => [
  for (final location in mpf)
    (offset: location.offset, length: location.length),
  for (final location in exif)
    (offset: location.offset, length: location.length),
];

_TiffParseResult _parseTiff(
  Uint8List data, {
  bool mpf = false,
  bool exif = false,
  required bool truncated,
}) {
  _TiffParseResult need(int bytes) => _TiffParseResult.needMore(bytes);
  const invalid = _TiffParseResult.invalid();
  if (data.length < 8) return truncated ? need(8) : invalid;
  final view = ByteData.sublistView(data);
  final order = view.getUint16(0);
  if (order != 0x4949 && order != 0x4d4d) return invalid;
  final endian = order == 0x4949 ? Endian.little : Endian.big;
  int short(int offset) => view.getUint16(offset, endian);
  int long(int offset) => view.getUint32(offset, endian);
  if (short(2) != 42) return invalid;
  var directory = long(4);
  for (var index = 0; index < 2; index++) {
    if (directory < 8) return invalid;
    if (directory + 2 > data.length) {
      return truncated ? need(directory + 2) : invalid;
    }
    final count = short(directory);
    final end = directory + 2 + count * 12;
    if (count > 512) return invalid;
    if (end + 4 > data.length) {
      return truncated ? need(end + 4) : invalid;
    }
    int? start;
    int? length;
    for (var pos = directory + 2; pos < end; pos += 12) {
      final tag = short(pos);
      final type = short(pos + 2);
      final units = long(pos + 4);
      final value = long(pos + 8);
      if (mpf) {
        if (tag != 0xb002 || type != 7) continue;
        if (units < 32 || units % 16 != 0 || value < end + 4) {
          return invalid;
        }
        if (value + units > data.length) {
          return truncated ? need(value + units) : invalid;
        }
        for (var entry = value + 16; entry < value + units; entry += 16) {
          final kind = long(entry) & 0x07ffffff;
          if (kind >= 0x010001 && kind <= 0x010005) {
            return _TiffParseResult.found((
              offset: long(entry + 8),
              length: long(entry + 4),
            ));
          }
        }
        return invalid;
      }
      if (units != 1 || type != 4) continue;
      if (tag == 0x0201) start = value;
      if (tag == 0x0202) length = value;
    }
    if ((!exif || index == 1) &&
        start != null &&
        start >= end + 4 &&
        length != null) {
      return _TiffParseResult.found((offset: start, length: length));
    }
    if (mpf) break;
    directory = long(end);
  }
  return invalid;
}
