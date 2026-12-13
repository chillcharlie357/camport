import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:camport/data/exif_orientation.dart';

Uint8List encodedJpeg(int orientation) {
  final image = img.Image(width: 16, height: 12);
  image.exif.imageIfd.orientation = orientation;
  return img.encodeJpg(image);
}

Uint8List tiff(int orientation, {required bool bigEndian}) {
  final order = bigEndian ? Endian.big : Endian.little;
  final data = ByteData(8 + 2 + 12 + 4);
  data
    ..setUint8(0, bigEndian ? 0x4d : 0x49)
    ..setUint8(1, bigEndian ? 0x4d : 0x49)
    ..setUint16(2, 42, order)
    ..setUint32(4, 8, order)
    ..setUint16(8, 1, order)
    ..setUint16(10, 0x0112, order)
    ..setUint16(12, 3, order)
    ..setUint32(14, 1, order)
    ..setUint16(18, orientation, order)
    ..setUint32(22, 0, order);
  return data.buffer.asUint8List();
}

/// Reproduces a Sony JPEG: EXIF APP1 declares a segment larger than the head
/// we fetched, but the orientation entry sits at the very front.
Uint8List jpegWithTruncatedExif(int orientation, {int segmentLength = 0x4000}) {
  final exif = <int>[
    ...'Exif'.codeUnits,
    0,
    0,
    ...tiff(orientation, bigEndian: false),
  ];
  return Uint8List.fromList([
    0xff,
    0xd8,
    0xff,
    0xe1,
    (segmentLength >> 8) & 0xff,
    segmentLength & 0xff,
    ...exif,
  ]);
}

void main() {
  test('reads orientation from a full encoded JPEG', () {
    expect(readExifOrientation(encodedJpeg(8)), 8);
    expect(readExifOrientation(encodedJpeg(1)), 1);
  });

  test('reads orientation from an EXIF APP1 larger than the fetched head', () {
    final head = jpegWithTruncatedExif(6);
    expect(head.length, lessThan(0x4000));
    expect(readExifOrientation(head), 6);
  });

  test('reads little-endian and big-endian TIFF/ARW orientation', () {
    expect(readExifOrientation(tiff(6, bigEndian: false)), 6);
    expect(readExifOrientation(tiff(3, bigEndian: true)), 3);
  });

  test('malformed and unsupported headers fall back to 1', () {
    expect(readExifOrientation(Uint8List(0)), 1);
    expect(readExifOrientation(Uint8List.fromList([0xff, 0xd8, 0xff])), 1);
    expect(readExifOrientation(Uint8List.fromList(List.filled(64, 0x41))), 1);
  });
}
