import 'dart:convert';
import 'dart:io';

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
  FileCameraMetadataStore({required this.directory});

  static const int _schemaVersion = 2;
  static const int _maxBytes = 64 * 1024 * 1024;
  static final _pending = <String, Object>{};
  final Directory directory;

  String _key(String cameraId) =>
      sha256.convert(utf8.encode(cameraId)).toString();

  File _file(String cameraId) =>
      File('${directory.path}/${_key(cameraId)}.json');

  @override
  Future<CameraMetadataSnapshot?> read(String cameraId) async {
    if (cameraId.isEmpty) return null;
    final file = _file(cameraId);
    try {
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      if (type != FileSystemEntityType.file) return null;
      if (await file.length() > _maxBytes) return null;
      final decoded = jsonDecode(await file.readAsString());
      return _decode(decoded, cameraId);
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    } on TypeError {
      return null;
    }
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
    if (encoded.length > _maxBytes) {
      throw FileSystemException('Metadata snapshot is too large', target.path);
    }
    final key = target.absolute.path;
    final token = _pending[key] = Object();
    Directory? staging;
    try {
      await directory.create(recursive: true);
      staging = await directory.createTemp('metadata-');
      final part = File('${staging.path}/snapshot.part');
      await part.writeAsBytes(encoded, flush: true);
      if (_pending[key] == token) await part.rename(target.path);
    } finally {
      if (_pending[key] == token) _pending.remove(key);
      if (staging != null) await staging.delete(recursive: true);
    }
  }

  String _checksum(Map<String, Object?> data) =>
      sha256.convert(utf8.encode(jsonEncode(data))).toString();

  @override
  Future<void> delete(String cameraId) async {
    if (cameraId.isEmpty) return;
    final file = _file(cameraId);
    _pending.remove(file.absolute.path);
    try {
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // A stale snapshot is harmless; the next successful scan replaces it.
    }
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
