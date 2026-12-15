import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

img.Image quadrants({int width = 96, int height = 64}) {
  final image = img.Image(width: width, height: height);
  for (final pixel in image) {
    final shade =
        (pixel.x < width ~/ 2 ? 0 : 80) + (pixel.y < height ~/ 2 ? 0 : 160);
    pixel.setRgb(shade, shade, shade);
  }
  return image;
}

Uint8List portraitPng({
  int width = 96,
  int height = 64,
  img.IfdValue? orientation,
  bool corruptChecksum = false,
}) {
  final png = img.encodePng(quadrants(width: width, height: height));
  final metadata = img.ExifData()
    ..imageIfd[0x0112] = orientation ?? img.IfdValueShort(6);
  final data = img.OutputBuffer();
  metadata.write(data);
  final chunk = [...'eXIf'.codeUnits, ...data.getBytes()];
  final output = img.OutputBuffer(bigEndian: true)
    ..writeBytes(png.sublist(0, 33))
    ..writeUint32(chunk.length - 4)
    ..writeBytes(chunk)
    ..writeUint32(corruptChecksum ? 0 : getCrc32(chunk))
    ..writeBytes(png.sublist(33));
  return output.getBytes();
}

Uint8List portraitJpeg({int width = 96, int height = 64}) => img.encodeJpg(
  quadrants(width: width, height: height)..exif.imageIfd.orientation = 6,
);

Future<void> expectPortrait(WidgetTester tester, {Finder? within}) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
    var photo = find.byWidgetPredicate(
      (widget) => widget is RawImage && widget.image != null,
    );
    if (within != null) {
      photo = find.descendant(of: within, matching: photo);
    }
    if (photo.evaluate().length != 1) continue;
    await tester.pumpAndSettle();
    final bounds = Rect.fromCenter(
      center: tester.getCenter(photo) * tester.view.devicePixelRatio,
      width: 48,
      height: 48,
    );
    final layer = tester.binding.renderViews.single.debugLayer! as OffsetLayer;
    final data = await tester.runAsync(() async {
      final pixels = await layer.toImage(bounds);
      try {
        return await pixels.toByteData();
      } finally {
        pixels.dispose();
      }
    });
    final shades = [
      for (final row in [12, 36])
        for (final column in [12, 36])
          (data!.getUint8((row * 48 + column) * 4) / 80).round(),
    ];
    expect(shades, [2, 0, 3, 1]);
    return;
  }
  fail('Saved original did not appear');
}
