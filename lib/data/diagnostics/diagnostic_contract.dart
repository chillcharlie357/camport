import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// Stable event names for the machine-readable diagnostic stream.
///
/// Add or rename an event here and in `docs/observability/log-schema.json`
/// together. Tests keep the catalog and documentation in sync.
abstract final class DiagnosticEvents {
  static const appStarted = 'app.started';
  static const appClosed = 'app.closed';

  static const networkPrepared = 'network.prepared';
  static const networkPrepareFailed = 'network.prepare.failed';
  static const networkReleased = 'network.released';
  static const networkReleaseFailed = 'network.release.failed';
  static const networkRouteMismatch = 'network.route_mismatch';
  static const networkJoined = 'network.joined';
  static const networkJoinFailed = 'network.join.failed';

  static const discoveryStarted = 'discovery.started';
  static const discoveryCompleted = 'discovery.completed';
  static const discoveryFailed = 'discovery.failed';
  static const discoveryNetworkReleased = 'discovery.network_released';
  static const discoveryNetworkRetained = 'discovery.network_retained';
  static const discoverySsdpBound = 'discovery.ssdp.bound';
  static const discoverySsdpReceived = 'discovery.ssdp.received';
  static const discoveryDescriptionAccepted = 'discovery.description.accepted';
  static const discoveryDescriptionRejected = 'discovery.description.rejected';

  static const connectionStarted = 'connection.started';
  static const connectionAttemptFailed = 'connection.attempt.failed';
  static const connectionStorageRetry = 'connection.storage_retry';
  static const connectionReady = 'connection.ready';
  static const connectionFailed = 'connection.failed';
  static const connectionCancelled = 'connection.cancelled';
  static const connectionProfilePersisted = 'connection.profile.persisted';
  static const credentialSaveFailed = 'credential.save.failed';

  static const sessionClosed = 'session.closed';
  static const sessionCloseFailed = 'session.close.failed';
  static const sessionTransportStarted = 'session.transport.started';
  static const sessionTransportConnected = 'session.transport.connected';
  static const sessionTransportReady = 'session.transport.ready';
  static const sessionTransportFailed = 'session.transport.failed';
  static const sessionDeviceLoaded = 'session.device.loaded';
  static const sessionOperationsLoaded = 'session.operations.loaded';
  static const sessionOpened = 'session.opened';
  static const sessionAlreadyOpen = 'session.already_open';
  static const sessionRetryCloseFailed = 'session.retry_close.failed';
  static const sessionContentsOpened = 'session.contents_opened';
  static const sessionStorageLoaded = 'session.storage.loaded';
  static const sessionReady = 'session.ready';
  static const sessionFailed = 'session.failed';

  static const ptpCommandStarted = 'ptp.command.started';
  static const ptpCommandCompleted = 'ptp.command.completed';
  static const ptpCommandFailed = 'ptp.command.failed';
  static const ptpStorageListLoaded = 'ptp.storage.list.loaded';

  static const metadataFileLoaded = 'metadata.file.loaded';
  static const metadataFileVersionChanged = 'metadata.file.version_changed';
  static const metadataOrientationResolved = 'metadata.orientation.resolved';
  static const metadataOrientationFailed = 'metadata.orientation.failed';
  static const metadataOrientationBatch = 'metadata.orientation.batch';

  static const galleryScanStarted = 'gallery.scan.started';
  static const galleryScanFirstImage = 'gallery.scan.first_image';
  static const galleryScanFirstDate = 'gallery.scan.first_date';
  static const galleryScanCompleted = 'gallery.scan.completed';
  static const galleryScanInterrupted = 'gallery.scan.interrupted';
  static const galleryPageLoaded = 'gallery.page.loaded';
  static const galleryPageFailed = 'gallery.page.failed';

  static const thumbnailLoaded = 'thumbnail.loaded';
  static const thumbnailFailed = 'thumbnail.failed';
  static const thumbnailUnavailable = 'thumbnail.unavailable';
  static const thumbnailViewport = 'thumbnail.viewport';
  static const previewRequested = 'preview.requested';
  static const previewLoaded = 'preview.loaded';
  static const previewFailed = 'preview.failed';
  static const previewStage = 'preview.stage';
  static const previewRange = 'preview.range';
  static const previewPrefetch = 'preview.prefetch';

