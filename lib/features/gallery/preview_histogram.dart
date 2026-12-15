import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../../data/preview_codec.dart';
import '../../domain/models/camera_file.dart';

const int previewHistogramBinCount = 256;
const int previewHistogramMaxPixels = 12 * 1024 * 1024;
const int previewHistogramMaxDimension = 16384;
const int previewHistogramMaxSamples = 65536;
const int previewHistogramMaxDecodeEdge = 1024;

@immutable
final class PreviewHistogram {
  PreviewHistogram.fromChannels({
    required List<int> red,
    required List<int> green,
    required List<int> blue,
  }) : red = List.unmodifiable(red),
       green = List.unmodifiable(green),
       blue = List.unmodifiable(blue) {
    if (this.red.length != previewHistogramBinCount ||
        this.green.length != previewHistogramBinCount ||
        this.blue.length != previewHistogramBinCount) {
      throw ArgumentError('Histogram channels must have 256 bins');
    }
    if (this.red.any((count) => count < 0) ||
        this.green.any((count) => count < 0) ||
        this.blue.any((count) => count < 0)) {
      throw ArgumentError.value('negative count', 'channels');
    }
  }

  final List<int> red;
  final List<int> green;
  final List<int> blue;

  int get sampleCount => red.fold(0, (sum, count) => sum + count);

  int get peak {
    var highest = 0;
    for (final count in red) {
      if (count > highest) highest = count;
    }
    for (final count in green) {
      if (count > highest) highest = count;
    }
    for (final count in blue) {
      if (count > highest) highest = count;
    }
    return highest;
  }
}

/// Computes an RGB histogram from an already-obtained encoded preview.
///
/// Decoding stays within the preview decode ceiling (12 MiB pixels, 16384 px
/// per edge). JPEGs use 1/2/4/8 DCT downscaling to approach a 1024 px longest
/// edge; PNGs use the same bounded decoder as the preview pipeline. At most
/// 65,536 pixels are sampled, and only the three 256-bin counts leave the
/// isolate.
PreviewHistogram? computePreviewHistogram(
  Uint8List bytes, {
  int maxPixels = previewHistogramMaxPixels,
  int maxDimension = previewHistogramMaxDimension,
  int maxSamples = previewHistogramMaxSamples,
  int maxDecodeEdge = previewHistogramMaxDecodeEdge,
}) {
  if (bytes.isEmpty ||
      maxPixels <= 0 ||
      maxSamples <= 0 ||
      maxDecodeEdge <= 0) {
    return null;
  }
  final header = inspectPreview(bytes);
  if (header == null ||
      header.width < 1 ||
      header.height < 1 ||
      header.width * header.height > maxPixels ||
      header.width > maxDimension ||
      header.height > maxDimension) {
    return null;
  }
  img.Image? image;
  try {
    if (header.format == CameraFileFormat.jpeg) {
      final edge = math.max(header.width, header.height);
      var scale = 1;
      while (scale < 8 && edge / scale > maxDecodeEdge) {
        scale *= 2;
      }
      image = img.JpegDecoder(maxPixels: maxPixels, scale: scale).decode(bytes);
    } else if (header.format == CameraFileFormat.png) {
      final decoder = img.PngDecoder(maxPixels: maxPixels);
      if (decoder.startDecode(bytes) == null || decoder.numFrames() != 1) {
        return null;
      }
      image = decoder.decodeFrame(0);
    }
  } catch (_) {
    return null;
  }
  if (image == null ||
      image.width < 1 ||
      image.height < 1 ||
      image.width * image.height > maxPixels) {
    return null;
  }

  final red = List<int>.filled(previewHistogramBinCount, 0);
  final green = List<int>.filled(previewHistogramBinCount, 0);
  final blue = List<int>.filled(previewHistogramBinCount, 0);
  void addPixel(int x, int y) {
    final pixel = image!.getPixel(x, y);
    red[pixel.r.toInt().clamp(0, 255)]++;
    green[pixel.g.toInt().clamp(0, 255)]++;
    blue[pixel.b.toInt().clamp(0, 255)]++;
  }

  final total = image.width * image.height;
  if (total <= maxSamples) {
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        addPixel(x, y);
      }
    }
  } else {
    final aspect = image.width / image.height;
    var columns = math.sqrt(maxSamples * aspect).floor().clamp(1, image.width);
    var rows = math.sqrt(maxSamples / aspect).floor().clamp(1, image.height);
    while (columns * rows > maxSamples) {
      if (columns >= rows && columns > 1) {
        columns--;
      } else if (rows > 1) {
        rows--;
      } else {
        break;
      }
    }
    for (var row = 0; row < rows; row++) {
      final y = (((row + 0.5) * image.height) / rows).floor().clamp(
        0,
        image.height - 1,
      );
      for (var column = 0; column < columns; column++) {
        final x = (((column + 0.5) * image.width) / columns).floor().clamp(
          0,
          image.width - 1,
        );
        addPixel(x, y);
      }
    }
  }
  return PreviewHistogram.fromChannels(red: red, green: green, blue: blue);
}

Future<PreviewHistogram?> computePreviewHistogramInBackground(Uint8List bytes) {
  if (bytes.isEmpty) return Future.value(null);
  return Isolate.run(() => computePreviewHistogram(bytes));
}
