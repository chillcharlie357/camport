import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../data/dev_log.dart';
import '../../data/embedded_preview.dart';
import '../../data/local/thumbnail_disk_cache.dart';
import '../../data/preview_codec.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/models/transfer_job.dart';
import '../../domain/ports/camera_adapter.dart';
import '../../domain/ports/camera_preview_source.dart';
import '../../domain/ports/preview_range_source.dart';
import '../../domain/ports/raw_preview_source.dart';
import 'thumbnail_repository.dart';

enum PreviewOrigin {
  imported,
  cameraJpeg,
  largeThumbnail,
  embedded,
  thumbnail,
  pairedRaw,
}

enum PreviewQuality { compressed, embeddedPreview, thumbnail }

enum PreviewPriority { current, nearby }

final class PreviewImage {
  PreviewImage._(PreviewPixels pixels, this.source, this.version)
    : bytes = pixels.bytes.asUnmodifiableView(),
      width = pixels.width,
      height = pixels.height,
      format = pixels.format;

  /// Wraps an already encoded JPEG or PNG preview.
  factory PreviewImage.fromEncoded({
    required Uint8List bytes,
    required PreviewOrigin source,
    required String version,
  }) {
    final pixels = inspectPreview(bytes);
    if (pixels == null) {
      throw ArgumentError.value(bytes, 'bytes', 'Expected encoded JPEG or PNG');
    }
    return PreviewImage._(pixels, source, version);
  }

  final Uint8List bytes;
  final int width;
  final int height;
  final CameraFileFormat format;
  final PreviewOrigin source;
  final String version;

  PreviewQuality get quality => switch (source) {
    PreviewOrigin.embedded ||
    PreviewOrigin.pairedRaw => PreviewQuality.embeddedPreview,
    PreviewOrigin.thumbnail ||
    PreviewOrigin.largeThumbnail => PreviewQuality.thumbnail,
    _ => PreviewQuality.compressed,
  };
}

typedef PairedRawLookup = CameraFile? Function(CameraFile jpeg);

final class _PreviewRequest {
  final consumers = <bool Function()>[];
  late final Future<PreviewImage?> result;
  PreviewPriority? priority;

  bool needed() => consumers.any((interested) => interested());
}

final class _PreviewTurn {
  _PreviewTurn(this.request);

  final _PreviewRequest request;
  final done = Completer<bool>();
}

String previewFileVersion(CameraFile file) => jsonEncode([
  file.id,
  file.directory,
  file.name,
  file.format.name,
  file.thumbnailKey,
  file.byteLength,
  file.capturedAt?.toIso8601String(),
]);

final class PreviewService {
  PreviewService({
    required this.thumbnails,
    this.cameraId,
    this.jobs,
    this.readImported,
    this.rawPreviews,
    this.pairedRawFor,
    this.maxMemoryBytes = 24 * 1024 * 1024,
  });

  final ThumbnailRepository thumbnails;
  final String? cameraId;
  final Iterable<TransferJob> Function()? jobs;
  final Future<Uint8List> Function(TransferJob)? readImported;
  final RawPreviewSource? rawPreviews;
  final PairedRawLookup? pairedRawFor;
  final int maxMemoryBytes;
  static const int _slowStageMs = 750;
  final _memory = <String, PreviewImage>{};
  final _pending = <String, _PreviewRequest>{};
  final _turns = <_PreviewTurn>[];
  bool _turnActive = false;
  int _bytes = 0;
  int _epoch = 0;
  bool _disposed = false;

  String _key(String version, int edge) =>
      jsonEncode(['preview-v2', cameraId, thumbnails.namespace, version, edge]);

  String _embeddedKey(CameraFile raw, int edge) => jsonEncode([
    'embedded-raw-v2',
    cameraId,
    thumbnails.namespace,
    previewFileVersion(raw),
    edge,
  ]);