  static const importBatchAdded = 'import.batch.added';
  static const importRunStarted = 'import.run.started';
  static const importRunFinished = 'import.run.finished';
  static const importJobStarted = 'import.job.started';
  static const importJobCompleted = 'import.job.completed';
  static const importJobFailed = 'import.job.failed';
  static const importJobInterrupted = 'import.job.interrupted';
  static const importJobCancelled = 'import.job.cancelled';
  static const importJobRetryRequested = 'import.job.retry_requested';
  static const importQueueRecovered = 'import.queue.recovered';
  static const importQueueRecoveryFailed = 'import.queue.recovery_failed';

  static const all = <String>{
    appStarted,
    appClosed,
    networkPrepared,
    networkPrepareFailed,
    networkReleased,
    networkReleaseFailed,
    networkRouteMismatch,
    networkJoined,
    networkJoinFailed,
    discoveryStarted,
    discoveryCompleted,
    discoveryFailed,
    discoveryNetworkReleased,
    discoveryNetworkRetained,
    discoverySsdpBound,
    discoverySsdpReceived,
    discoveryDescriptionAccepted,
    discoveryDescriptionRejected,
    connectionStarted,
    connectionAttemptFailed,
    connectionStorageRetry,
    connectionReady,
    connectionFailed,
    connectionCancelled,
    connectionProfilePersisted,
    credentialSaveFailed,
    sessionClosed,
    sessionCloseFailed,
    sessionTransportStarted,
    sessionTransportConnected,
    sessionTransportReady,
    sessionTransportFailed,
    sessionDeviceLoaded,
    sessionOperationsLoaded,
    sessionOpened,
    sessionAlreadyOpen,
    sessionRetryCloseFailed,
    sessionContentsOpened,
    sessionStorageLoaded,
    sessionReady,
    sessionFailed,
    ptpCommandStarted,
    ptpCommandCompleted,
    ptpCommandFailed,
    ptpStorageListLoaded,
    metadataFileLoaded,
    metadataFileVersionChanged,
    metadataOrientationResolved,
    metadataOrientationFailed,
    metadataOrientationBatch,
    galleryScanStarted,
    galleryScanFirstImage,
    galleryScanFirstDate,
    galleryScanCompleted,
    galleryScanInterrupted,
    galleryPageLoaded,
    galleryPageFailed,
    thumbnailLoaded,
    thumbnailFailed,
    thumbnailUnavailable,
    thumbnailViewport,
    previewRequested,
    previewLoaded,
    previewFailed,
    previewStage,
    previewRange,
    previewPrefetch,
    importBatchAdded,
    importRunStarted,
    importRunFinished,
    importJobStarted,
    importJobCompleted,
    importJobFailed,
    importJobInterrupted,
    importJobCancelled,
    importJobRetryRequested,
    importQueueRecovered,
    importQueueRecoveryFailed,
  };
}

