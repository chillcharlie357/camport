import 'dart:convert';
import 'dart:typed_data';

import 'package:camport/features/gallery/preview_histogram.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Uint8List _solidPng(int width, int height, int red, int green, int blue) {
  final image = img.Image(width: width, height: height);
  img.fill(image, color: img.ColorRgb8(red, green, blue));
  return img.encodePng(image);
}

final Uint8List _sanitizedSample = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABAAAAAICAIAAAB/FOjAAAAAHElEQVR4nGP4z8CAFWEX'
  'xYMGUAMumQYcYBBqAAAQUY+hak7NKQAAAABJRU5ErkJggg==',
);

Uint8List _headerOnlyPng(int width, int height) {
  final data = ByteData(41);
  final bytes = data.buffer.asUint8List();
  bytes.setRange(0, 8, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  data
    ..setUint32(8, 13)
    ..setUint32(12, 0x49484452)
    ..setUint32(16, width)
    ..setUint32(20, height)
    ..setUint32(bytes.length - 8, 0)
    ..setUint32(bytes.length - 4, 0x49454e44);
  return bytes;
}

void main() {
  test(
    'solid red RGB image counts every sampled pixel in its channel bins',
    () {
      final histogram = computePreviewHistogram(_solidPng(8, 6, 255, 0, 0));

      expect(histogram, isNotNull);
      expect(histogram!.sampleCount, 48);
      expect(histogram.red[255], 48);
      expect(histogram.green[0], 48);
      expect(histogram.blue[0], 48);
      expect(histogram.red.where((count) => count > 0), hasLength(1));
    },
  );

  test('solid green, blue, black and white land in the expected bins', () {
    final cases = <(int, int, int)>[
      (0, 255, 0),
      (0, 0, 255),
      (0, 0, 0),
      (255, 255, 255),
    ];
    for (final (red, green, blue) in cases) {
      final histogram = computePreviewHistogram(
        _solidPng(4, 5, red, green, blue),
      );
      expect(histogram, isNotNull, reason: '($red, $green, $blue)');
      expect(histogram!.sampleCount, 20);
      expect(histogram.red[red], 20);
      expect(histogram.green[green], 20);
      expect(histogram.blue[blue], 20);
      expect(histogram.peak, 20);
    }
  });

  test('grayscale ramp keeps all three channels identical across 256 bins', () {
    final image = img.Image(width: 256, height: 1);
    for (var value = 0; value < 256; value++) {
      image.setPixelRgb(value, 0, value, value, value);
    }
    final histogram = computePreviewHistogram(img.encodePng(image));

    expect(histogram, isNotNull);
    expect(histogram!.sampleCount, 256);
    expect(histogram.red, histogram.green);
    expect(histogram.green, histogram.blue);
    for (var bin = 0; bin < 256; bin++) {
      expect(histogram.red[bin], 1, reason: 'bin $bin');
    }
  });

  test('controlled two-tone distribution matches literal pixel counts', () {
    final image = img.Image(width: 4, height: 4);
    for (var y = 0; y < 4; y++) {
      for (var x = 0; x < 4; x++) {
        if (x < 2) {
          image.setPixelRgb(x, y, 64, 128, 32);
        } else {
          image.setPixelRgb(x, y, 32, 64, 200);
        }
      }
    }
    final histogram = computePreviewHistogram(img.encodePng(image));

    expect(histogram, isNotNull);
    expect(histogram!.sampleCount, 16);
    expect(histogram.red[64], 8);
    expect(histogram.red[32], 8);
    expect(histogram.green[128], 8);
    expect(histogram.green[64], 8);
    expect(histogram.blue[32], 8);
    expect(histogram.blue[200], 8);
    expect(histogram.peak, 8);
  });

  test('sanitized metadata-free PNG sample matches known channel counts', () {
    // Synthetic 16x8 metadata-free sample (no EXIF/GPS or source metadata):
    // four 8x4 blocks of red, green, blue and neutral gray.
    final histogram = computePreviewHistogram(_sanitizedSample);

    expect(histogram, isNotNull);
    expect(histogram!.sampleCount, 128);
    for (final channel in [histogram.red, histogram.green, histogram.blue]) {
      expect(channel[0], 64);
      expect(channel[128], 32);
      expect(channel[255], 32);
    }
    expect(histogram.peak, 64);
  });

  test('JPEG preview decodes into the matching channel ranges', () {
    final image = img.Image(width: 64, height: 48);
    img.fill(image, color: img.ColorRgb8(255, 0, 0));
    final histogram = computePreviewHistogram(
      img.encodeJpg(image, quality: 100),
    );

    expect(histogram, isNotNull);
    expect(histogram!.sampleCount, 64 * 48);
    final redHigh = histogram.red.sublist(230).fold(0, (a, b) => a + b);
    final greenLow = histogram.green.sublist(0, 26).fold(0, (a, b) => a + b);
    final blueLow = histogram.blue.sublist(0, 26).fold(0, (a, b) => a + b);
    expect(redHigh, histogram.sampleCount);
    expect(greenLow, histogram.sampleCount);
    expect(blueLow, histogram.sampleCount);
  });

  test('empty, non-image and corrupt bytes return no histogram', () {
    expect(computePreviewHistogram(Uint8List(0)), isNull);
    expect(
      computePreviewHistogram(Uint8List.fromList(utf8.encode('not an image'))),
      isNull,
    );
    final valid = _sanitizedSample;
    expect(
      computePreviewHistogram(
        Uint8List.sublistView(valid, 0, valid.length - 8),
      ),
      isNull,
    );
    final corrupt = Uint8List.fromList(valid);
    corrupt[corrupt.length ~/ 2] ^= 0xff;
    expect(computePreviewHistogram(corrupt), isNull);
  });

  test('decode ceiling rejects oversized images before allocating pixels', () {
    expect(
      computePreviewHistogram(_headerOnlyPng(2000, 2000), maxPixels: 1000),
      isNull,
    );
    expect(computePreviewHistogram(_headerOnlyPng(20000, 1)), isNull);
  });

  test('sampling is deterministic and bounded by the sample budget', () {
    final solid = _solidPng(512, 512, 10, 20, 30);

    final bounded = computePreviewHistogram(solid, maxSamples: 1000);
    expect(bounded, isNotNull);
    expect(bounded!.sampleCount, lessThanOrEqualTo(1000));
    expect(bounded.sampleCount, greaterThan(900));
    expect(bounded.red[10], bounded.sampleCount);
    expect(bounded.green[20], bounded.sampleCount);
    expect(bounded.blue[30], bounded.sampleCount);

    final budgeted = computePreviewHistogram(solid);
    expect(budgeted, isNotNull);
    expect(budgeted!.sampleCount, previewHistogramMaxSamples);
    expect(budgeted.red[10], previewHistogramMaxSamples);
  });

  test(
    'background isolate computes the bounded histogram and skips empty input',
    () async {
      final histogram = await computePreviewHistogramInBackground(
        _solidPng(8, 6, 255, 0, 0),
      );
      expect(histogram, isNotNull);
      expect(histogram!.sampleCount, 48);
      expect(histogram.red[255], 48);
      expect(histogram.green[0], 48);
      expect(histogram.blue[0], 48);
      expect(await computePreviewHistogramInBackground(Uint8List(0)), isNull);
    },
  );
}