  CameraFile? _pairedRaw(CameraFile file) {
    final lookup = pairedRawFor;
    if (lookup == null ||
        file.format != CameraFileFormat.jpeg ||
        file.directory?.trim().isNotEmpty != true ||
        file.thumbnailKey?.isNotEmpty != true ||
        file.capturedAt == null) {
      return null;
    }
    final raw = lookup(file);
    if (raw == null ||
        raw.format != CameraFileFormat.raw ||
        raw.id == file.id ||
        raw.directory?.trim().isNotEmpty != true ||
        raw.thumbnailKey?.isNotEmpty != true ||
        raw.capturedAt?.toUtc() != file.capturedAt?.toUtc() ||
        photoIdentity(raw, cameraId: cameraId) !=
            photoIdentity(file, cameraId: cameraId)) {
      return null;
    }
    return raw;
  }

  String _versionFor(CameraFile file, CameraFile? pairedRaw) =>
      pairedRaw == null
      ? previewFileVersion(file)
      : jsonEncode([
          'paired-raw-v1',
          previewFileVersion(file),
          previewFileVersion(pairedRaw),
        ]);

  String versionFor(CameraFile file) => _versionFor(file, _pairedRaw(file));

  PreviewImage _alias(
    PreviewImage image,
    PreviewOrigin source,
    String version,
  ) {
    if (image.source == source && image.version == version) return image;
    return PreviewImage._(
      (
        bytes: image.bytes,
        width: image.width,
        height: image.height,
        format: image.format,
      ),
      source,
      version,
    );
  }

  PreviewImage? _memoryHit(String key) {
    final hit = _memory.remove(key);
    if (hit != null) _memory[key] = hit;
    return hit;
  }

  PreviewImage? cached(CameraFile file, {int maxEdge = 2048}) {
    final paired = _pairedRaw(file);
    final version = _versionFor(file, paired);
    final hit = _memoryHit(_key(version, maxEdge));
    if (hit != null) return hit;
    final raw = file.format == CameraFileFormat.raw ? file : paired;
    if (raw == null) return null;
    final shared = _memoryHit(_embeddedKey(raw, maxEdge));
    if (shared == null ||
        !_isUseful(file, shared.width, shared.height, maxEdge)) {
      return null;
    }
    return paired == null
        ? shared
        : _alias(shared, PreviewOrigin.pairedRaw, version);
  }

  /// Drops a decoded preview that the image widget rejected.
  void invalidate(CameraFile file, {int maxEdge = 2048}) {
    final paired = _pairedRaw(file);
    final key = _key(_versionFor(file, paired), maxEdge);
    final removed = _memory.remove(key);
    if (removed != null) _bytes -= removed.bytes.length;
    final raw = file.format == CameraFileFormat.raw ? file : paired;
    if (raw != null) {
      final shared = _memory.remove(_embeddedKey(raw, maxEdge));
      if (shared != null) _bytes -= shared.bytes.length;
    }
  }

  Future<PreviewImage?> _share(
    String key,
    bool Function() interested,
    Future<PreviewImage?> Function(_PreviewRequest request) start, {
    PreviewPriority? priority,
  }) {
    final existing = _pending[key];
    if (existing != null) {
      if (!existing.needed()) {
        _pending.remove(key);
      } else {
        existing.consumers.add(interested);
        if (priority == PreviewPriority.current) existing.priority = priority;
        return existing.result;
      }
    }
    final request = _PreviewRequest()
      ..priority = priority
      ..consumers.add(interested);
    _pending[key] = request;
    request.result = start(request).whenComplete(() {
      if (identical(_pending[key], request)) _pending.remove(key);
    });
    return request.result;
  }

