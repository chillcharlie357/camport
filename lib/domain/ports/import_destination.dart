import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../models/transfer_job.dart';

final class Publication {
  const Publication({this.mediaStoreUri});

  final String? mediaStoreUri;
}

final class PublicationCheck {
  const PublicationCheck(this.status, {this.mediaStoreUri, this.reason});

  final PublicationStatus status;
  final String? mediaStoreUri;

  /// Human-readable explanation for an unconfirmed or failed check. Empty for
  /// a confirmed [PublicationStatus.matched] result.
  final String? reason;
}

abstract interface class SharedImportDestination implements ImportDestination {
  Future<PublicationCheck> verifyPublication(TransferJob job);

  /// Content-level verification used only to recover a previously failed job.
  /// A confirmed match requires the persisted source SHA-256, not just a
  /// matching name or length.
  Future<PublicationCheck> verifyContent(TransferJob job);
}

/// Publication boundary. The queue owns verified temporary bytes and durable
/// intent; a target owns the final location and its atomic publication step.
abstract interface class ImportDestination {
  String get kind;
  String get identity;
  Directory get directory;

  /// Existing final display names in the target, used for collision avoidance.
  /// Shared-storage targets resolve this from MediaStore rather than listing a
  /// filesystem directory that scoped storage may not expose directly.
  Future<Set<String>> existingNames();

  /// Null means the final name was occupied and the queue must choose another.
  FutureOr<Publication?> publishReserved(File partial, TransferJob job);

  /// Check this job's publication, including length and digest. A copy target
  /// can have both staged and published bytes after a lost acknowledgement.
  Future<bool> isPublished(TransferJob job);

  void releaseReservation(TransferJob job);
}

/// Existing app-private import path, kept as the first usable target.
final class PrivateImportDestination implements ImportDestination {
  PrivateImportDestination(Directory directory)
    : directory = directory.absolute;

  @override
  final Directory directory;

  @override
  String get kind => 'appPrivate';

  @override
  String get identity => directory.path;

  @override
  Future<Set<String>> existingNames() async {
    final names = <String>{};
    if (!await directory.exists()) return names;
    await for (final entry in directory.list(followLinks: false)) {
      names.add(entry.path.replaceAll('\\', '/').split('/').last);
    }
    return names;
  }

  static String _marker(TransferJob job) =>
      'camport-reservation-v1\n${job.id}\n${job.checksum}\n';

  @override
  Future<bool> isPublished(TransferJob job) async {
    // A private rename consumes staging. While it exists a same-name file
    // could belong to someone else, even if its bytes happen to match.
    if (job.commitPending &&
        job.temporaryPath != null &&
        await File(job.temporaryPath!).exists()) {
      return false;
    }
    final file = File(job.destinationPath);
    return job.checksum != null &&
        await FileSystemEntity.type(file.path, followLinks: false) ==
            FileSystemEntityType.file &&
        await file.length() == job.totalBytes &&
        (await sha256.bind(file.openRead()).first).toString() == job.checksum;
  }

  @override
  void releaseReservation(TransferJob job) {
    final file = File(job.destinationPath);
    final marker = utf8.encode(_marker(job));
    if (FileSystemEntity.typeSync(file.path, followLinks: false) ==
            FileSystemEntityType.file &&
        file.lengthSync() == marker.length &&
        listEquals(file.readAsBytesSync(), marker)) {
      file.deleteSync();
    }
  }

  @override
  Publication? publishReserved(File partial, TransferJob job) {
    final destination = File(job.destinationPath);
    directory.createSync(recursive: true);
    try {
      destination.createSync(exclusive: true);
    } on FileSystemException {
      if (FileSystemEntity.typeSync(destination.path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        return null;
      }
      rethrow;
    }
    try {
      // A crash before this marker is written can leave an empty file. Only
      // reclaim an exact marker; never guess ownership from a filename.
      destination.writeAsStringSync(_marker(job), flush: true);
      partial.renameSync(destination.path);
      return const Publication();
    } catch (_) {
      releaseReservation(job);
      rethrow;
    }
  }
}
