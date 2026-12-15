import 'dart:convert';
import 'dart:typed_data';

/// Sanitized, synthetic EXIF fixtures for parser and preview tests.
///
/// Values resemble a real Sony ZV-E10 shot but contain no personal data.
enum FixtureEndian { little, big }

final class TiffTag {
  const TiffTag(this.tag, this.type, this.value);

  const TiffTag.ascii(this.tag, String this.value) : type = 2;
  const TiffTag.short(this.tag, int this.value) : type = 3;
  const TiffTag.long(this.tag, int this.value) : type = 4;
  const TiffTag.rational(this.tag, List<(int, int)> this.value) : type = 5;
  const TiffTag.sRational(this.tag, List<(int, int)> this.value) : type = 10;

  final int tag;
  final int type;
  final Object value;
}

final class _EncodedTag {
  _EncodedTag(this.tag, this.type, this.bytes, this.count);

  final int tag;
  final int type;
  final Uint8List bytes;
  final int count;
}

Uint8List _encodeAscii(String value) {
  final bytes = utf8.encode(value);
  return Uint8List.fromList([...bytes, 0]);
}

_EncodedTag _encodeTag(TiffTag tag, FixtureEndian endian) {
  final order = endian == FixtureEndian.big ? Endian.big : Endian.little;
  switch (tag.type) {
    case 2:
      final value = tag.value as String;
      final bytes = _encodeAscii(value);
      return _EncodedTag(tag.tag, tag.type, bytes, bytes.length);
    case 3:
      final values = tag.value is List<int>
          ? tag.value as List<int>
          : [tag.value as int];
      final data = ByteData(values.length * 2);
      for (var i = 0; i < values.length; i++) {
        data.setUint16(i * 2, values[i], order);
      }
      return _EncodedTag(
        tag.tag,
        tag.type,
        data.buffer.asUint8List(),
        values.length,
      );
    case 4:
      final values = tag.value is List<int>
          ? tag.value as List<int>
          : [tag.value as int];
      final data = ByteData(values.length * 4);
      for (var i = 0; i < values.length; i++) {
        data.setUint32(i * 4, values[i], order);
      }
      return _EncodedTag(
        tag.tag,
        tag.type,
        data.buffer.asUint8List(),
        values.length,
      );
    case 5:
    case 10:
      final values = (tag.value as List<(int, int)>);
      final data = ByteData(values.length * 8);
      for (var i = 0; i < values.length; i++) {
        final (numerator, denominator) = values[i];
        if (tag.type == 10) {
          data.setInt32(i * 8, numerator, order);
          data.setInt32(i * 8 + 4, denominator, order);
        } else {
          data.setUint32(i * 8, numerator, order);
          data.setUint32(i * 8 + 4, denominator, order);
        }
      }
      return _EncodedTag(
        tag.tag,
        tag.type,
        data.buffer.asUint8List(),
        values.length,
      );
    default:
      throw ArgumentError.value(tag.type, 'type', 'Unsupported fixture type');
  }
}

int _align2(int offset) => offset.isOdd ? offset + 1 : offset;

/// Builds a TIFF container with IFD0 plus optional Exif and GPS sub-IFDs.
Uint8List buildTiff({
  FixtureEndian endian = FixtureEndian.little,
  required List<TiffTag> ifd0,
  List<TiffTag> exif = const [],
  List<TiffTag> gps = const [],
}) {
  final order = endian == FixtureEndian.big ? Endian.big : Endian.little;
  final ifd0Tags = [...ifd0];
  final exifTags = [...exif];
  final gpsTags = [...gps];
  const ifd0Offset = 8;
  int ifdSize(int count) => 2 + count * 12 + 4;
  final exifOffset =
      ifd0Offset +
      ifdSize(ifd0Tags.length + (exif.isEmpty ? 0 : 1) + (gps.isEmpty ? 0 : 1));
  final gpsOffset = exifOffset + (exif.isEmpty ? 0 : ifdSize(exifTags.length));
  final dataStart = gpsOffset + (gps.isEmpty ? 0 : ifdSize(gpsTags.length));
  if (exifTags.isNotEmpty) {
    ifd0Tags.add(TiffTag.long(0x8769, exifOffset));
  }
  if (gpsTags.isNotEmpty) {
    ifd0Tags.add(TiffTag.long(0x8825, gpsOffset));
  }
  final encodedIfd0 = ifd0Tags.map((tag) => _encodeTag(tag, endian)).toList();
  final encodedExif = exifTags.map((tag) => _encodeTag(tag, endian)).toList();
  final encodedGps = gpsTags.map((tag) => _encodeTag(tag, endian)).toList();

  var cursor = dataStart;
  final offsets = <_EncodedTag, int>{};
  void place(List<_EncodedTag> tags) {
    for (final tag in tags) {
      if (tag.bytes.length > 4) {
        cursor = _align2(cursor);
        offsets[tag] = cursor;
        cursor += tag.bytes.length;
      }
    }
  }

  place(encodedIfd0);
  place(encodedExif);
  place(encodedGps);

  final bytes = Uint8List(cursor);
  final view = ByteData.sublistView(bytes);
  bytes[0] = endian == FixtureEndian.big ? 0x4d : 0x49;
  bytes[1] = endian == FixtureEndian.big ? 0x4d : 0x49;
  view
    ..setUint16(2, 42, order)
    ..setUint32(4, ifd0Offset, order);

  void writeIfd(int offset, List<_EncodedTag> tags) {
    view.setUint16(offset, tags.length, order);
    var entry = offset + 2;
    for (final tag in tags) {
      view
        ..setUint16(entry, tag.tag, order)
        ..setUint16(entry + 2, tag.type, order)
        ..setUint32(entry + 4, tag.count, order);
      if (tag.bytes.length <= 4) {
        bytes.setRange(entry + 8, entry + 12, const [0, 0, 0, 0]);
        bytes.setRange(entry + 8, entry + 8 + tag.bytes.length, tag.bytes);
      } else {
        final dataOffset = offsets[tag]!;
        view.setUint32(entry + 8, dataOffset, order);
        bytes.setRange(dataOffset, dataOffset + tag.bytes.length, tag.bytes);
      }
      entry += 12;
    }
    view.setUint32(entry, 0, order);
  }

  writeIfd(ifd0Offset, encodedIfd0);
  if (encodedExif.isNotEmpty) writeIfd(exifOffset, encodedExif);
  if (encodedGps.isNotEmpty) writeIfd(gpsOffset, encodedGps);
  return bytes;
}

