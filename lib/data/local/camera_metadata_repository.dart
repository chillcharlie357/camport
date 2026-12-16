import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../../domain/models/camera_file.dart';

final class CameraMetadataSnapshot {
  CameraMetadataSnapshot({
    required this.cameraId,
    required List<CameraFile> files,
    required this.savedAt,
    this.sourceSignature,
  }) : files = List<CameraFile>.unmodifiable(files);

  final String cameraId;
  final List<CameraFile> files;
  final DateTime savedAt;

  /// Opaque fingerprint of the camera storage layout used for this snapshot.
  ///
  /// A metadata refresh may reuse cached object handles only when the current
  /// fingerprint matches. Null means handle stability cannot be assumed.
  final String? sourceSignature;
}

abstract interface class CameraMetadataStore {
  Future<CameraMetadataSnapshot?> read(String cameraId);
  Future<void> write(CameraMetadataSnapshot snapshot);
  Future<void> delete(String cameraId);
}

/// Atomic, schema-checked JSON snapshots. A corrupt file is ignored instead of
/// being allowed to break the calendar; the camera scan then rebuilds it.
final class FileCameraMetadataStore implements CameraMetadataStore {
  FileCameraMetadataStore({
    required this.directory,
    this.maxTotalBytes = defaultMaxTotalBytes,
    this.maxEntryBytes = defaultMaxEntryBytes,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    if (maxTotalBytes <= 0) {
      throw ArgumentError.value(maxTotalBytes, 'maxTotalBytes');
    }
    if (maxEntryBytes <= 0) {
      throw ArgumentError.value(maxEntryBytes, 'maxEntryBytes');
    }
    if (maxEntryBytes > maxTotalBytes) {
      throw ArgumentError.value(
        maxEntryBytes,
        'maxEntryBytes',
        'Cannot exceed maxTotalBytes',
      );
    }
  }

  static const int _schemaVersion = 2;
  static const int _maxTouchMs = 8640000000000000;
  static const int defaultMaxTotalBytes = 128 * 1024 * 1024;
  static const int defaultMaxEntryBytes = 64 * 1024 * 1024;
  static final _managedName = RegExp(r'^[0-9a-f]{64}\.json$');
  static final _locks = <String, Future<void>>{};
  final Directory directory;
  final int maxTotalBytes;
  final int maxEntryBytes;
  final DateTime Function() _now;
  bool _observed = false;
  int _lastTouchMs = 0;

  String _key(String cameraId) =>
      sha256.convert(utf8.encode(cameraId)).toString();

  File _file(String cameraId) =>
      File('${directory.path}/${_key(cameraId)}.json');

  Future<T> _serialized<T>(Future<T> Function() action) {
    final key = directory.absolute.path;
    final previous = _locks[key] ?? Future<void>.value();
    final result = previous.then((_) => action());
    final tail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _locks[key] = tail;
    unawaited(
      tail.then((_) {
        if (identical(_locks[key], tail)) _locks.remove(key);
      }),
    );
    return result;
  }

  Future<void> _observeExisting() async {
    if (_observed) return;
    _observed = true;
    try {
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File ||
            !_managedName.hasMatch(entity.uri.pathSegments.last)) {
          continue;
        }
        try {
          final stat = await entity.stat();
          final touched = stat.modified.millisecondsSinceEpoch;
          _lastTouchMs = max(_lastTouchMs, touched);
        } on FileSystemException {
          // A disappearing cache entry is a miss, not a fatal store error.
        }
      }
    } on FileSystemException {
      // The store creates its directory on the first write.
    }
  }

  Future<int> _diskTouchFloor(File target) async {
    var latest = 0;
    try {
      latest = (await target.stat()).modified.millisecondsSinceEpoch;
    } on FileSystemException {
      // A missing target is normal before the first write.
    }
    try {
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File ||
            !_managedName.hasMatch(entity.uri.pathSegments.last)) {
          continue;
        }
        try {
          final modified = await entity.stat();
          latest = max(latest, modified.modified.millisecondsSinceEpoch);
        } on FileSystemException {
          // Skip entries that vanished while sampling.
        }
      }
    } on FileSystemException {
      // Keep the target's persisted timestamp if the directory is unavailable.
    }
    return latest;
  }

  int _nextTouchMs(int diskFloor) {
    final current = _now().toUtc().millisecondsSinceEpoch;
    final latest = max(_lastTouchMs, diskFloor);
    final next = current > latest
        ? current
        : latest < _maxTouchMs
        ? latest + 1
        : latest;
    _lastTouchMs = next;
    return next;
  }

  Future<void> _touch(File file) async {
    final stamp = _nextTouchMs(await _diskTouchFloor(file));
    try {
      await file.setLastModified(
        DateTime.fromMillisecondsSinceEpoch(stamp, isUtc: true),
      );
    } on FileSystemException {
      // Only the persisted mtime can guarantee cross-instance recency order.
    }
  }

  Future<void> _deleteManaged(File file) async {
    try {
      if (await FileSystemEntity.type(file.path, followLinks: false) ==
          FileSystemEntityType.file) {
        await file.delete();
      }
    } on FileSystemException {
      // A stale cache is harmless; the next scan rewrites it.
    }
  }

  Future<void> _enforceBudget({String? protectedPath}) async {
    final entries = <({File file, String path, int bytes, int access})>[];
    var total = 0;
    try {
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File ||
            !_managedName.hasMatch(entity.uri.pathSegments.last)) {
          continue;
        }
        final path = entity.absolute.path;
        try {
          final stat = await entity.stat();
          if (stat.size > maxEntryBytes && path != protectedPath) {
            await _deleteManaged(entity);
            continue;
          }
          entries.add((
            file: entity,
            path: path,
            bytes: stat.size,
            access: stat.modified.millisecondsSinceEpoch,
          ));
          total += stat.size;
        } on FileSystemException {
          // Skip entries that vanished while scanning.
        }
      }
    } on FileSystemException {
      return;
    }
    if (total <= maxTotalBytes) return;
    entries.sort((left, right) => left.access.compareTo(right.access));
    for (final entry in entries) {
      if (total <= maxTotalBytes) break;
      if (entry.path == protectedPath) continue;
      try {
        if (await FileSystemEntity.type(entry.file.path, followLinks: false) !=
            FileSystemEntityType.file) {
          continue;
        }
        await entry.file.delete();
        total -= entry.bytes;
      } on FileSystemException {
        // Continue evicting other snapshots if one cannot be removed.
      }
    }
  }

  @override
  Future<CameraMetadataSnapshot?> read(String cameraId) async {
    if (cameraId.isEmpty) return null;
    return _serialized(() async {
      await _observeExisting();
      final file = _file(cameraId);
      try {
        final type = await FileSystemEntity.type(file.path, followLinks: false);
        if (type != FileSystemEntityType.file) return null;
        if (await file.length() > maxEntryBytes) {
          await _deleteManaged(file);
          return null;
        }
        final decoded = jsonDecode(await file.readAsString());
        final snapshot = _decode(decoded, cameraId);
        if (snapshot == null) {
          await _deleteManaged(file);
        } else {
          await _touch(file);
        }
        await _enforceBudget(protectedPath: file.absolute.path);
        return snapshot;
      } on FormatException {
        await _deleteManaged(file);
        await _enforceBudget();
        return null;
      } on FileSystemException {
        await _enforceBudget();
        return null;
      } on TypeError {
        await _deleteManaged(file);
        await _enforceBudget();
        return null;
      }
    });
  }

  @override
  Future<void> write(CameraMetadataSnapshot snapshot) async {
    if (snapshot.cameraId.trim().isEmpty ||
        snapshot.sourceSignature == null ||
        snapshot.sourceSignature!.trim().isEmpty) {
      throw ArgumentError('Metadata snapshots require a camera identity');
    }
    final target = _file(snapshot.cameraId);
    final data = _encode(snapshot);
    final ids = <String>{};
    for (final entry in data['files'] as List) {
      final file = _decodeFile(entry);
      if (file == null || !ids.add(file.id)) {
        throw const FormatException('Invalid camera metadata snapshot');
      }
    }
    data['checksum'] = _checksum(data);
    final encoded = utf8.encode(jsonEncode(data));
    if (encoded.length > maxEntryBytes || encoded.length > maxTotalBytes) {
      throw FileSystemException('Metadata snapshot is too large', target.path);
    }
    return _serialized(() async {
      await _observeExisting();
      await directory.create(recursive: true);
      final type = await FileSystemEntity.type(target.path, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.file) {
        throw FileSystemException(
          'Metadata snapshot target is not a regular file',
          target.path,
        );
      }
      Directory? staging;
      try {
        staging = await directory.createTemp('metadata-');
        final part = File('${staging.path}/snapshot.part');
        await part.writeAsBytes(encoded, flush: true);
        await part.rename(target.path);
        await _touch(target);
        await _enforceBudget(protectedPath: target.absolute.path);
      } finally {
        if (staging != null) await staging.delete(recursive: true);
      }
    });
  }

  String _checksum(Map<String, Object?> data) =>
      sha256.convert(utf8.encode(jsonEncode(data))).toString();

  @override
  Future<void> delete(String cameraId) async {
    if (cameraId.isEmpty) return;
    return _serialized(() async {
      await _observeExisting();
      await _deleteManaged(_file(cameraId));
    });
  }

  Map<String, Object?> _encode(CameraMetadataSnapshot snapshot) => {
    'schema': 'camport.metadata',
    'version': _schemaVersion,
    'camera_id': snapshot.cameraId,
    'saved_at': snapshot.savedAt.toUtc().toIso8601String(),
    'source_signature': snapshot.sourceSignature,
    'files': [for (final file in snapshot.files) _encodeFile(file)],
  };

  Map<String, Object?> _encodeFile(CameraFile file) => {
    'id': file.id,
    'name': file.name,
    'extension': file.extension,
    'format': file.format.name,
    'bytes': file.byteLength,
    'captured_at': file.capturedAt?.toIso8601String(),
    'duration_ms': file.duration?.inMilliseconds,
    'thumbnail_key': file.thumbnailKey,
    'directory': file.directory,
  };

  CameraMetadataSnapshot? _decode(Object? raw, String cameraId) {
    if (raw is! Map<String, dynamic> ||
        raw['schema'] != 'camport.metadata' ||
        raw['version'] != _schemaVersion ||
        raw['camera_id'] != cameraId ||
        raw['files'] is! List ||
        raw.remove('checksum') != _checksum(raw)) {
      return null;
    }
    final savedAt = DateTime.tryParse(raw['saved_at'] as String? ?? '');
    if (savedAt == null) return null;
    final files = <CameraFile>[];
    final ids = <String>{};
    for (final value in raw['files'] as List) {
      final file = _decodeFile(value);
      if (file == null || !ids.add(file.id)) return null;
      files.add(file);
    }
    final signature = raw['source_signature'];
    if (signature is! String || signature.trim().isEmpty) return null;
    return CameraMetadataSnapshot(
      cameraId: cameraId,
      files: files,
      savedAt: savedAt,
      sourceSignature: signature,
    );
  }

  CameraFile? _decodeFile(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    final extension = raw['extension'];
    final formatName = raw['format'];
    final bytes = raw['bytes'];
    final thumbnailKey = raw['thumbnail_key'];
    final directory = raw['directory'];
    if (id is! String ||
        id.isEmpty ||
        name is! String ||
        name.isEmpty ||
        name.contains(RegExp(r'[/\\\x00]')) ||
        extension is! String ||
        formatName is! String ||
        bytes is! int ||
        bytes < 0 ||
        thumbnailKey is! String ||
        thumbnailKey.isEmpty ||
        directory is! String ||
        directory.isEmpty) {
      return null;
    }
    final format = switch (formatName) {
      'raw' => CameraFileFormat.raw,
      'jpeg' => CameraFileFormat.jpeg,
      'png' => CameraFileFormat.png,
      'mp4' => CameraFileFormat.mp4,
      'avchd' => CameraFileFormat.avchd,
      'other' => CameraFileFormat.other,
      _ => null,
    };
    if (format == null) return null;
    final capturedRaw = raw['captured_at'];
    final capturedAt = capturedRaw == null
        ? null
        : DateTime.tryParse(capturedRaw is String ? capturedRaw : '');
    if (capturedRaw != null && capturedAt == null) return null;
    final durationRaw = raw['duration_ms'];
    if (durationRaw != null && (durationRaw is! int || durationRaw < 0)) {
      return null;
    }
    return CameraFile(
      id: id,
      name: name,
      extension: extension,
      format: format,
      byteLength: bytes,
      capturedAt: capturedAt,
      duration: durationRaw is int ? Duration(milliseconds: durationRaw) : null,
      thumbnailKey: thumbnailKey,
      directory: directory,
    );
  }
}
