import 'dart:io';

import 'package:flutter/services.dart';

import '../../domain/models/transfer_job.dart';
import '../../domain/ports/import_destination.dart';

typedef SharedStorageEntry = ({int size, String? mediaStoreUri});

/// Platform seam for Android shared storage (MediaStore). Kept injectable so
/// tests can exercise the destination without a real Android device.
abstract interface class SharedStorageBackend {
  Future<String> storageRoot();

  /// Copies the already-verified source bytes into shared storage. Returns
  /// null when the requested display name is occupied (the queue then chooses
  /// another name) instead of silently overwriting or renaming.
  Future<Publication?> publish({
    required String sourcePath,
    required String displayName,
    required String relativePath,
    required String mimeType,
    required bool isImage,
  });

  /// Null only for confirmed absence. Inaccessible storage throws.
  Future<SharedStorageEntry?> find({
    String? mediaStoreUri,
    required String displayName,
    required String relativePath,
  });

  Future<Set<String>> listNames({required String relativePath});

  Future<Uint8List> readPhoto(String mediaStoreUri, int expectedSize);

  /// Streams the published file and returns its lowercase SHA-256 digest,
  /// verifying that the stored length matches [expectedSize].
  Future<String> hashPhoto(String mediaStoreUri, int expectedSize);
}

abstract interface class PublishedThumbnailSource {
  Future<Uint8List?> readThumbnail(String mediaStoreUri, int expectedSize);
}

final class MethodChannelSharedStorageBackend
    implements SharedStorageBackend, PublishedThumbnailSource {
  const MethodChannelSharedStorageBackend({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('camport/shared_storage');

  final MethodChannel _channel;

  @override
  Future<Uint8List?> readThumbnail(String mediaStoreUri, int expectedSize) =>
      _channel.invokeMethod<Uint8List>('readThumbnail', {
        'uri': mediaStoreUri,
        'size': expectedSize,
      });

  @override
  Future<Uint8List> readPhoto(String mediaStoreUri, int expectedSize) async {
    final bytes = await _channel.invokeMethod<Uint8List>('readPhoto', {
      'uri': mediaStoreUri,
      'size': expectedSize,
    });
    if (bytes == null || bytes.length != expectedSize) {
      throw const FormatException('Shared photo length mismatch');
    }
    return bytes;
  }

  @override
  Future<String> hashPhoto(String mediaStoreUri, int expectedSize) async {
    final digest = await _channel.invokeMethod<String>('hashPhoto', {
      'uri': mediaStoreUri,
      'size': expectedSize,
    });
    if (digest == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
      throw const FormatException('Invalid shared photo digest');
    }
    return digest;
  }

  @override
  Future<String> storageRoot() async {
    final root = await _channel.invokeMethod<String>('storageRoot');
    if (root == null || root.isEmpty) {
      throw const FormatException('Android shared storage root unavailable');
    }
    return root;
  }

  @override
  Future<Publication?> publish({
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
    if (result['published'] == false) return null;
    return Publication(mediaStoreUri: result['uri'] as String?);
  }

  @override
  Future<SharedStorageEntry?> find({
    String? mediaStoreUri,
    required String displayName,
    required String relativePath,
  }) async {
    final result = await _channel.invokeMethod<Object?>('find', {
      'uri': mediaStoreUri,
      'displayName': displayName,
      'relativePath': relativePath,
    });
    if (result is! Map || result['found'] is! bool) {
      throw const FormatException('Invalid shared storage find response');
    }
    if (result['found'] != true) return null;
    final size = result['size'];
    if (size is! int || size < 0) {
      throw const FormatException('Shared file length unavailable');
    }
    return (size: size, mediaStoreUri: result['uri'] as String?);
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
final class SharedStorageImportDestination implements SharedImportDestination {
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
  Future<Publication?> publishReserved(File partial, TransferJob job) {
    final name = _basename(job.destinationPath);
    return backend.publish(
      sourcePath: partial.path,
      displayName: name,
      relativePath: _relativePath,
      mimeType: _mimeType(name),
      isImage: isImageName(name),
    );
  }

  @override
  Future<bool> isPublished(TransferJob job) async =>
      (await verifyPublication(job)).status == PublicationStatus.matched;

  @override
  Future<PublicationCheck> verifyPublication(TransferJob job) async {
    try {
      final entry = await backend.find(
        mediaStoreUri: job.mediaStoreUri,
        displayName: _basename(job.destinationPath),
        relativePath: _relativePath,
      );
      if (entry == null) {
        return const PublicationCheck(PublicationStatus.missing);
      }
      if (entry.size != job.totalBytes) {
        return const PublicationCheck(PublicationStatus.lengthMismatch);
      }
      return PublicationCheck(
        PublicationStatus.matched,
        mediaStoreUri: entry.mediaStoreUri,
      );
    } on Exception catch (error) {
      return PublicationCheck(
        PublicationStatus.unknown,
        reason: _unavailableReason(error),
      );
    }
  }

  @override
  Future<PublicationCheck> verifyContent(TransferJob job) async {
    if (job.checksum == null) {
      return const PublicationCheck(
        PublicationStatus.unknown,
        reason: '缺少校验信息，无法核实共享存储',
      );
    }
    try {
      final entry = await backend.find(
        mediaStoreUri: job.mediaStoreUri,
        displayName: _basename(job.destinationPath),
        relativePath: _relativePath,
      );
      if (entry == null) {
        return const PublicationCheck(PublicationStatus.missing);
      }
      if (entry.size != job.totalBytes) {
        return const PublicationCheck(PublicationStatus.lengthMismatch);
      }
      final uri = entry.mediaStoreUri;
      if (uri == null) {
        return const PublicationCheck(
          PublicationStatus.unknown,
          reason: '无法读取共享存储内容进行校验',
        );
      }
      final digest = await backend.hashPhoto(uri, job.totalBytes);
      if (digest != job.checksum) {
        return const PublicationCheck(PublicationStatus.contentMismatch);
      }
      return PublicationCheck(PublicationStatus.matched, mediaStoreUri: uri);
    } on Exception catch (error) {
      return PublicationCheck(
        PublicationStatus.unknown,
        reason: _unavailableReason(error),
      );
    }
  }

  @override
  void releaseReservation(TransferJob job) {
    // MediaStore rows are only created on a successful publish. A failed or
    // abandoned publication leaves no reservation marker to clean up.
  }

  static String _basename(String path) =>
      path.replaceAll('\\', '/').split('/').last;

  static String _unavailableReason(Object error) {
    if (error is PlatformException) {
      return '无法访问共享存储（${error.code}）';
    }
    return '无法访问共享存储（$error）';
  }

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

  /// Android MediaStore only accepts these image types in Pictures/.
  static bool isImageName(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png');
  }
}
