# CamPort

**English** | [简体中文](README.zh-CN.md)

CamPort is a local-first Sony camera photo browser and importer for Android,
built with Flutter. It connects over Wi-Fi, shows capture-date counts, loads
previews on demand, and transfers only the originals you select — never the
whole memory card.

## Motivation

Existing Sony photo apps leave gaps for older cameras:

- **Imaging Edge Mobile** connects and transfers slowly, and often drops in the
  background.
- **Monitor+** puts features behind a paywall and has a slow, fragile connection.
- **Creators' App** does not support older bodies such as the first-generation
  ZV-E10.

CamPort focuses on fast connection, on-demand metadata browsing, and reliable
original import. Remote capture and live view are deliberately out of scope for
the first release.

## Features

### Connection

- Home offers four visible entries: QR scan, search while already on the camera
  Wi-Fi, manual LAN IPv4 address and port, and reconnect for a saved camera.
- Home keeps the v4 colors, icon strokes, type weights, and 190 ms entrance
  animation. In tablet landscape, the cover and connection cards expand to
  fill both columns. The calendar places camera status and shortcuts above
  a full-width month grid that uses the remaining height.
  Inter and Noto Sans SC are bundled so the typography does not depend on the
  device's installed fonts. A low-contrast `v<version>` label at the bottom
  reads the installed package version; it stays at the bottom of the viewport
  when content is short and follows the content when the page scrolls.
- Manual address and port errors are corrected in place and reused by retry;
  non-LAN addresses and ports outside 1–65535 are rejected before any network
  work starts.
- Connection progress shows the actual stage: waiting for the camera network,
  discovering the camera, and reading camera information. Cancel invalidates the
  in-flight attempt so a late result never opens the gallery; failures offer
  retry or a fresh QR scan.
- QR-code Wi-Fi provisioning for Sony `W1:` and standard `WIFI:` codes, joining
  the camera access point through Android's `WifiNetworkSpecifier`; WEP camera
  networks are rejected with a prompt to reconnect from system Wi-Fi settings.
- Camera Wi-Fi uses a process-scoped route: CamPort joins the camera AP and
  binds only its own process with `ConnectivityManager.bindProcessToNetwork`,
  never a persistent `WifiNetworkSuggestion` or a system default-network
  change. Where parallel Wi-Fi is unavailable, the same flow continues and
  shows “正在使用相机网络，暂时无法上网”. Ownership, fallback rules, release
  timing, and observed vendor-ROM limits live in
  [Android camera Wi-Fi routing](docs/research/android-wifi-routing.md);
  device results live in [V5 acceptance](docs/wiki/V5-Acceptance.md).
- SSDP discovery limited to the local network; arbitrary address scanning is not
  performed.
- Saved-camera reconnect from a credential store, with camera identity
  verification before a session or transfer queue is reused.
- After the camera sleeps and drops the native network or PTP/IP session,
  CamPort automatically reconnects in the foreground without a new QR scan:
  it tries immediately once, then retries at an injectable 2-minute interval up
  to 3 more times, and returning to the foreground triggers an immediate
  attempt without resetting the retry count. Only a manual retry, a new
  connection, or a successful reconnect resets the budget. Reconnection reads
  the credential store, rejoins Wi-Fi, rediscovers the camera, and re-verifies
  its identity during the PTP handshake (single endpoints included); WEP and
  unverified manual records never auto-join Wi-Fi. Exhausted or terminal
  failures stop automatic retries while keeping the offline snapshot and
  manual retry/QR-scan entries.
- Disconnecting keeps the saved camera record and Wi-Fi credential. Forgetting a
  camera requires confirmation and removes only that camera's connection record
  and credential; imported originals and their completed queue jobs remain.
- The app follows system light/dark mode with neutral surfaces; the single-photo
  canvas stays black in both themes. Home and connection screens adapt between
  portrait and landscape without losing entered address/port values or the
  current connection stage.
- PTP/IP command and event channels, including Sony Smartphone Connect
  contents-transfer negotiation.

### Gallery and preview