/// Wraps TIFF bytes in a JPEG APP1 Exif segment.
Uint8List wrapJpegExif(
  Uint8List tiff, {
  bool leadingApp0 = false,
  int? declaredApp1Length,
  bool includeEoi = true,
}) {
  final payload = <int>[...'Exif'.codeUnits, 0, 0, ...tiff];
  final app1Length = declaredApp1Length ?? payload.length + 2;
  return Uint8List.fromList([
    0xff,
    0xd8,
    if (leadingApp0) ...[
      0xff,
      0xe0,
      0x00,
      0x10,
      ...'JFIF'.codeUnits,
      0,
      1,
      1,
      0,
      0,
      1,
      0,
      1,
      0,
      0,
    ],
    0xff,
    0xe1,
    (app1Length >> 8) & 0xff,
    app1Length & 0xff,
    ...payload,
    if (includeEoi) ...[0xff, 0xd9],
  ]);
}

List<TiffTag> standardIfd0({
  String make = 'SONY',
  String model = 'ILCE-6400',
  int? orientation = 1,
  int? imageWidth,
  int? imageHeight,
  String? dateTime,
}) => [
  TiffTag.ascii(0x010f, make),
  TiffTag.ascii(0x0110, model),
  if (orientation != null) TiffTag.short(0x0112, orientation),
  if (imageWidth != null) TiffTag.long(0x0100, imageWidth),
  if (imageHeight != null) TiffTag.long(0x0101, imageHeight),
  if (dateTime != null) TiffTag.ascii(0x0132, dateTime),
];

List<TiffTag> standardExif({
  String? dateTimeOriginal = '2026:11:12 16:32:00',
  (int, int)? exposureTime = (1, 250),
  (int, int)? fNumber = (8, 1),
  int? exposureProgram = 3,
  int? iso = 200,
  (int, int)? exposureBias = (-1, 3),
  int? meteringMode = 5,
  int? flash = 0,
  (int, int)? focalLength = (35, 1),
  int? whiteBalance = 0,
  String? lensMake,
  String? lensModel = 'E 16-50mm F3.5-5.6 OSS',
  int? pixelWidth = 6000,
  int? pixelHeight = 4000,
}) => [
  if (dateTimeOriginal != null) TiffTag.ascii(0x9003, dateTimeOriginal),
  if (exposureTime != null) TiffTag.rational(0x829a, [exposureTime]),
  if (fNumber != null) TiffTag.rational(0x829d, [fNumber]),
  if (exposureProgram != null) TiffTag.short(0x8822, exposureProgram),
  if (iso != null) TiffTag.short(0x8827, iso),
  if (exposureBias != null) TiffTag.sRational(0x9204, [exposureBias]),
  if (meteringMode != null) TiffTag.short(0x9207, meteringMode),
  if (flash != null) TiffTag.short(0x9209, flash),
  if (focalLength != null) TiffTag.rational(0x920a, [focalLength]),
  if (whiteBalance != null) TiffTag.short(0xa403, whiteBalance),
  if (lensMake != null) TiffTag.ascii(0xa433, lensMake),
  if (lensModel != null) TiffTag.ascii(0xa434, lensModel),
  if (pixelWidth != null) TiffTag.long(0xa002, pixelWidth),
  if (pixelHeight != null) TiffTag.long(0xa003, pixelHeight),
];

List<TiffTag> standardGps({
  String latitudeRef = 'N',
  List<(int, int)>? latitude,
  String longitudeRef = 'E',
  List<(int, int)>? longitude,
}) => [
  TiffTag.ascii(0x0001, latitudeRef),
  TiffTag.rational(0x0002, latitude ?? [(46, 1), (41, 1), (3948, 100)]),
  TiffTag.ascii(0x0003, longitudeRef),
  TiffTag.rational(0x0004, longitude ?? [(12, 1), (5, 1), (744, 100)]),
];

/// Realistic sanitized JPEG with shooting, original-size, and GPS EXIF.
Uint8List realisticJpegExif({
  FixtureEndian endian = FixtureEndian.little,
  bool leadingApp0 = false,
}) {
  final tiff = buildTiff(
    endian: endian,
    ifd0: standardIfd0(),
    exif: standardExif(),
    gps: standardGps(),
  );
  return wrapJpegExif(tiff, leadingApp0: leadingApp0);
}
