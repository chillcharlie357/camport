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
- Manual address and port errors are corrected in place and reused by retry;
  non-LAN addresses and ports outside 1–65535 are rejected before any network
  work starts.
- Connection progress shows the actual stage: waiting for the camera network,
  discovering the camera, and reading camera information. Cancel invalidates the
  in-flight attempt so a late result never opens the gallery; failures offer
  retry or a fresh QR scan.
- QR-code Wi-Fi provisioning for Sony `W1:` and standard `WIFI:` codes, joining
  the camera access point through Android's `WifiNetworkSpecifier`.
- SSDP discovery limited to the local network; arbitrary address scanning is not
  performed.
- Saved-camera reconnect from a credential store, with camera identity
  verification before a session or transfer queue is reused.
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
  separately, and format filters update the counts. A cached metadata snapshot
  appears immediately on reconnect and is replaced only after a full
  verification succeeds. Returning from the gallery keeps the complete result
  instead of falling back to the first batch.
- **Full gallery** opens at the selected date and groups entries by capture
  date. It scrolls vertically only and pages in both directions like a database
  cursor. Only visible thumbnails and the next row are requested, with a bounded
  scheduler, a 32 MiB memory LRU, and a bounded disk cache; importing drops
  thumbnail concurrency to one.
- **Single-photo preview** opens from the gallery, swipes horizontally between
  adjacent files, supports zoom, and prefetches neighboring previews on both
  sides. The current image takes priority and uses a compressed preview or a
  paired RAW embedded preview where available.
- **Compressed preview fallback**: valid local cache or imported original,
  unique paired RAW embedded preview, camera-generated Sony JPEG preview
  (`0x9803` + `0xD8B0` on the verified ZV-E10 path), bounded embedded preview,
  then thumbnail fallback. Preview memory is capped at 24 MiB. CamPort never
  downloads a complete RAW or JPEG just to generate a preview.
- Format filters (RAW, JPEG, PNG, MP4) and same-name RAW/JPG/PNG merge.
- Calendar, gallery, and viewer share one selection state. The bottom bar shows
  exactly “已选 X 个文件” (“X files selected”), with no date breakdown. Files
  removed on the camera are deselected automatically, and selection is cleared
  only after switching cameras or confirming an import.
- Thumbnails and previews resolve [orientation](docs/research/sony-ptpip-protocol.md#拍摄方向)
  on demand and apply it once. Original file bytes stay unchanged.

### Import

- Downloads only the originals the user selects, preserving exact source bytes
  (no resize, transcode, or re-encode).
- Verified `.part` writes with rollback; a persistent queue supports pause,
  cancel, retry, and restart recovery.
- Shared-storage verification on Android.
- Android background transfer through a native foreground service; the iOS
  method-channel path is kept for compile checks and has not been verified on a
  physical device.

## Status

CamPort is Android-first and keeps iOS as a compile check only. Desktop
platforms are no longer part of the build or release pipeline. The
first-generation Sony ZV-E10 is the reference device. Protocol, queue, and UI
behavior are covered by automated tests, and the connection, metadata,
calendar, gallery pagination, thumbnail, orientation, and compressed-preview
paths have been verified on a real ZV-E10. Full hardware acceptance and
performance baselines are still in progress, so CamPort does not yet claim
broad model compatibility or benchmark superiority over other apps.

The v4 home and camera-management flow is covered by widget and runtime tests
plus a local mock PTP/IP camera (success, refused connection, timeout, identity
mismatch, and re-entry after forgetting). Light/dark and portrait/landscape
checks are automated; physical-device acceptance of the redesigned screens is
still pending.

Remote capture, live view, camera settings, USB/MTP import, and rating write-back
are out of scope for the first release.

## Verified on device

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
`scripts/check.sh` runs the CI format check, analysis, Flutter tests and Python
tests. It prints a short summary and saves full output to `output/logs/check-*.log`.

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
screen, and `--serial SERIAL` when multiple devices are attached. The granular
`device-status.sh`, `capture-logs.sh`, and `summarize_logs.py` commands remain
available for focused diagnostics.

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