/// Field names accepted inside a diagnostic event.
///
/// Raw file names, passwords, tokens, QR payloads, URLs and image bytes are
/// deliberately absent. Add a field only after deciding whether its value is
/// safe to emit.
abstract final class DiagnosticFieldNames {
  static const all = <String>{
    'adapter',
    'all_failed',
    'attempt',
    'attempt_count',
    'batch_size',
    'bind_count',
    'bit_depth',
    'bytes',
    'bytes_transferred',
    'cached',
    'cache_hit',
    'camera_ms',
    'camera_count',
    'camera_id',
    'cancelled',
    'changed_fields',
    'command_ms',
    'connected',
    'connection_kind',
    'connection_id',
    'contents',
    'count',
    'data_limit',
    'description_count',
    'describe_ms',
    'disk_cache',
    'disk_read_ms',
    'elapsed_ms',
    'error_code',
    'error_type',
    'expected_host',
    'actual_host',
    'failed_count',
    'file_extension',
    'file_format',
    'file_id',
    'firmware',
    'has_contents',
    'has_date',
    'has_image',
    'has_more',
    'host',
    'get_thumb_ms',
    'image_height',
    'image_width',
    'import_active',
    'in_flight',
    'items',
    'length',
    'local_ms',
    'loopback',
    'manufacturer',
    'max_attempts',
    'max_concurrent',
    'media_server',
    'method',
    'model',
    'network_count',
    'originalWifiRetained',
    'operation',
    'operations_count',
    'orientation',
    'orientation_ms',
    'offset',
    'page',
    'page_size',
    'parameters_count',
    'port',
    'profile_id',
    'publish_state',
    'prefetch_count',
    'prefetched',
    'quality',
    'queued',
    'queued_count',
    'queue_wait_ms',
    'range_ms',
    'ranges',
    'reason',
    'ready_count',
    'received_bytes',
    'remote_ms',
    'resolved',
    'result',
    'response_count',
    'resize_ms',
    'retryable',
    'retries',
    'reconnect',
    'reused',
    'routeMode',
    'internetAvailable',
    'localOnlyConcurrency',
    'fallback',
    'scan_active',
    'scanned',
    'session',
    'shared',
    'sink',
    'slow',
    'source',
    'ssdp_targets',
    'stage',
    'state',
    'status_code',
    'cursor',
    'storage_count',
    'storage_ids',
    'target_kind',
    'thumbnail_bytes',
    'thumbnail_height',
    'thumbnail_ms',
    'thumbnail_width',
    'threshold_count',
    'threshold_ms',
    'total_bytes',
    'total_ms',
    'transaction_id',
    'unavailable_count',
    'url_count',
    'visible_count',
    'newest_first',
  };
}

enum DiagnosticStatus { ok, error, cancelled, timeout }

enum DiagnosticLogLevel { trace, info, warning, error }

final class DiagnosticContext {
  const DiagnosticContext({
    this.operationId,
    this.sessionId,
    this.scanId,
    this.jobId,
  });

  final String? operationId;
  final String? sessionId;
  final String? scanId;
  final String? jobId;

  DiagnosticContext copyWith({
    String? operationId,
    String? sessionId,
    String? scanId,
    String? jobId,
  }) => DiagnosticContext(
    operationId: operationId ?? this.operationId,
    sessionId: sessionId ?? this.sessionId,
    scanId: scanId ?? this.scanId,
    jobId: jobId ?? this.jobId,
  );

  Map<String, Object?> toJson() => {
    if (operationId != null) 'op_id': operationId,
    if (sessionId != null) 'session_id': sessionId,
    if (scanId != null) 'scan_id': scanId,
    if (jobId != null) 'job_id': jobId,
  };
}

final class DiagnosticIds {
  DiagnosticIds._();

  static final Random _random = Random.secure();

  static String create(String prefix) {
    final time = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final noise = _random
        .nextInt(0x100000000)
        .toRadixString(16)
        .padLeft(8, '0');
    return '$prefix-$time-$noise';
  }
}

final class DiagnosticRedactor {
  DiagnosticRedactor._();

  static final RegExp _credential = RegExp(
    r'\b(password|passwd|secret|token|authorization|credential)\b\s*[:=]\s*[^\s,;]+',
    caseSensitive: false,
  );
  static final RegExp _url = RegExp(r'https?://[^\s]+', caseSensitive: false);
  static final RegExp _qr = RegExp(r'\b(?:W1:|WIFI:)', caseSensitive: false);
  static final RegExp _absolutePath = RegExp(
    r'(?:/(?:Users|home|private|var|data|storage|sdcard|tmp)/[^\s,;)]*|[A-Za-z]:\\[^\s,;)]*)',
    caseSensitive: false,
  );
  static final RegExp _ipv4 = RegExp(
    r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$',
  );
  static final RegExp _ipv4Anywhere = RegExp(
    r'\b(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})\b',
  );

