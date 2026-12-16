import 'dart:typed_data';

import 'package:camport/data/exif_metadata.dart';
import 'package:flutter_test/flutter_test.dart';

import 'exif_metadata_fixtures.dart';

Uint8List _jpegWithFrame(
  Uint8List jpeg, {
  required int width,
  required int height,
  int marker = 0xc0,
  bool includeFramePayload = true,
}) {
  final body = Uint8List.sublistView(jpeg, 2, jpeg.length - 2);
  final sofPayload = <int>[
    8,
    (height >> 8) & 0xff,
    height & 0xff,
    (width >> 8) & 0xff,
    width & 0xff,
    3,
    1,
    0x22,
    0,
    2,
    0x11,
    1,
    3,
    0x11,
    1,
  ];
  return Uint8List.fromList([
    0xff,
    0xd8,
    ...body,
    0xff,
    marker,
    0x00,
    0x11,
    if (includeFramePayload) ...sofPayload,
    0xff,
    0xd9,
  ]);
}

void main() {
  test('reads trusted shooting and original fields from JPEG EXIF', () {
    final metadata = readPhotoExifMetadata(realisticJpegExif());

    expect(metadata, isNotNull);
    expect(metadata!.cameraBodyLabel, 'SONY ILCE-6400');
    expect(metadata.lensLabel, 'E 16-50mm F3.5-5.6 OSS');
    expect(metadata.capturedAt, DateTime(2026, 11, 12, 16, 32));
    expect(metadata.orientation, 1);
    expect(metadata.focalLengthLabel, '35 mm');
    expect(metadata.apertureLabel, 'ƒ/8');
    expect(metadata.exposureTimeLabel, '1/250 s');
    expect(metadata.isoLabel, 'ISO 200');
    expect(metadata.exposureModeLabel, '光圈优先');
    expect(metadata.exposureCompensationLabel, '−0.3 EV');
    expect(metadata.meteringModeLabel, '多重测光');
    expect(metadata.whiteBalanceLabel, '自动');
    expect(metadata.flashLabel, '未闪光');
    expect(metadata.resolutionLabel, '6000 × 4000');
    expect(metadata.pixelCountLabel, '2400 万像素');
    expect(metadata.aspectRatioLabel, '3 : 2');
    expect(metadata.gpsLabel, '46.6943° N, 12.0854° E');
  });

  test('skips a preceding APP0 segment before EXIF APP1', () {
    final metadata = readPhotoExifMetadata(
      realisticJpegExif(leadingApp0: true),
    );
    expect(metadata?.focalLengthMm, 35);
    expect(metadata?.iso, 200);
  });

  test('reads JPEG frame dimensions when EXIF has no size tags', () {
    final tiff = buildTiff(
      ifd0: standardIfd0(),
      exif: standardExif(pixelWidth: null, pixelHeight: null),
    );
    final metadata = readPhotoExifMetadata(
      _jpegWithFrame(wrapJpegExif(tiff), width: 1600, height: 1067),
    );
    expect(metadata?.cameraBodyLabel, 'SONY ILCE-6400');
    expect(metadata?.pixelWidth, 1600);
    expect(metadata?.pixelHeight, 1067);
    expect(metadata?.resolutionLabel, '1600 × 1067');
    expect(metadata?.pixelCountLabel, '171 万像素');
    expect(metadata?.aspectRatioLabel, '1600 : 1067');
  });

  test('reads JPEG SOF dimensions without any EXIF segment', () {
    final jpeg = _jpegWithFrame(
      Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]),
      width: 640,
      height: 480,
    );
    final metadata = readPhotoExifMetadata(jpeg);
    expect(metadata, isNotNull);
    expect(metadata!.cameraBodyLabel, isNull);
    expect(metadata.orientation, isNull);
    expect(metadata.resolutionLabel, '640 × 480');
    expect(metadata.pixelCountLabel, '30.7 万像素');
    expect(metadata.aspectRatioLabel, '4 : 3');
  });

  test('prefers EXIF dimensions over JPEG frame dimensions', () {
    final metadata = readPhotoExifMetadata(
      _jpegWithFrame(realisticJpegExif(), width: 1600, height: 1200),
    );
    expect(metadata?.resolutionLabel, '6000 × 4000');
  });

  test('rejects truncated, invalid and non-SOF frame segments', () {
    final base = Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]);
    final valid = _jpegWithFrame(base, width: 640, height: 480);
    expect(readPhotoExifMetadata(Uint8List.sublistView(valid, 0, 15)), isNull);
    expect(
      readPhotoExifMetadata(
        _jpegWithFrame(
          base,
          width: 640,
          height: 480,
          includeFramePayload: false,
        ),
      ),
      isNull,
    );
    expect(
      readPhotoExifMetadata(
        _jpegWithFrame(base, width: 640, height: 480, marker: 0xc4),
      ),
      isNull,
    );
    expect(
      readPhotoExifMetadata(_jpegWithFrame(base, width: 0, height: 480)),
      isNull,
    );
  });

  test('keeps EXIF fields when the frame segment is truncated', () {
    final exifNoSize = wrapJpegExif(
      buildTiff(
        ifd0: standardIfd0(),
        exif: standardExif(pixelWidth: null, pixelHeight: null),
      ),
    );
    final withFrame = _jpegWithFrame(exifNoSize, width: 1600, height: 1067);
    final truncated = Uint8List.sublistView(
      withFrame,
      0,
      withFrame.length - 12,
    );
    final metadata = readPhotoExifMetadata(truncated);
    expect(metadata?.cameraBodyLabel, 'SONY ILCE-6400');
    expect(metadata?.resolutionLabel, isNull);
  });

  test('parses big-endian JPEG and TIFF containers', () {
    final jpeg = readPhotoExifMetadata(
      realisticJpegExif(endian: FixtureEndian.big),
    );
    expect(jpeg?.cameraBodyLabel, 'SONY ILCE-6400');
    expect(jpeg?.focalLengthLabel, '35 mm');
    expect(jpeg?.exposureTimeLabel, '1/250 s');
    expect(jpeg?.isoLabel, 'ISO 200');
    expect(jpeg?.exposureCompensationLabel, '−0.3 EV');
    expect(jpeg?.resolutionLabel, '6000 × 4000');
    expect(jpeg?.gpsLabel, '46.6943° N, 12.0854° E');

    final arw = readPhotoExifMetadata(
      buildTiff(
        endian: FixtureEndian.big,
        ifd0: standardIfd0(),
        exif: standardExif(iso: 1600, focalLength: (70, 1)),
        gps: standardGps(),
      ),
    );
    expect(arw?.isoLabel, 'ISO 1600');
    expect(arw?.focalLengthLabel, '70 mm');
    expect(arw?.apertureLabel, 'ƒ/8');
    expect(arw?.orientation, 1);
  });

  test(
    'formats signed exposure compensation for positive, negative and zero',
    () {
      String? compensation((int, int)? bias) {
        final tiff = buildTiff(
          ifd0: standardIfd0(),
          exif: standardExif(exposureBias: bias),
        );
        return readPhotoExifMetadata(wrapJpegExif(tiff))
            ?.exposureCompensationLabel;
      }

      expect(compensation((-1, 3)), '−0.3 EV');
      expect(compensation((1, 3)), '+0.3 EV');
      expect(compensation((-4, 2)), '−2.0 EV');
      expect(compensation((0, 1)), '0 EV');
      expect(compensation((1, 0)), isNull);
      expect(compensation(null), isNull);
    },
  );

  test(
    'rejects corrupt or out-of-range orientation without dropping other fields',
    () {
      for (final orientation in [0, 9, 255, 65535]) {
        final tiff = buildTiff(
          ifd0: standardIfd0(orientation: orientation),
          exif: standardExif(),
        );
        final metadata = readPhotoExifMetadata(wrapJpegExif(tiff));
        expect(
          metadata?.orientation,
          isNull,
          reason: 'orientation=$orientation',
        );
        expect(metadata?.focalLengthLabel, '35 mm');
      }

      final wrongType = readPhotoExifMetadata(
        wrapJpegExif(
          buildTiff(
            ifd0: [
              TiffTag.ascii(0x0112, '6'),
              ...standardIfd0(orientation: null),
            ],
            exif: standardExif(),
          ),
        ),
      );
      expect(wrongType?.orientation, isNull);
      expect(wrongType?.isoLabel, 'ISO 200');
    },
  );

  test('keeps missing fields null and hides their labels', () {
    final tiff = buildTiff(
      ifd0: standardIfd0(make: '', model: '', orientation: null),
      exif: const [],
      gps: const [],
    );
    final metadata = readPhotoExifMetadata(wrapJpegExif(tiff));
    expect(metadata, isNotNull);
    expect(metadata!.cameraBodyLabel, isNull);
    expect(metadata.lensLabel, isNull);
    expect(metadata.capturedAt, isNull);
    expect(metadata.orientation, isNull);
    expect(metadata.exposureSummaryLabels, isEmpty);
    expect(metadata.apertureLabel, isNull);
    expect(metadata.exposureModeLabel, isNull);
    expect(metadata.meteringModeLabel, isNull);
    expect(metadata.whiteBalanceLabel, isNull);
    expect(metadata.flashLabel, isNull);
    expect(metadata.resolutionLabel, isNull);
    expect(metadata.pixelCountLabel, isNull);
    expect(metadata.aspectRatioLabel, isNull);
    expect(metadata.gpsLabel, isNull);
  });

  test('rejects zero rationals and partial GPS without throwing', () {
    final tiff = buildTiff(
      ifd0: standardIfd0(),
      exif: standardExif(
        focalLength: (35, 0),
        fNumber: (8, 0),
        exposureTime: (1, 0),
      ),
      gps: standardGps(latitudeRef: 'X', longitude: [(12, 1), (0, 0), (0, 1)]),
    );
    final metadata = readPhotoExifMetadata(wrapJpegExif(tiff));
    expect(metadata, isNotNull);
    expect(metadata!.focalLengthLabel, isNull);
    expect(metadata.apertureLabel, isNull);
    expect(metadata.exposureTimeLabel, isNull);
    expect(metadata.latitude, isNull);
    expect(metadata.longitude, isNull);
    expect(metadata.gpsLabel, isNull);
    expect(metadata.isoLabel, 'ISO 200');
  });

  test('rejects invalid GPS minutes and out-of-range latitude', () {
    final badMinutes = readPhotoExifMetadata(
      wrapJpegExif(
        buildTiff(
          ifd0: standardIfd0(),
          exif: standardExif(),
          gps: standardGps(latitude: [(46, 1), (75, 1), (0, 1)]),
        ),
      ),
    );
    expect(badMinutes?.gpsLabel, isNull);
    expect(badMinutes?.focalLengthLabel, '35 mm');

    final outOfRange = readPhotoExifMetadata(
      wrapJpegExif(
        buildTiff(
          ifd0: standardIfd0(),
          exif: standardExif(),
          gps: standardGps(latitude: [(95, 1), (0, 1), (0, 1)]),
        ),
      ),
    );
    expect(outOfRange?.gpsLabel, isNull);
  });

  test('supports southern and western GPS references', () {
    final metadata = readPhotoExifMetadata(
      wrapJpegExif(
        buildTiff(
          ifd0: standardIfd0(),
          exif: standardExif(),
          gps: standardGps(
            latitudeRef: 'S',
            latitude: [(33, 1), (52, 1), (0, 1)],
            longitudeRef: 'W',
            longitude: [(151, 1), (12, 1), (3600, 100)],
          ),
        ),
      ),
    );
    expect(metadata?.gpsLabel, '33.8667° S, 151.2100° W');
  });

  test('ignores truncated, non-EXIF and empty inputs', () {
    expect(readPhotoExifMetadata(Uint8List(0)), isNull);
    expect(readPhotoExifMetadata(Uint8List.fromList([0xff, 0xd8])), isNull);
    expect(
      readPhotoExifMetadata(Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8])),
      isNull,
    );

    final jpeg = realisticJpegExif();
    expect(readPhotoExifMetadata(Uint8List.sublistView(jpeg, 0, 12)), isNull);
    final truncatedHead = readPhotoExifMetadata(
      Uint8List.sublistView(jpeg, 0, 20),
    );
    expect(truncatedHead?.exposureSummaryLabels ?? const <String>[], isEmpty);
    expect(truncatedHead?.gpsLabel, isNull);

    final tiff = buildTiff(
      ifd0: standardIfd0(),
      exif: standardExif(),
      gps: standardGps(),
    );
    final cutTiff = Uint8List.sublistView(tiff, 0, 48);
    expect(() => readPhotoExifMetadata(cutTiff), returnsNormally);
    final partial = readPhotoExifMetadata(cutTiff);
    expect(partial?.isoLabel, isNull);
    expect(partial?.gpsLabel, isNull);
  });

  test('falls back to IFD0 date when DateTimeOriginal is invalid', () {
    final metadata = readPhotoExifMetadata(
      wrapJpegExif(
        buildTiff(
          ifd0: standardIfd0(dateTime: '2026:11:10 08:05:00'),
          exif: standardExif(dateTimeOriginal: '2026:13:40 99:99:99'),
        ),
      ),
    );
    expect(metadata?.capturedAt, DateTime(2026, 11, 10, 8, 5));
  });
}
