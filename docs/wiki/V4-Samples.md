# V4 real-sample validation

On December 16, 2026, all nine checks in `test/v4_samples_test.dart` passed with
the Flutter SDK at revision `6a19cca5647`. The run covered the real-JPEG
portion of #71 for EXIF (#67) and the RGB preview histogram (#68).

```sh
source scripts/dev.sh && tool/flutterw --no-version-check test --no-pub test/v4_samples_test.dart
```

The test opens each JPEG read-only under
`$FLUTTER_ROOT/engine/src/flutter/impeller/fixtures/`. The wrapper resolves
the shared SDK, and `FLUTTER_ROOT` can select another SDK. A missing fixture
explicitly skips that file's three tests. A complete sample run reports nine
passes. A second run with the same Flutter tools and a fixture-free SDK root
reported nine skips and zero passes. The repository stores only assertions
and reference values.

## Observed results

macOS ImageIO provided the EXIF reference for all three Sony ILCE-7M3 JPEGs.
All report the E 28-75mm F2.8-2.8 lens, aperture priority, and flash off.
CamPort returned those fields and the following exposure values.

| Fixture | Encoded JPEG size | Focal length | Aperture | Shutter | ISO | EV | Metering | White balance |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `airplane.jpg` | 487 × 378 | 75 mm | ƒ/8 | 1/125 s | 100 | 0 | Center-weighted | Auto |
| `bay_bridge.jpg` | 1190 × 767 | 42 mm | ƒ/11 | 25 s | 200 | +1 | Multi | Manual |
| `boston.jpg` | 983 × 609 | 67 mm | ƒ/11 | 1/250 s | 250 | 0 | Multi | Auto |

- All three parsed a capture timestamp. The test checks presence only.
  The orientation tag and EXIF pixel dimensions are absent. Both orientation
  readers leave orientation unset. The details model reads the encoded JPEG
  width and height from the bounded SOF frame header instead of using preview
  dimensions, so resolution, pixel count, and aspect ratio are available:
  `airplane.jpg` is 487 × 378 (`18.4 万像素`, 487 : 378),
  `bay_bridge.jpg` is 1190 × 767 (`91.3 万像素`, 1190 : 767), and
  `boston.jpg` is 983 × 609 (`59.9 万像素`, 983 : 609).
- A view of each JPEG's bytes ending four bytes into the EXIF TIFF header
  produced no shooting metadata, orientation, or histogram. This exercises an
  intentionally truncated view in memory. The SDK files remain intact.
- FFmpeg/ffprobe 8.1 independently supplied encoded dimensions and full-frame
  RGB24 pixels. Each CamPort histogram had 256 bins per channel and matching
  channel totals within the default sampling budget. For each channel, each
  64-bin band's share matched the rounded FFmpeg reference within four
  percentage points. The tolerance allows for JPEG decoder differences and
  CamPort's bounded downscaling and sampling.

## Limits

The run covers local processed JPEG bytes. It leaves tagged rotation and
portrait rendering, RAW embedded previews, Android layout and visibility,
rapid switching, source upgrades, camera transfer, and hardware acceptance
to their own checks. The reference records only allowlisted fields and
aggregate pixel counts.
