import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../data/exif_metadata.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/ports/camera_adapter.dart';
import '../../domain/ports/preview_range_source.dart';
import '../../domain/models/photo_exif_metadata.dart';
import 'preview_service.dart' show previewFileVersion;

/// Reads EXIF shooting details from only the current original's header.
///
/// The loader uses the session adapter's bounded [PreviewRangeSource] at offset
/// zero. It never requests originals, never borrows a paired RAW's metadata,
/// and never derives original dimensions from a preview image. Results are
/// cached by [previewFileVersion] so a changed file version is re-read.
final class PhotoMetadataLoader {
  PhotoMetadataLoader({
    required CameraAdapter adapter,
    this.maxBytes = 64 * 1024,
    this.maxEntries = 64,
  }) : _rangeSource = adapter is PreviewRangeSource
           ? adapter as PreviewRangeSource
           : null;

  final int maxBytes;
  final int maxEntries;
  final PreviewRangeSource? _rangeSource;
  final _cache = <String, PhotoExifMetadata?>{};
  final _inFlight = <String, _PendingMetadataLoad>{};

  PhotoExifMetadata? cachedFor(CameraFile file) =>
      _cache[previewFileVersion(file)];

  Future<PhotoExifMetadata?> load(
    CameraFile file, {
    bool Function()? isNeeded,
  }) {
    final key = previewFileVersion(file);
    if (_cache.containsKey(key)) {
      return Future<PhotoExifMetadata?>.value(_cache[key]);
    }
    final source = _rangeSource;
    if (source == null || file.byteLength <= 0) {
      _remember(key, null);
      return Future<PhotoExifMetadata?>.value(null);
    }
    final consumer = _MetadataConsumer(isNeeded ?? () => true);
    if (!consumer.isNeeded()) return Future<PhotoExifMetadata?>.value(null);
    var pending = _inFlight[key];
    if (pending == null) {
      pending = _PendingMetadataLoad();
      _inFlight[key] = pending;
      pending.consumers.add(consumer);
      final length = math.min(maxBytes, file.byteLength);
      unawaited(_read(source, file, key, length, pending));
    } else {
      pending.consumers.add(consumer);
    }
    return consumer.completer.future;
  }

  Future<void> _read(
    PreviewRangeSource source,
    CameraFile file,
    String key,
    int length,
    _PendingMetadataLoad pending,
  ) async {
    bool needed() => pending.consumers.any((consumer) => consumer.isNeeded());
    var completedRead = false;
    PhotoExifMetadata? metadata;
    try {
      if (needed()) {
        final read = source.openPreviewRanges(file, isNeeded: needed);
        final bytes = await read(0, length);
        if (needed()) {
          completedRead = true;
          if (bytes != null && bytes.isNotEmpty) {
            final prefix = bytes.length > maxBytes
                ? Uint8List.sublistView(bytes, 0, maxBytes)
                : bytes;
            metadata = readPhotoExifMetadata(prefix);
          }
        }
      }
    } catch (_) {
      completedRead = needed();
      metadata = null;
    }
    if (identical(_inFlight[key], pending)) _inFlight.remove(key);
    if (completedRead && needed()) {
      _remember(key, metadata);
    }
    for (final consumer in pending.consumers) {
      if (consumer.completer.isCompleted) continue;
      consumer.completer.complete(consumer.isNeeded() ? metadata : null);
    }
  }

  void _remember(String key, PhotoExifMetadata? metadata) {
    _cache.remove(key);
    _cache[key] = metadata;
    while (_cache.length > maxEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  void clear() {
    _cache.clear();
    _inFlight.clear();
  }
}

final class _PendingMetadataLoad {
  final consumers = <_MetadataConsumer>[];
}

final class _MetadataConsumer {
  _MetadataConsumer(this.isNeeded);

  final bool Function() isNeeded;
  final completer = Completer<PhotoExifMetadata?>();
}