  static String text(String value) {
    var redacted = value.replaceAll(_credential, '[credential]');
    final qr = _qr.firstMatch(redacted);
    if (qr != null) {
      redacted = '${redacted.substring(0, qr.start)}[qr]';
    }
    redacted = redacted.replaceAll(_url, '[url]');
    redacted = redacted.replaceAll(_absolutePath, '[path]');
    redacted = redacted.replaceAllMapped(_ipv4Anywhere, (match) {
      final first = int.parse(match.group(1)!);
      if (first > 255) return match.group(0)!;
      final second = int.parse(match.group(2)!);
      if (second > 255) return match.group(0)!;
      if (first == 192 && second == 168) return '192.168.*.*';
      if (first == 10) return '10.*.*.*';
      if (first == 172) return '172.*.*.*';
      if (first == 169 && second == 254) return '169.254.*.*';
      return '${match.group(1)}.*.*.*';
    });
    return _clip(redacted, 2048);
  }

  static String host(String value) {
    final match = _ipv4.firstMatch(value);
    if (match == null) return '[host]';
    final first = match.group(1)!;
    final second = match.group(2)!;
    if (first == '192' && second == '168') return '192.168.*.*';
    if (first == '10') return '10.*.*.*';
    if (first == '172') return '172.*.*.*';
    if (first == '169' && second == '254') return '169.254.*.*';
    return '$first.*.*.*';
  }

  static String opaqueId(String value) {
    if (value.isEmpty) return '[empty]';
    return sha256.convert(utf8.encode(value)).toString().substring(0, 16);
  }

  static String extension(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return '';
    final value = name.substring(dot + 1);
    if (!RegExp(r'^[A-Za-z0-9]{1,8}$').hasMatch(value)) return '';
    return value.toUpperCase();
  }

  static String clip(String value, int maxBytes) => _clip(value, maxBytes);

  static String _clip(String value, int maxBytes) {
    if (utf8.encode(value).length <= maxBytes) return value;
    final buffer = StringBuffer();
    var bytes = 0;
    for (final rune in value.runes) {
      final part = String.fromCharCode(rune);
      final width = utf8.encode(part).length;
      if (bytes + width > maxBytes - 3) break;
      buffer.write(part);
      bytes += width;
    }
    return '${buffer.toString()}...';
  }
}

final class DiagnosticError {
  DiagnosticError({
    required this.stage,
    required this.type,
    required this.code,
    required this.retryable,
    this.message,
    this.topFrame,
    this.stack,
  });

  factory DiagnosticError.from(
    Object error,
    StackTrace? stack, {
    required String stage,
    String? code,
    bool? retryable,
  }) {
    final type = error.runtimeType.toString();
    return DiagnosticError(
      stage: stage,
      type: type,
      code: code ?? _errorCode(error, type),
      retryable: retryable ?? _retryable(error),
      message: DiagnosticRedactor.text(error.toString()),
      topFrame: _topFrame(stack),
      stack: stack == null
          ? null
          : DiagnosticRedactor.clip(
              DiagnosticRedactor.text(stack.toString()),
              8192,
            ),
    );
  }

  final String stage;
  final String type;
  final String code;
  final bool retryable;
  final String? message;
  final String? topFrame;
  final String? stack;

  Map<String, Object?> toJson({required bool verbose}) => {
    'stage': stage,
    'error_type': type,
    'error_code': code,
    'retryable': retryable,
    if (topFrame != null) 'top_frame': topFrame,
    if (verbose && message != null) 'message': message,
    if (verbose && stack != null) 'stack': stack,
  };

  static String _errorCode(Object error, String type) {
    if (error is SocketException) {
      final osCode = error.osError?.errorCode;
      return osCode == null ? 'socket' : 'socket_$osCode';
    }
    if (error is TimeoutException) return 'timeout';
    if (error is FileSystemException) {
      final osCode = error.osError?.errorCode;
      return osCode == null ? 'filesystem' : 'filesystem_$osCode';
    }
    if (error is FormatException) return 'invalid_data';
    if (error is UnsupportedError) return 'unsupported';
    if (error is StateError) return 'state';
    return type.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_').toLowerCase();
  }

  static bool _retryable(Object error) =>
      error is SocketException ||
      error is TimeoutException ||
      error is HttpException;