  Future<PreviewImage?> loadPreview(
    CameraFile file, {
    int maxEdge = 2048,
    bool Function()? isNeeded,
    PreviewPriority? priority,
  }) {
    if (_disposed || maxEdge <= 0 || isNeeded?.call() == false) {
      return Future.value(null);
    }
    final hit = cached(file, maxEdge: maxEdge);
    if (hit != null) return Future.value(hit);
    final paired = _pairedRaw(file);
    final version = _versionFor(file, paired);
    final key = _key(version, maxEdge);
    final epoch = _epoch;
    bool interested() => epoch == _epoch && (isNeeded?.call() ?? true);
    final raw = paired ?? (file.format == CameraFileFormat.raw ? file : null);
    if (raw != null) {
      _pending[_embeddedKey(raw, maxEdge)]?.consumers.add(interested);
    }
    return _share(key, interested, (request) async {
      final image = await _resolve(
        file,
        maxEdge,
        key,
        epoch,
        version,
        paired,
        request,
      );
      return request.needed() && versionFor(file) == version ? image : null;
    }, priority: priority);
  }

  Future<PreviewImage?> _readDisk(
    CameraFile file,
    int edge,
    String key,
    int epoch,
    String version, {
    bool embeddedOnly = false,
  }) async {
    final disk = file.thumbnailKey?.isNotEmpty == true
        ? thumbnails.diskCache
        : null;
    final diagnostic = thumbnails.diagnostic;
    if (disk != null) {
      final watch = Stopwatch()..start();
      var result = 'miss';
      try {
        final data = await disk.read(key);
        if (data != null &&
            data.length > 1 &&
            data.first < PreviewOrigin.thumbnail.index &&
            (!embeddedOnly || data.first == PreviewOrigin.embedded.index)) {
          final pixels = inspectPreview(Uint8List.sublistView(data, 1));
          if (pixels != null &&
              pixels.width > 0 &&
              pixels.height > 0 &&
              math.max(pixels.width, pixels.height) <= edge) {
            if (epoch != _epoch) return null;
            final hit = PreviewImage._(
              pixels,
              PreviewOrigin.values[data.first],
              version,
            );
            _store(key, hit);
            result = 'hit';
            return hit;
          }
        }
      } catch (_) {
      } finally {
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.previewStage,
              context: diagnostic,
              fields: {
                'file_id': file.id,
                'stage': embeddedOnly ? 'embedded_disk_cache' : 'disk_cache',
                'result': result,
                'cache_hit': result == 'hit',
                'elapsed_ms': watch.elapsedMilliseconds,
              },
            ),
            verboseOnly: true,
          ),
        );
      }
    }
    return null;
  }

  Future<PreviewImage?> _resolve(
    CameraFile file,
    int edge,
    String key,
    int epoch,
    String version,
    CameraFile? pairedRaw,
    _PreviewRequest request,
  ) async {
    final needed = request.needed;
    final diagnostic = thumbnails.diagnostic;
    final hit = await _readDisk(file, edge, key, epoch, version);
    if (!needed() || version != versionFor(file)) return null;
    if (hit != null) return hit;
    PreviewImage? result;
    if (isPhoto(file)) {
      final localWatch = Stopwatch()..start();
      var localResult = 'miss';
      try {
        result = await _local(file, edge, version);
        if (result != null) localResult = 'hit';
      } catch (_) {
        localResult = 'error';
      }
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.previewStage,
            context: diagnostic,
            fields: {
              'file_id': file.id,
              'stage': 'local_import',
              'result': localResult,
              'cache_hit': localResult == 'hit',
              'local_ms': localWatch.elapsedMilliseconds,
              'elapsed_ms': localWatch.elapsedMilliseconds,
            },
          ),
          verboseOnly: true,
        ),
      );
      if (!needed()) return null;
      if (result != null) {
        _remember(file, key, result);
        return result;
      }
    }
    final queue = request.priority != null;
    if (queue) {
      final watch = Stopwatch()..start();
      final granted = await _enterTurn(request);
      final active = granted && needed() && versionFor(file) == version;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.previewStage,
            context: diagnostic,
            fields: {
              'file_id': file.id,
              'stage': 'viewer_queue',
              'prefetched': request.priority == PreviewPriority.nearby,
              'result': active ? 'started' : 'cancelled',
              'queue_wait_ms': watch.elapsedMilliseconds,
            },
          ),
          verboseOnly: true,
        ),
      );
      if (!active) {
        if (granted) _leaveTurn();
        return null;
      }
    }
    try {
      return await _loadCamera(
        file,
        edge,
        key,
        epoch,
        version,
        pairedRaw,
        needed,
      );
    } finally {
      if (queue) _leaveTurn();
    }
  }

  Future<bool> _enterTurn(_PreviewRequest request) {
    final turn = _PreviewTurn(request);
    _turns.add(turn);
    _pumpTurns();
    return turn.done.future;
  }

  void _pumpTurns() {
    _turns.removeWhere((turn) {
      if (turn.request.needed()) return false;
      turn.done.complete(false);
      return true;
    });
    if (_turnActive) return;
    if (_turns.isEmpty) return;
    final next = _turns.firstWhere(
      (turn) => turn.request.priority == PreviewPriority.current,
      orElse: () => _turns.first,
    );
    _turns.remove(next);
    _turnActive = true;
    next.done.complete(true);
  }

  void _leaveTurn() {
    if (!_turnActive) return;
    _turnActive = false;
    _pumpTurns();
  }

  Future<PreviewImage?> _loadCamera(
    CameraFile file,
    int edge,
    String key,
    int epoch,
    String version,
    CameraFile? pairedRaw,
    bool Function() needed,
  ) async {
    final diagnostic = thumbnails.diagnostic;
    PreviewImage? result;
    var shared = false;
    if (isPhoto(file)) {
      final remoteWatch = Stopwatch()..start();
      var remoteResult = 'miss';
      try {
        final remote = await _remote(
          file,
          edge,
          version,
          epoch,
          pairedRaw,
          needed,
        );
        result = remote?.image;
        shared = remote?.shared == true;
        if (result != null) remoteResult = 'hit';
        if (!needed()) remoteResult = 'cancelled';
      } on CameraFileMissingException catch (error) {
        remoteResult = 'missing';
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.previewStage,
              level: DiagnosticLogLevel.warning,
              context: diagnostic,
              fields: {
                'file_id': file.id,
                'stage': 'remote',
                'result': remoteResult,
                'remote_ms': remoteWatch.elapsedMilliseconds,
                'elapsed_ms': remoteWatch.elapsedMilliseconds,
              },
            ),
            verboseOnly: true,
          ),
        );
        if (needed() && error.fileId == file.id) {
          thumbnails.onFileMissing?.call(file);
        }
        return null;
      }
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.previewStage,
            context: diagnostic,
            fields: {
              'file_id': file.id,
              'stage': 'remote',
              'result': remoteResult,
              'remote_ms': remoteWatch.elapsedMilliseconds,
              'elapsed_ms': remoteWatch.elapsedMilliseconds,
            },
          ),
          verboseOnly: true,
        ),
      );
    }
    if (!needed() || version != versionFor(file)) return null;
    if (result == null) {
      final watch = Stopwatch()..start();
      var fallbackResult = 'miss';
      try {
        final bytes = await thumbnails.loadForPreview(file, isNeeded: needed);
        if (bytes == null || !needed()) return null;
        final pixels = await preparePreview(
          bytes,
          edge,
          trustedDisplayImage: true,
        );
        if (pixels == null) return null;
        fallbackResult = 'hit';
        return PreviewImage._(pixels, PreviewOrigin.thumbnail, version);
      } finally {
        final elapsedMs = watch.elapsedMilliseconds;
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.previewStage,
              context: diagnostic,
              fields: {
                'file_id': file.id,
                'stage': 'thumbnail_fallback',
                'result': fallbackResult,
                'thumbnail_ms': elapsedMs,
                'elapsed_ms': elapsedMs,
              },
            ),
            verboseOnly: true,
          ),
        );
      }
    }
    if (!shared) _remember(file, key, result);
    return result;
  }

  void _remember(CameraFile file, String key, PreviewImage result) {
    _store(key, result);
    _rememberQueueThumbnail(file, result);
    final disk = thumbnails.diskCache;
    if (file.thumbnailKey?.isNotEmpty == true &&
        disk != null &&
        result.bytes.length < disk.maxEntryBytes) {
      final data = Uint8List(result.bytes.length + 1)
        ..first = result.source.index
        ..setAll(1, result.bytes);
      unawaited(disk.write(key, data).catchError((_) {}));
    }
  }

  void _rememberQueueThumbnail(CameraFile file, PreviewImage result) {
    if (file.format != CameraFileFormat.raw) return;
    final disk = thumbnails.diskCache;
    final version = file.thumbnailKey;
    if (disk == null || version == null || version.isEmpty) return;
    final key = ThumbnailDiskCache.keyFor(
      thumbnails.namespace,
      file.id,
      version,
      file.byteLength,
      file.capturedAt,
    );
    unawaited(_writeQueueThumbnail(disk, key, result));
  }

  Future<void> _writeQueueThumbnail(
    ThumbnailDiskCache disk,
    String key,
    PreviewImage result,
  ) async {
    try {
      final existing = await disk.read(key);
      if (existing != null && existing.isNotEmpty) return;
      final pixels = await preparePreview(
        result.bytes,
        CameraAdapter.maxThumbnailEdge,
      );
      final bytes = pixels?.bytes;
      if (bytes == null || bytes.isEmpty) return;
      await disk.write(key, bytes);
    } catch (_) {
      // A cache is disposable and must never disrupt previewing.
    }
  }

  Future<PreviewImage?> _local(
    CameraFile file,
    int edge,
    String version,
  ) async {
    final read = readImported;
    if (read == null ||
        cameraId == null ||
        cameraId!.isEmpty ||
        file.thumbnailKey?.isNotEmpty != true ||
        file.byteLength > 64 * 1024 * 1024 ||
        file.format == CameraFileFormat.raw) {
      return null;
    }
    for (final job in jobs?.call() ?? const <TransferJob>[]) {
      if (job.state != TransferState.completed ||
          job.publishState != PublishState.published ||
          job.cameraId != cameraId ||
          job.cameraFileId != file.id ||
          job.sourceVersion != file.thumbnailKey ||
          job.sourceName != file.name ||
          job.sourceDirectory != file.directory ||
          job.sourceCapturedAt?.toUtc() != file.capturedAt?.toUtc() ||
          job.totalBytes != file.byteLength ||
          job.checksum == null ||
          (job.verification != null &&
              job.verification != PublicationStatus.matched)) {
        continue;
      }
      final bytes = await read(job);
      if (bytes.length != file.byteLength) return null;
      final pixels = await preparePreview(bytes, edge, checksum: job.checksum);
      if (pixels == null) return null;
      return PreviewImage._(pixels, PreviewOrigin.imported, version);
    }
    return null;
  }

  Future<({PreviewImage image, bool shared})?> _remote(
    CameraFile file,
    int edge,
    String version,
    int epoch,
    CameraFile? pairedRaw,
    bool Function() needed,
  ) async {
    final adapter = thumbnails.adapter;
    final camera = adapter is CameraPreviewSource
        ? adapter as CameraPreviewSource
        : null;
    final raw =
        rawPreviews ??
        (adapter is RawPreviewSource ? adapter as RawPreviewSource : null);
    final cameraMethods = <PreviewMethod>{};
    if (camera != null) {
      try {
        final device = camera.previewDevice(file);
        if (device.format == file.format) {
          cameraMethods.addAll(camera.verifiedPreviewMethods(device));
        }
      } catch (_) {}
    }
    final methods = <PreviewMethod>{};
    if (pairedRaw != null && adapter is PreviewRangeSource) {
      methods.add(PreviewMethod.embedded);
    }
    methods.addAll(cameraMethods);
    if (file.format == CameraFileFormat.raw && raw != null) {
      methods.add(PreviewMethod.largeThumbnail);
    }
    final prefixOnlyJpeg =
        file.format == CameraFileFormat.jpeg &&
        pairedRaw == null &&
        adapter is PreviewPrefixCapability &&
        (adapter as PreviewPrefixCapability).previewRequiresPrefixRead;
    if (adapter is PreviewRangeSource && !prefixOnlyJpeg) {
      methods.add(PreviewMethod.embedded);
    }
    final budget = math.min(
      EmbeddedPreviewReader.maxBytes,
      file.byteLength - 1,
    );
    for (final method in methods) {
      if (!needed()) return null;
      final methodWatch = Stopwatch()..start();
      var methodResult = 'miss';
      var ranges = 0;
      var rangeMs = 0;
      var bytesLength = 0;
      Object? methodError;
      StackTrace? methodStack;
      try {
        Uint8List? bytes;
        var orientation = 1;
        var trusted = false;
        var origin = switch (method) {
          PreviewMethod.cameraJpeg => PreviewOrigin.cameraJpeg,
          PreviewMethod.largeThumbnail => PreviewOrigin.largeThumbnail,
          PreviewMethod.embedded => PreviewOrigin.embedded,
        };
        void observeRange(Duration elapsed) {
          ranges++;
          rangeMs += elapsed.inMilliseconds;
        }

        if (method == PreviewMethod.embedded) {
          if (adapter is! PreviewRangeSource) continue;
          if (pairedRaw != null || file.format == CameraFileFormat.raw) {
            final shared = await _embeddedFromRaw(
              pairedRaw ?? file,
              edge,
              epoch,
              needed,
              onRange: observeRange,
            );
            if (shared == null ||
                epoch != _epoch ||
                !_isUseful(file, shared.width, shared.height, edge)) {
              continue;
            }
            bytesLength = shared.bytes.length;
            methodResult = 'hit';
            final image = pairedRaw == null
                ? shared
                : _alias(shared, PreviewOrigin.pairedRaw, version);
            return (image: image, shared: true);
          }
          if (file.format == CameraFileFormat.jpeg &&
              adapter is PreviewPrefixCapability &&
              (adapter as PreviewPrefixCapability).previewRequiresPrefixRead) {
            continue;
          }
          final reader = EmbeddedPreviewReader(
            adapter as PreviewRangeSource,
            onRange: observeRange,
            isNeeded: needed,
          );
          final preview = await reader.read(file);
          if (preview == null) continue;
          bytes = preview.bytes;
          orientation = preview.orientation;
        } else if (method == PreviewMethod.largeThumbnail &&
            file.format == CameraFileFormat.raw &&
            raw != null &&
            !cameraMethods.contains(method)) {
          final preview = await raw.loadRawPreview(file);
          if (preview == null) continue;
          bytes = preview.bytes;
          trusted = true;
          if (preview.quality == RawPreviewQuality.embeddedPreview) {
            origin = PreviewOrigin.embedded;
          }
        } else if (camera != null &&
            cameraMethods.contains(method) &&
            budget > 0) {
          bytes = await camera.requestPreview(
            file,
            method,
            maxEdge: edge,
            maxBytes: budget,
          );
        } else {
          continue;
        }
        if (bytes == null ||
            bytes.isEmpty ||
            bytes.length > EmbeddedPreviewReader.maxBytes ||
            (!trusted && bytes.length > budget) ||
            !needed()) {
          continue;
        }
        bytesLength = bytes.length;
        final pixels = await preparePreview(
          bytes,
          edge,
          orientation: orientation,
          trustedDisplayImage: trusted,
        );
        if (pixels == null ||
            !_isUseful(file, pixels.width, pixels.height, edge)) {
          continue;
        }
        methodResult = 'hit';
        return (image: PreviewImage._(pixels, origin, version), shared: false);
      } on CameraFileMissingException catch (error) {
        methodResult = 'missing';
        if (pairedRaw == null || error.fileId != pairedRaw.id) rethrow;
      } catch (error, stack) {
        methodError = error;
        methodStack = stack;
        methodResult = 'error';
        continue;
      } finally {
        final elapsedMs = methodWatch.elapsedMilliseconds;
        final slow = elapsedMs > _slowStageMs;
        final failed = methodError != null;
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.previewStage,
              status: failed ? DiagnosticStatus.error : DiagnosticStatus.ok,
              level: failed || slow
                  ? DiagnosticLogLevel.warning
                  : DiagnosticLogLevel.trace,
              context: thumbnails.diagnostic,
              fields: {
                'file_id': file.id,
                'stage': 'remote_method',
                'method': pairedRaw != null && method == PreviewMethod.embedded
                    ? PreviewOrigin.pairedRaw.name
                    : method.name,
                'result': needed() ? methodResult : 'cancelled',
                'bytes': bytesLength,
                'ranges': ranges,
                'range_ms': rangeMs,
                'elapsed_ms': elapsedMs,
                if (slow) ...{'slow': true, 'threshold_ms': _slowStageMs},
              },
              error: failed
                  ? DiagnosticError.from(
                      methodError!,
                      methodStack,
                      stage: 'remote_method',
                    )
                  : null,
            ),
            verboseOnly: true,
          ),
        );
      }
    }
    return null;
  }

  bool _isUseful(CameraFile file, int width, int height, int edge) {
    final thumb = thumbnails.stateFor(file).bytes;
    final size = thumb == null ? null : inspectPreview(thumb);
    return math.max(width, height) >
        math.min(
          edge - 1,
          size == null ? 160 : math.max(size.width, size.height),
        );
  }

  Future<PreviewImage?> _embeddedFromRaw(
    CameraFile raw,
    int edge,
    int epoch,
    bool Function() needed, {
    PreviewRangeObserver? onRange,
  }) async {
    final key = _embeddedKey(raw, edge);
    final cached = _memoryHit(key);
    if (cached != null) return cached;
    return _share(key, needed, (request) {
      return _resolveEmbeddedFromRaw(
        raw,
        edge,
        epoch,
        key,
        onRange,
        request.needed,
      );
    });
  }

  Future<PreviewImage?> _resolveEmbeddedFromRaw(
    CameraFile raw,
    int edge,
    int epoch,
    String key,
    PreviewRangeObserver? onRange,
    bool Function() needed,
  ) async {
    final rawVersion = previewFileVersion(raw);
    final hit = await _readDisk(
      raw,
      edge,
      key,
      epoch,
      rawVersion,
      embeddedOnly: true,
    );
    if (!needed()) return null;
    if (hit != null) return hit;
    final adapter = thumbnails.adapter;
    if (adapter is! PreviewRangeSource) return null;
    final reader = EmbeddedPreviewReader(
      adapter as PreviewRangeSource,
      onRange: onRange,
      isNeeded: needed,
    );
    final preview = await reader.read(raw);
    if (preview == null || !needed()) return null;
    final pixels = await preparePreview(
      preview.bytes,
      edge,
      orientation: preview.orientation,
    );
    if (pixels == null || !_isUseful(raw, pixels.width, pixels.height, edge)) {
      return null;
    }
    if (epoch != _epoch) return null;
    final image = PreviewImage._(pixels, PreviewOrigin.embedded, rawVersion);
    _remember(raw, key, image);
    return image;
  }

  void _store(String key, PreviewImage image) {
    if (image.bytes.length > maxMemoryBytes) return;
    _memory[key] = image;
    _bytes += image.bytes.length;
    while (_bytes > maxMemoryBytes) {
      _bytes -= _memory.remove(_memory.keys.first)!.bytes.length;
    }
  }

  void clear() {
    _epoch++;
    _memory.clear();
    _pending.clear();
    _pumpTurns();
    _bytes = 0;
  }

  void dispose() {
    _disposed = true;
    clear();
  }
}