- **Camera calendar** is the default entry after connecting. It groups files by
  capture date and counts physical files; paired RAW and JPEG files count
  separately, and format filters update the counts. Unknown-date and all-file
  shortcuts stay reachable. Selecting a date opens the full gallery anchored on
  that date, and returning keeps the visible month and results; month/year
  switching includes empty months. The screen shows the last sync time,
  partial-scan progress, stale-cache warnings, and retry. A failed incremental
  calibration keeps the last complete snapshot, and full rebuild asks for
  confirmation first. Cached dates stay browsable offline while new imports
  and preview saves are disabled until reconnection. The calendar and gallery
  follow the active light/dark theme and portrait/landscape layouts. Metadata
  snapshots are bounded to 128 MiB total and 64 MiB per camera with
  least-recently-used eviction; only CamPort-managed files are counted, and
  corrupt or oversized snapshots are discarded without touching unknown files.
- **Full gallery** opens at the selected date and groups entries by capture
  date. It scrolls vertically only and pages in both directions like a database
  cursor, de-duplicating overlapping pages and stopping cleanly on a repeated
  cursor. Only visible thumbnails and the next row are requested, with a bounded
  scheduler, a 32 MiB memory LRU, and a 64 MiB disk cache (2 MiB per entry,
  7-day expiry); importing drops thumbnail concurrency to one. Rotation and
  returning from the preview keep
  the scrolled photo anchored; changing time order, merge, or page size does
  too. Browsing never requests original files.
- **Single-photo preview** opens from the gallery and prefetches neighboring
  previews. Tap the photo to hide or restore controls. Double-tap to zoom around
  that point or reset, and pinch to zoom and pan. Zoom is capped at 4× and also
  limited by the decoded image's own pixels against the fitted viewport, so a
  low-resolution thumbnail cannot be enlarged meaninglessly and the double-tap
  target follows the same limit. At fit scale, swipe sideways
  to change photos, down to return to the gallery, or up to open shooting
  details. The gallery returns to the viewed photo, and the filmstrip still
  scrolls independently. The preview uses a fixed black canvas in both light
  and dark themes, shows the
  complete image with `contain` (no crop or stretch), places metadata below the
  photo in portrait and to its right in landscape, and keeps the current file
  and selection state across rotation.
- Opening and closing the preview animate from or to a visible gallery
  thumbnail when available, with a fade as fallback. Format changes and preview
  upgrades crossfade when the corresponding images are available. The system's
  reduced motion setting skips preview transitions and snap-back animation.
- The preview metadata row follows the current member: file name, position,
  format, size, capture time, and preview source. Lightweight format tabs
  appear only for merged multi-member entries; single-format entries have no
  format button. Switching formats never requests full originals.
- **Shooting details** are read from only the current original's bounded
  JPEG/TIFF EXIF header (up to 64 KiB through the session's preview range
  source; never a full original download). The preview shows available focal
  length, aperture, shutter, and ISO in familiar camera units. The info button,
  an upward swipe, or tapping the exposure summary opens a scrollable details
  panel: portrait expands from the bottom, landscape uses a right-side pane.
  It shows available capture time, camera body, lens, exposure mode and
  compensation, metering, white balance, flash, original format and size,
  resolution (EXIF dimensions, or a complete JPEG SOF header within the bounded
  prefix when EXIF dimensions are absent), pixel count, aspect ratio, card
  directory resolved through the PTP association parent chain, save
  status, and the saved path only after a verified save, plus optional GPS.
  Missing fields and empty groups stay hidden; preview dimensions, paired RAW
  metadata, and another file's GPS are never substituted. Coordinates are not
  logged, and stale metadata is ignored when switching images or formats.
- **Configurable filmstrip and markers**: the preview shows a horizontal
  filmstrip below the photo by default at medium size. More → 筛选与显示 lets
  the user hide it or choose small, medium, or large; the preference survives
  restart and failed saves can be retried. The strip follows the active filter,
  sort, and merge results. Tapping a tile switches photos and the current tile
  scrolls into view on page changes. Long lists keep fixed tile sizes and
  scroll horizontally, current/selected/saved markers are distinct, and merged
  entries with only some members selected show a partial marker. Markers read
  the existing selection and import records, only visible-neighborhood
  thumbnails are requested, and browsing never downloads originals.
- **Current-format preview download**: the compact download icon in the preview
  app bar submits only the currently shown file — never the whole RAW/JPEG
  group — and leaves batch selection unchanged. Per-file status distinguishes
  idle, queued, transferring, saved, and failed/retry (including unverified
  shared publication and re-verification). Duplicate taps do not enqueue twice,
  offline disables new transfers, and status stays isolated by camera/file
  identity across swiping, rotation, format switching, and reopening. Only a
  completed, published, verified job counts as saved; saved JPEG/PNG files open
  from the local copy while RAW keeps its original format, reusing the existing
  destination routing and length/SHA-256 verification.