  static String? _topFrame(StackTrace? stack) {
    if (stack == null) return null;
    for (final line in stack.toString().split('\n')) {
      if (!line.trimLeft().startsWith('#')) continue;
      final match = RegExp(r'^#\d+\s+([^(]+)').firstMatch(line.trimLeft());
      if (match == null) continue;
      return DiagnosticRedactor.clip(
        DiagnosticRedactor.text(match.group(1)!.trim()),
        240,
      );
    }
    return null;
  }
}

final class DiagnosticEvent {
  DiagnosticEvent({
    required this.event,
    this.context = const DiagnosticContext(),
    this.status = DiagnosticStatus.ok,
    this.level = DiagnosticLogLevel.info,
    Map<String, Object?> fields = const {},
    this.duration,
    this.error,
  }) : fields = Map<String, Object?>.unmodifiable(fields) {
    assert(
      DiagnosticEvents.all.contains(event),
      'Unknown diagnostic event: $event',
    );
    assert(
      fields.keys.every(DiagnosticFieldNames.all.contains),
      'Unknown diagnostic field',
    );
  }

  static const int version = 1;
  static const int maxRecordBytes = 16 * 1024;
  static const String prefix = 'CAMPORT_EVENT ';

  final String event;
  final DiagnosticContext context;
  final DiagnosticStatus status;
  final DiagnosticLogLevel level;
  final Map<String, Object?> fields;
  final Duration? duration;
  final DiagnosticError? error;

  Map<String, Object?> toJson({
    required int sequence,
    required DateTime timestamp,
    required bool verbose,
  }) => {
    'v': version,
    'seq': sequence,
    'ts': timestamp.toUtc().toIso8601String(),
    'level': level.name,
    'event': event,
    'status': status.name,
    ...context.toJson(),
    if (duration != null) 'duration_ms': duration!.inMilliseconds,
    if (fields.isNotEmpty) 'fields': _safeFields(fields),
    if (error != null) 'error': error!.toJson(verbose: verbose),
  };

  String encode({
    required int sequence,
    required DateTime timestamp,
    required bool verbose,
  }) {
    final record = toJson(
      sequence: sequence,
      timestamp: timestamp,
      verbose: verbose,
    );
    var line = '$prefix${jsonEncode(record)}';
    if (utf8.encode(line).length <= maxRecordBytes) return line;

    record['truncated'] = true;
    record['fields'] = _compactFields(fields);
    if (error != null) {
      record['error'] = error!.toJson(verbose: false);
    }
    line = '$prefix${jsonEncode(record)}';
    if (utf8.encode(line).length <= maxRecordBytes) return line;

    record.remove('fields');
    if (record['error'] is Map<String, Object?>) {
      final compact = Map<String, Object?>.from(
        record['error']! as Map<String, Object?>,
      )..remove('top_frame');
      record['error'] = compact;
    }
    line = '$prefix${jsonEncode(record)}';
    if (utf8.encode(line).length <= maxRecordBytes) return line;
    return '$prefix${jsonEncode({'v': version, 'seq': sequence, 'ts': timestamp.toUtc().toIso8601String(), 'level': level.name, 'event': event, 'status': status.name, 'truncated': true})}';
  }

  static Map<String, Object?> _safeFields(Map<String, Object?> source) => {
    for (final entry in source.entries) entry.key: _safeValue(entry.value),
  };

  static Map<String, Object?> _compactFields(Map<String, Object?> source) => {
    for (final entry in source.entries)
      if (entry.value case final int value)
        entry.key: value
      else if (entry.value case final bool value)
        entry.key: value
      else if (entry.value case final String value)
        entry.key: DiagnosticRedactor.clip(value, 256),
  };

  static Object? _safeValue(Object? value) {
    if (value == null || value is bool || value is int || value is double) {
      return value;
    }
    if (value is String) return DiagnosticRedactor.text(value);
    if (value is List<String>) {
      return [
        for (final item in value.take(200))
          DiagnosticRedactor.clip(DiagnosticRedactor.text(item), 256),
      ];
    }
    if (value is List<int>) return value.take(200).toList(growable: false);
    throw ArgumentError(
      'Unsupported diagnostic field value: ${value.runtimeType}',
    );
  }
}
