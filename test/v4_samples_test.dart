import 'dart:io';
import 'dart:typed_data';

import 'package:camport/data/exif_metadata.dart';
import 'package:camport/data/exif_orientation.dart';
import 'package:camport/features/gallery/preview_histogram.dart';
import 'package:flutter_test/flutter_test.dart';

const _fixtureDirectory = 'engine/src/flutter/impeller/fixtures';

const _samples = [
  (
    name: 'airplane.jpg',
    tiffOffset: 12412,
    resolution: '487 × 378',
    pixelCount: '18.4 万像素',
    aspectRatio: '487 : 378',
    exposure: ['75 mm', 'ƒ/8', '1/125 s', 'ISO 100'],
    compensation: '0 EV',
    metering: '中央重点测光',
    whiteBalance: '自动',
    bands: [
      [20, 30, 31, 19],
      [19, 30, 28, 23],
      [19, 30, 27, 25],
    ],
  ),
  (
    name: 'bay_bridge.jpg',
    tiffOffset: 11404,
    resolution: '1190 × 767',
    pixelCount: '91.3 万像素',
    aspectRatio: '1190 : 767',
    exposure: ['42 mm', 'ƒ/11', '25 s', 'ISO 200'],
    compensation: '+1.0 EV',
    metering: '多重测光',
    whiteBalance: '手动',
    bands: [
      [73, 19, 6, 2],
      [76, 17, 5, 2],
      [84, 11, 3, 1],
    ],
  ),
  (
    name: 'boston.jpg',
    tiffOffset: 14100,
    resolution: '983 × 609',
    pixelCount: '59.9 万像素',
    aspectRatio: '983 : 609',
    exposure: ['67 mm', 'ƒ/11', '1/250 s', 'ISO 250'],
    compensation: '0 EV',
    metering: '多重测光',
    whiteBalance: '自动',
    bands: [
      [14, 43, 36, 6],
      [11, 33, 50, 6],
      [9, 32, 22, 37],
    ],
  ),
];

void main() {
  final sdkRoot = Platform.environment['FLUTTER_ROOT'];
  for (final sample in _samples) {
    final file = sdkRoot == null || sdkRoot.isEmpty
        ? null
        : File('$sdkRoot/$_fixtureDirectory/${sample.name}');
    final skip = file != null && file.existsSync()
        ? false
        : 'Requires ${sample.name} in FLUTTER_ROOT/$_fixtureDirectory';

    group(sample.name, skip: skip, () {
      late Uint8List bytes;

      setUpAll(() async {
        bytes = await file!.readAsBytes();
      });

      test(
        'reads shooting fields and frame resolution without EXIF size tags',
        () {
          final metadata = readPhotoExifMetadata(bytes);
          expect(metadata, isNotNull);
          expect(metadata!.cameraBodyLabel, 'SONY ILCE-7M3');
          expect(metadata.lensLabel, 'E 28-75mm F2.8-2.8');
          expect(metadata.capturedAt != null, isTrue);
          expect(metadata.exposureSummaryLabels, sample.exposure);
          expect(metadata.exposureModeLabel, '光圈优先');
          expect(metadata.exposureCompensationLabel, sample.compensation);
          expect(metadata.meteringModeLabel, sample.metering);
          expect(metadata.whiteBalanceLabel, sample.whiteBalance);
          expect(metadata.flashLabel, '关闭闪光');
          expect(metadata.orientation, isNull);
          expect(readExifOrientationOrNull(bytes), isNull);
          expect(metadata.resolutionLabel, sample.resolution);
          expect(metadata.pixelCountLabel, sample.pixelCount);
          expect(metadata.aspectRatioLabel, sample.aspectRatio);
        },
      );

      test('rejects a real JPEG truncated inside the EXIF TIFF header', () {
        final tiffMagic = ByteData.sublistView(bytes)
            .getUint32(sample.tiffOffset);
        expect(tiffMagic, anyOf(0x49492a00, 0x4d4d002a));
        final truncated = Uint8List.sublistView(
          bytes,
          0,
          sample.tiffOffset + 4,
        );

        expect(readPhotoExifMetadata(truncated), isNull);
        expect(readExifOrientationOrNull(truncated), isNull);
        expect(computePreviewHistogram(truncated), isNull);
      });

      test('matches the independently decoded RGB distributions', () {
        final histogram = computePreviewHistogram(bytes);
        expect(histogram, isNotNull);
        final sampleCount = histogram!.sampleCount;
        expect(sampleCount, inInclusiveRange(1, previewHistogramMaxSamples));

        final channels = [histogram.red, histogram.green, histogram.blue];
        for (final (index, channel) in channels.indexed) {
          expect(channel, hasLength(256));
          expect(channel.reduce((sum, count) => sum + count), sampleCount);
          for (final (band, percent) in sample.bands[index].indexed) {
            final count = channel
                .sublist(band * 64, (band + 1) * 64)
                .reduce((sum, count) => sum + count);
            expect(
              100 * count / sampleCount,
              closeTo(percent, 4),
              reason: '${'RGB'[index]} bins ${band * 64}–${band * 64 + 63}',
            );
          }
        }
      });
    });
  }
}
