import 'dart:io';

import 'package:flutter/services.dart';

import '../../domain/models/transfer_job.dart';
import '../../domain/ports/import_destination.dart';

/// Platform seam for Android shared storage (MediaStore). Kept injectable so
/// tests can exercise the destination without a real Android device.
abstract interface class SharedStorageBackend {
  Future<String> storageRoot();

  /// Copies the already-verified source bytes into shared storage. Returns
  /// false when the requested display name is occupied (the queue then chooses
  /// another name) instead of silently overwriting or renaming.
  Future<bool> publish({
    required String sourcePath,
    required String displayName,
    required String relativePath,
    required String mimeType,
    required bool isImage,
  });

  /// Size in bytes of an existing entry, or null when no matching entry exists.
  Future<int?> findSize({
    required String displayName,
    required String relativePath,
  });

  Future<Set<String>> listNames({required String relativePath});
}

final class MethodChannelSharedStorageBackend implements SharedStorageBackend {
  const MethodChannelSharedStorageBackend({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('camport/shared_storage');

  final MethodChannel _channel;

  @override
  Future<String> storageRoot() async {
    final root = await _channel.invokeMethod<String>('storageRoot');
    if (root == null || root.isEmpty) {
      throw const FormatException('Android shared storage root unavailable');
    }
    return root;
  }

  @override
  Future<bool> publish({
    required String sourcePath,
    required String displayName,
    required String relativePath,
    required String mimeType,
    required bool isImage,
  }) async {
    final result = await _channel.invokeMethod<Object?>('publish', {
      'sourcePath': sourcePath,
      'displayName': displayName,
      'relativePath': relativePath,
      'mimeType': mimeType,
      'isImage': isImage,
    });
    if (result is! Map || result['published'] is! bool) {
      throw const FormatException('Invalid shared storage publish response');
    }
    return result['published'] as bool;
  }

  @override
  Future<int?> findSize({
    required String displayName,
    required String relativePath,
  }) async {
    final result = await _channel.invokeMethod<Object?>('find', {
      'displayName': displayName,
      'relativePath': relativePath,
    });
    if (result is! Map || result['found'] is! bool) {
      throw const FormatException('Invalid shared storage find response');
    }
    if (result['found'] != true) return null;
    return (result['size'] as num?)?.toInt();
  }

  @override
  Future<Set<String>> listNames({required String relativePath}) async {
    final result = await _channel.invokeMethod<Object?>('listNames', {
      'relativePath': relativePath,
    });
    if (result is! List) {
      throw const FormatException('Invalid shared storage list response');
    }
    return result.whereType<String>().toSet();
  }
}

/// Publishes verified originals to Android's public Pictures/CamPort or
/// Download/CamPort collections. JPEG/PNG land in the MediaStore Images
/// collection (gallery visible); RAW and other files land in the Files
/// collection so the file manager can still locate them.
final class SharedStorageImportDestination implements ImportDestination {
  SharedStorageImportDestination({
    required this.kind,
    required String storageRoot,
    SharedStorageBackend? backend,
  }) : backend = backend ?? const MethodChannelSharedStorageBackend(),
       directory = Directory(_directoryFor(kind, storageRoot));

  @override
  final String kind;
  @override
  final Directory directory;
  final SharedStorageBackend backend;

  @override
  String get identity => directory.path;

  static const String pictures = 'pictures';
  static const String downloads = 'downloads';

  static String _directoryFor(String kind, String storageRoot) {
    final root = storageRoot.replaceAll('\\', '/');
    final clean = root.endsWith('/')
        ? root.substring(0, root.length - 1)
        : root;
    return switch (kind) {
      pictures => '$clean/Pictures/CamPort',
      downloads => '$clean/Download/CamPort',
      _ => throw ArgumentError.value(kind, 'kind', 'Unsupported shared target'),
    };
  }

  String get _relativePath => switch (kind) {
    pictures => 'Pictures/CamPort',
    downloads => 'Download/CamPort',
    _ => throw ArgumentError.value(kind, 'kind', 'Unsupported shared target'),
  };

  @override
  Future<Set<String>> existingNames() =>
      backend.listNames(relativePath: _relativePath);

  @override
  Future<bool> publishReserved(File partial, TransferJob job) async {
    final name = _basename(job.destinationPath);
    final published = await backend.publish(
      sourcePath: partial.path,
      displayName: name,
      relativePath: _relativePath,
      mimeType: _mimeType(name),
      isImage: _isImage(name),
    );
    return published;
  }

  @override
  Future<bool> isPublished(TransferJob job) async {
    if (job.checksum == null) return false;
    final size = await backend.findSize(
      displayName: _basename(job.destinationPath),
      relativePath: _relativePath,
    );
    // MediaStore does not expose a digest for cheap re-verification. The queue
    // hashes the local bytes before publication, so matching name and length is
    // the strongest idempotency check available without re-reading the stream.
    return size != null && size == job.totalBytes;
  }

  @override
  void releaseReservation(TransferJob job) {
    // MediaStore rows are only created on a successful publish. A failed or
    // abandoned publication leaves no reservation marker to clean up.
  }

  static String _basename(String path) =>
      path.replaceAll('\\', '/').split('/').last;

  static String _mimeType(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
      return 'image/jpeg';
    }
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.mp4')) return 'video/mp4';
    if (lower.endsWith('.arw')) return 'image/x-sony-arw';
    if (lower.endsWith('.dng')) return 'image/x-adobe-dng';
    if (lower.endsWith('.mov')) return 'video/quicktime';
    return 'application/octet-stream';
  }

  static bool _isImage(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png');
  }
}
