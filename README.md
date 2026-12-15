# CamPort

**English** | [简体中文](README.zh-CN.md)

CamPort is a local-first, cross-platform photo browser and importer for Sony
cameras, built with Flutter. It connects over Wi-Fi, lists media on demand, and
transfers only the originals you select — never the whole memory card.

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

- QR-code Wi-Fi provisioning for Sony `W1:` and standard `WIFI:` codes, joining
  the camera access point through the platform Wi-Fi API.
- SSDP discovery limited to the local network; arbitrary address scanning is not
  performed.
- Saved-camera reconnect from a credential store, with camera identity
  verification before a session or transfer queue is reused.
- PTP/IP command and event channels, including Sony Smartphone Connect
  contents-transfer negotiation.

### Gallery and preview

- Paged metadata listing: 8 items first, then 20 per page by default. Page size
  is adjustable in the gallery display settings.
- On-demand thumbnails with a bounded scheduler, memory budget, and disk cache.
  Originals are never decoded to produce thumbnails.
- Format filters (RAW, JPEG, PNG, MP4), same-name RAW/JPG/PNG merge, and a
  capture-date calendar.
- Full-screen swipe preview with zoom, position counter, and per-file import
  state.
- Thumbnails and previews resolve [orientation](docs/research/sony-ptpip-protocol.md#拍摄方向)
  on demand and apply it once. Original file bytes stay unchanged.

### Import

- Downloads only the originals the user selects, preserving exact source bytes
  (no resize, transcode, or re-encode).
- Verified `.part` writes with rollback; a persistent queue supports pause,
  cancel, retry, and restart recovery.
- Shared-storage verification on Android.
- Android and iOS background transfer through native channels.

## Status

CamPort is Android-first and keeps iOS as a compile check only. Desktop builds
(macOS and Windows) are no longer part of the build or release pipeline. The
first-generation Sony ZV-E10 is the reference
device. Protocol, queue, and UI behavior are covered by automated tests, and the
connection, metadata, thumbnail, and orientation paths have been verified on a
real ZV-E10. Full hardware acceptance and performance baselines are still in
progress, so CamPort does not yet claim broad model compatibility or benchmark
superiority over other apps.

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

## Architecture

- Flutter UI for Android and iOS (Android is the primary target).
- `CameraSession` / `CameraAdapter` ports decouple capabilities from protocol.
- `PtpIpTransport` and `SonyPtpCameraAdapter` implement PTP/IP and Sony vendor
  operations.
- `ThumbnailRepository` provides viewport-driven loading and bounded caching.
- A persistent transfer queue coordinates platform background channels.

## Project metadata

| Item | Value |
| --- | --- |
| User-facing name | CamPort |
| Repository | `chillcharlie357/camport` |
| Dart package | `camport` |
| Current version | `0.1.0+1` |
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
tool/flutterw --no-version-check build apk --debug
```

`scripts/dev.sh` sets `JAVA_HOME`, the shared Android SDK, and shared caches.
`tool/flutterw` resolves the pinned Flutter SDK and disables version checks.
`scripts/check.sh` runs the CI format check, analysis, Flutter tests and Python
tests. It prints a short summary and saves full output to `output/logs/check-*.log`.

For a verbose debug build on Android:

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

## Documentation

- [Documentation index](docs/README.md)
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
ios/        iOS platform shell and background transfer
macos/      macOS platform shell
windows/    Windows platform shell
tool/       Flutter SDK wrapper
scripts/    Shared development environment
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
- Only `GetThumb` bytes reach image decoders; RAW data is never decoded for
  thumbnails.
- Diagnostic logging is compiled out of release builds and checked in CI.

## Diagnostics and observability

Debug and Profile builds emit structured JSON Lines events with a stable
`CAMPORT_EVENT ` prefix. Events carry operation, session, gallery-scan and
import-job correlation IDs; connection, PTP, metadata, gallery, thumbnail,
preview and queue stages can therefore be analyzed without matching free-form
text.

```sh
scripts/device-status.sh --events 5 --summary
scripts/capture-logs.sh --serial <adb-serial>
python3 tool/summarize_logs.py output/logs/camport-<timestamp>.log
python3 tool/summarize_logs.py --json output/logs/camport-*.log
```

For multiple devices, use `--serial SERIAL`. Add `--screenshot output/screen.png`
to `device-status.sh` only when you want to save the current device screen.

Exception messages and stacks require
`--dart-define=CAMPORT_VERBOSE_LOG=true` and are redacted before output. The
checked-in [schema and field catalog](docs/observability/log-schema.json) are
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