- **RGB preview histogram**: shown by default below the format tabs and can be
  hidden from More → 筛选与显示, with the choice persisted in the existing v1
  gallery preferences. The source label always matches the displayed bytes
  (compressed preview, embedded preview · not the original, paired RAW embedded
  preview, camera thumbnail, or imported original preview) and never claims a
  RAW sensor histogram. Computation uses only already-obtained preview or
  thumbnail bytes, runs in a background isolate, reuses the preview decode
  ceiling (12 MiB pixels, 16384 px edge, JPEG 1/2/4/8 DCT downscale toward a
  1024 px longest edge), and samples at most 65,536 pixels. Disabling stops further computation;
  corrupt or missing images hide the chart, and generation tokens discard late
  results after switching image, format, or source. No original is requested.
- **Compressed preview fallback**: valid local cache or imported original,
  unique paired RAW embedded preview, camera-generated Sony JPEG preview
  (`0x9803` + `0xD8B0` on the verified ZV-E10 path), bounded embedded preview,
  then thumbnail fallback. Preview memory is capped at 24 MiB. CamPort never
  downloads a complete RAW or JPEG just to generate a preview.
- **Filters, merge, and day selection**: format filters run before same-name
  RAW/JPG/PNG merge and appear in the order All, JPEG, RAW, PNG, MP4. Day
  headers offer 全选/取消全选; day select-all, partial entries, cross-date
  selection, and clear all operate on one physical-file set, and merged display
  never changes physical counts. Calendar, gallery, and viewer share that
  selection. The bottom bar shows exactly “已选 X 个文件” (“X files selected”),
  with no date breakdown. Files removed on the camera are deselected
  automatically; reconnecting a saved camera keeps selections whose files still
  exist, and selection is cleared after switching cameras or confirming an
  import. Empty results, load failures with retry, and filter
  switches with active selections keep the selection consistent. Gallery
  surfaces follow `ThemeData` / `colorScheme` for light and dark themes (#61
  owns the global dark-theme switch) and adapt to portrait and landscape.
- Thumbnails and previews resolve [orientation](docs/research/sony-ptpip-protocol.md#拍摄方向)
  on demand and apply it once. Original file bytes stay unchanged.

### Import

- Downloads only the originals the user selects (or the single file shown in
  the preview), preserving exact source bytes (no resize, transcode, or
  re-encode).
- Batch confirmation summarizes only pending originals by format, count, and
  total size, and reports already-saved or queued files that were skipped for
  the selected target. Reuse is target-aware, so the same source can still be
  imported to a different target.
  Cancelling or a failed enqueue keeps the selection; a successful enqueue
  clears it.
- The Pictures target routes JPEG/PNG to `Pictures/CamPort` and RAW/MP4 to
  `Download/CamPort` according to Android collection support. The Downloads
  target stores all originals together.
- Verified `.part` writes with rollback; a persistent queue supports per-file
  progress, global pause/resume, per-job pause, resume and retry, cancel, and
  restart recovery without starting unrelated jobs. Shared-storage
  verification streams the published file for its length and SHA-256 check
  with bounded memory, and viewing a saved local original verifies the bytes it
  already read instead of reading the file twice. A camera identity mismatch
  never resumes the queue, and permission loss or an
  unconfirmed publication is never reported as success.
- Temporary `.part` files from paused, failed, or cancelled jobs are retained
  for 7 days from their last activity (UTC milliseconds; legacy jobs fall back
  to `.part` mtime) and cleaned automatically only when the queue loads or the
  app starts. The import queue shows temporary-file usage and offers a
  confirmed manual cleanup that is not limited to 7 days. Cleanup uses one
  protection matrix: active, queued/connecting/copying, verified-pending-
  publish, publishing/unknown-publish, published, and imported originals are
  never deleted; only managed CamPort `.part` files and orphan CamPort `.part`
  files in the CamPort staging directory are eligible. Cleanup keeps the job
  record and resets temporary path, progress, and verification so a later
  retry recreates `.part`. Media remains regular files with atomic JSON
  queue/metadata state; no SQLite database is introduced.
- Import queue rows reuse gallery thumbnails. New jobs keep the cache key
  when available, so a matching thumbnail can appear offline after restart.
  RAW previews also seed the queue thumbnail cache (bounded to the 512 px
  thumbnail edge), so newly imported RAW rows do not depend on a prior gallery
  thumbnail request. Verified shared-storage JPEG/PNG/ARW/DNG/CR2 jobs without
  a usable cache key, including jobs from earlier builds, can use an Android
  MediaStore thumbnail offline on Android 10+.
  Missing, expired or unreadable thumbnails fall back to the folder icon.
  In landscape, the summary sits beside the list on phones and above it
  on tablets.
- Tap a row for the photo and job details. In landscape, the information
  pane scrolls beside the photo. Tap the photo to open a full-screen view
  that prefers a verified local JPEG/PNG when available and otherwise uses the
  cached or MediaStore thumbnail (including RAW). Tap the image to
  toggle 2× zoom or the empty area to close. Previewing a job never starts
  a camera download.
- Import detail shows the actual system-returned save location, retry count,
  latest error, publication and verification results, and local SHA-256.
  Shared-storage jobs can be re-verified, and completed decodable JPEG/PNG
  originals can be opened locally without changing their bytes.
- Android background transfer through a native foreground service; the iOS
  method-channel path is kept for compile checks and has not been verified on a
  physical device.

## Status

CamPort is Android-first and keeps iOS as a compile check only. Desktop
platforms are no longer part of the build or release pipeline. The
first-generation Sony ZV-E10 is the reference device. Protocol, queue, and UI
behavior are covered by automated tests, including import confirmation,
destination routing, queue recovery, verification, and detail views against
simulated shared storage. The connection, metadata,
calendar, gallery pagination, thumbnail, orientation, and compressed-preview
paths have been verified on a real ZV-E10. Full hardware acceptance and
performance baselines are still in progress, so CamPort does not yet claim
broad model compatibility or benchmark superiority over other apps.
The V4 single-photo preview layout, metadata row, format tabs, configurable
filmstrip/markers, current-format download, RGB preview histogram, and EXIF
shooting details are covered by automated widget tests in light/dark and
portrait/landscape; device acceptance for those V4 features is still pending.
The histogram is computed from the displayed preview image rather than RAW
sensor data, and is hidden while a saved local original is shown. Shooting
details currently parse JPEG/TIFF EXIF from the first 64 KiB of the current
original only, plus JPEG SOF dimensions when EXIF dimensions are missing;
card directories are resolved from PTP association parents and hidden rather
than fabricated when the chain cannot be verified.

V4 calendar offline sync, calibration-failure preservation, rebuild
confirmation, and offline transfer blocking are covered by snapshot and
mock-camera automated tests. Those V4 interactions have not yet been
separately verified on a physical device.

The v4 home and camera-management flow is covered by widget and runtime tests
plus a local mock PTP/IP camera (success, refused connection, timeout, identity
mismatch, and re-entry after forgetting). The home layout was additionally
checked on a physical Android 17 tablet on 2026-12-16 in light/dark and
portrait/landscape. On 2026-12-19 the same tablet was used for an
offline UI regression of the updated home, calendar, import queue, import
detail, local original preview, 2× zoom, and rotation while retaining 10
existing completed jobs; full connected-camera V4 device acceptance and
phone-size hardware checks are still pending. A later connected run on the
same tablet with a first-generation ZV-E10 completed sync, gallery, preview,
shooting detail, and JPEG plus RAW import checkpoints, and found and fixed a
missing thumbnail for newly imported RAW rows; see
[V4 acceptance](docs/wiki/V4-Acceptance.md).

Remote capture, live view, camera settings, USB/MTP import, and rating write-back
are out of scope for the first release.

The V4 gallery filtering, merge, day selection, bidirectional paging,
anchor-preservation, and light/dark/rotation behavior are covered by automated
widget and unit tests; device acceptance for those V4 gallery interactions is
still pending. The global dark-theme switch is tracked in #61, and the V4
preview redesign is tracked separately.

V5 process-scoped camera routing, foreground auto-reconnect after camera sleep,
bounded thumbnail/metadata storage, 7-day `.part` retention with manual
cleanup, and universal plus ABI-split releases are covered by Flutter, mock
camera, and Python release-pipeline tests. On 2026-12-17 the updated debug
build reconnected to a saved ZV-E10 on a Xiaomi Android 17 tablet, where the
original build rejected a redacted Wi-Fi name. The camera connection still
displaced the tablet's original Wi-Fi. See
[V5 acceptance](docs/wiki/V5-Acceptance.md).

## Verified on device

The V4 acceptance record covers the connected Flutter journey and exact mock
camera original-file requests, with the first-generation ZV-E10 and Android V4
run pending. See [V4 acceptance](docs/wiki/V4-Acceptance.md).

The V5 acceptance record lists local automation, release verification, and the
pending Android + first-generation ZV-E10 device matrix. See
[V5 acceptance](docs/wiki/V5-Acceptance.md).

On 2026-12-16, a physical Android 17 tablet installed the debug APK and
confirmed the v4 home screen in light/dark and portrait/landscape with no
runtime exceptions. That run did not connect a ZV-E10; the rest of the V4
device matrix remains pending.

On 2026-12-19, the Android 17 tablet installed the updated debug APK over an
existing installation and retained 10 verified completed jobs. Offline queue
rows showed real local thumbnails in portrait and landscape after adding a
verified MediaStore thumbnail fallback for older jobs without a cache key;
the full-screen local original preview, 2× zoom, blank-area dismissal, and
portrait/landscape detail layouts worked. No phone-size hardware or live
camera transfer was tested in this run; see
[V4 acceptance](docs/wiki/V4-Acceptance.md).

Later on 2026-12-19 the same tablet connected to a first-generation ZV-E10. The
calendar synced 4,988 files, gallery thumbnails and single-photo previews
(including embedded RAW previews with EXIF) rendered, and real JPEG and RAW
imports completed to `Pictures/CamPort` and `Download/CamPort`. A newly
imported RAW row initially showed the folder icon; RAW previews now seed the
queue thumbnail cache and verified RAW-family jobs can fall back to MediaStore.
The rebuilt APK was confirmed offline to show the real RAW thumbnail in the
queue, import detail, and full-screen view. The camera hotspot was no longer
scanned after reinstall, so the fixed build was not re-tested while connected;
disconnect/reconnect, batch confirmation, connected dark theme, and phone
hardware remain untested.

On 2026-12-13, a first-generation ZV-E10 and an Android device confirmed:

- PTP/IP contents transfer and paged `GetObjectInfo`.
- `GetThumb` returns roughly 160×120 JPEGs with no EXIF orientation.
- Original ARW/JPG EXIF orientation is readable (portrait `8`, landscape `1`),
  while `ObjectInfo` width/height is always 6000×4000.
- `GetObjectPropList` exposes standard MTP properties only; `0xDCD3` is
  `ImageBitDepth`, not an orientation field.

See [Sony PTP/IP protocol notes](docs/research/sony-ptpip-protocol.md) for the
full evidence and implementation notes.

On 2026-12-15, the same device pair also confirmed:

- `GetObjectPropValue (0x9803)` with Sony property `0xD8B0` returns a decodable
  1616×1080 compressed JPEG for 15/15 JPEGs without a paired RAW; the camera
  command median was 408.5 ms and P95 was 499 ms.
- The test card contained 2,664 unique RAW/JPEG pairs among 2,679 JPEGs, and a
  paired RAW embedded preview was reused when switching between the JPEG and
  RAW entries.

See [pure-JPEG preview research](docs/research/zve10-jpeg-only.md) for details.

## Architecture

- Flutter UI targeting Android; iOS is kept as a compile check only.
- `CameraSession` / `CameraAdapter` ports decouple capabilities from protocol.
- `PtpIpTransport` and `SonyPtpCameraAdapter` implement PTP/IP and Sony vendor
  operations.
- `ThumbnailRepository` and the preview service provide viewport-driven loading,
  multi-source compressed-preview fallback, bounded caches, and neighbor
  prefetching.
- Metadata snapshots keep calendar counts available across reconnects.
- A persistent transfer queue coordinates Android background transfer.
- Native `TransferNetwork` / `CameraRoutePolicy` own the process-scoped camera
  route, while Dart `AppRuntime` owns credential-based foreground reconnect,
  bounded cache retention, and temporary-file cleanup.

## Project metadata

| Item | Value |
| --- | --- |
| User-facing name | CamPort |
| Repository | `chillcharlie357/camport` |
| Dart package | `camport` |
| Local pubspec version | `0.1.0+1` (`pubspec.yaml` fallback for local builds) |
| Build version | From the pushed tag, for example `android-v1.2.3` or `ios-v1.2.3` |
| Android applicationId / namespace | `com.example.camport` |
| iOS bundle identifier | `com.example.camport` |
| Native method channel | `camport/transfer_background` |

The package and application identifiers are unified under `camport`; CamPort does
not use Sony or Imaging Edge trademarks.

## Getting started

### Requirements

- A Flutter SDK matching `pubspec.yaml` (`sdk: ^3.13.4`).
- Android SDK and a JDK for Android builds.

### Build and test

```sh
source scripts/dev.sh
tool/flutterw --no-version-check pub get
scripts/check.sh
```

`scripts/dev.sh` sets `JAVA_HOME`, the shared Android SDK, and shared caches.
`tool/flutterw` resolves the shared Flutter SDK from `$FLUTTER_ROOT`, the
repository root's `.tools/flutter`, or `$HOME/.tools/flutter`, and disables
version checks.
`scripts/check.sh` runs the CI format check, analysis, Flutter tests, Android
native unit tests and Python tests. It prints a short summary and saves full
output to `output/logs/check-*.log`.

For local device testing, prefer Flutter hot reload instead of rebuilding and
reinstalling an APK after every change:

```sh
source scripts/dev.sh
tool/flutterw --no-version-check run -d <device-id> \
  --dart-define=CAMPORT_VERBOSE_LOG=true
```

Use `r` to hot reload and `R` to hot restart in the Flutter terminal. Build a
standalone APK only when needed:

```sh
source scripts/dev.sh
tool/flutterw --no-version-check build apk --debug \
  --dart-define=CAMPORT_VERBOSE_LOG=true
```

Debug builds use a separate launcher icon and a subtle in-app `DEBUG` corner
badge; both are absent from release builds.

### Shared toolchain across worktrees

Run the following once in each new worktree so it gets its own `.dart_tool/` and
plugin configuration:

```sh
./tool/flutterw --version
./tool/flutterw pub get --offline
./tool/flutterw analyze --no-pub
./tool/flutterw test --no-pub
```

The shared toolchain uses `~/.pub-cache` and `~/.gradle` by default; override
them with `PUB_CACHE` and `GRADLE_USER_HOME`. Android SDK resolution follows
`ANDROID_HOME` / `ANDROID_SDK_ROOT`, then the standard user locations.

### Releases from tags

GitHub Actions no longer builds or publishes on every push to `main`. Push an
explicit platform tag to run checks, build the target platform, and (for
Android) publish a GitHub Release:

| Tag | Result |
| --- | --- |
| `android-v1.2.3` | Stable Android release |
| `android-v1.2.3-release` / `android-v1.2.3-stable` | Stable-channel aliases |
| `android-v1.2.3-test` / `-beta` / `-rc` / `-alpha` (optional `.N`) | Pre-release Android build; marked pre-release and not Latest |
| `ios-v1.2.3` | iOS compile check only; no Release assets |

Tags without an `android-` or `ios-` platform prefix are rejected. The version
and channel come from the tag; the Android build number comes from the workflow
run number. A rerun reuses the same draft and is idempotent once published. An
existing tag pointing at a different commit fails instead of overwriting.

Android releases publish four same-version, same-signer APKs:
`camport-<version>-android.apk` (universal fallback),
`camport-<version>-arm64-v8a.apk` (recommended for most phones),
`camport-<version>-armeabi-v7a.apk`, and
`camport-<version>-x86_64.apk`, plus `BUILD-INFO.json` and
`SHA256SUMS.txt`. The split APKs keep Flutter's ABI-specific `versionCode`
offsets while sharing one `versionName`; upgrade with the same signing key and
install one APK per device.

```sh
git tag android-v0.1.8
git push origin android-v0.1.8

# Example pre-release
git tag android-v0.1.8-beta.1
git push origin android-v0.1.8-beta.1
```

## Documentation

- [Documentation index](docs/README.md)
- [Release pipeline design](docs/superpowers/specs/2026-11-10-cicd-release-design.md)
- [Requirements and acceptance criteria](docs/requirements/sony-camera-requirements-and-acceptance.md)
- [Reconnect, gallery, and import specification](docs/requirements/android-reconnect-gallery-import-spec.md)
- [Architecture decision records](docs/adr/)
- [V5 acceptance](docs/wiki/V5-Acceptance.md)
- [Android camera Wi-Fi routing research](docs/research/android-wifi-routing.md)
- [Structured diagnostics and log schema](docs/observability/README.md)
- [Sony PTP/IP protocol notes](docs/research/sony-ptpip-protocol.md)
- [Wiki](docs/wiki/Home.md): features, roadmap, connection, and compatibility.

## Repository layout

```text
lib/        Flutter app, domain models, ports, and protocol adapters
test/       Unit and widget tests
docs/       Requirements, ADRs, research, and wiki sources
android/    Android platform shell and background transfer
ios/        iOS platform shell (compile-check only)
tool/       Flutter SDK wrapper, release helper, and diagnostic tools
scripts/    Shared development environment
.github/    PR checks and tag-triggered release workflows
```

## Contributing

- Issues are tracked in GitHub Issues; see `docs/agents/issue-tracker.md`.
- Use the canonical triage labels from `docs/agents/triage-labels.md`.
- Run `analyze` and the full test suite before opening a pull request.
- Keep diagnostics behind `assert(devLog(...))`; CI checks both the source
  convention and the release APK's AOT snapshot.

## Security and privacy

- Local-first: no cloud account is required to browse or import.
- Wi-Fi passwords are passed to the platform once and are never persisted or
  logged.
- The app only reads. It does not delete files, trigger capture, or change camera
  settings.
- Image decoders only receive explicitly allowed preview sources: bounded
  `GetThumb` thumbnails, camera-generated compressed previews, paired RAW or
  file-embedded previews within the read budget, and identity-matched imported
  local originals. Full RAW files are never decoded for previews, and previews
  never trigger a full-original download.
- Diagnostic logging is compiled out of release builds and checked in CI.

## Diagnostics and observability

Debug and Profile builds emit structured JSON Lines events with a stable
`CAMPORT_EVENT ` prefix. Events carry operation, session, gallery-scan and
import-job correlation IDs; connection, PTP, metadata, gallery, thumbnail,
preview and queue stages can therefore be analyzed without matching free-form
text.

```sh
scripts/device-acceptance.sh --events 50 --json
scripts/device-status.sh --events 5 --summary
scripts/capture-logs.sh --serial <adb-serial>
python3 tool/summarize_logs.py output/logs/camport-<timestamp>.log
python3 tool/summarize_logs.py --json output/logs/camport-*.log
```

`device-acceptance.sh` prints the device status, saves the last 50
`CAMPORT_EVENT` records to `output/logs/device-acceptance-<timestamp>.log`, and
summarizes them. Use `--events 0` for the full current logcat buffer,
`--follow` to capture until Ctrl-C and then summarize, `--json` for a sidecar
JSON summary, `--screenshot output/screen.png` to save the current device
screen, `--system-context` for a trimmed sidecar (`*.system.log`) containing
the CamPort PID, foreground-service fields, power state and time-windowed
`PowerManagerService`/`greeze`/transfer wake-lock lines, and `--serial SERIAL`
when multiple devices are attached. The granular `device-status.sh`,
`capture-logs.sh`, and `summarize_logs.py` commands remain available for
focused diagnostics.

Key buttons and saved-camera cards expose stable Flutter semantics identifiers
that surface as Android `resource-id` values in `uiautomator dump` (for example
`scan-connect`, `saved-camera-<id>`, `other-connections`, `manage-connections`).
Use those IDs instead of screenshot coordinates during device checks; see
[Diagnostics and observability](docs/wiki/Diagnostics-and-Observability.md#真机-ui-稳定定位).

Exception messages and stacks require
`--dart-define=CAMPORT_VERBOSE_LOG=true` and are redacted before output. The
same flag works with interactive `flutter run` hot reload for local testing. The
checked-in [schema and field catalog](docs/observability/log-schema.json) is
validated against the Dart source by automated tests. Release builds remove all
`assert(devLog(...))` calls, and CI rejects APKs that still contain diagnostic
prefixes.

## License

No license file is present yet. Until one is added, the source is not offered
under an open-source license.

## Acknowledgements

- [libgphoto2](https://github.com/gphoto/libgphoto2) for PTP and PTP/IP reference
  definitions.
- The Dart `image`, `archive`, `crypto`, `xml`, and `mobile_scanner` packages.
- Sony and CIPA public documentation for PTP/IP protocol context.
