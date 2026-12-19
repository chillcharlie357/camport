import 'dart:convert';
import 'dart:io';

import 'camera_file.dart';
import 'gallery_entry.dart' as gallery;

enum TransferState {
  queued,
  connecting,
  copying,
  interrupted,
  completed,
  cancelled,
  failed,
}

enum PublishState { pending, verified, publishing, published }

enum PublicationStatus {
  matched,
  missing,
  lengthMismatch,
  contentMismatch,
  unknown,
}

extension TransferStateStatus on TransferState {
  /// Work the queue can be executing or about to execute.
  bool get isInFlight =>
      this == TransferState.queued ||
      this == TransferState.connecting ||
      this == TransferState.copying;

  /// Work that a global or per-job resume may pick up.
  bool get isRunnable =>
      this == TransferState.queued || this == TransferState.interrupted;

  /// Work that can be scheduled again after stopping for any reason.
  bool get isResumableFailure =>
      this == TransferState.failed ||
      this == TransferState.cancelled ||
      this == TransferState.interrupted;
}

/// Durable identity and local import state. [checksum] is a SHA-256 of the
/// downloaded local bytes, not a checksum supplied or verified by the camera.
final class TransferJob {
  const TransferJob({
    required this.id,
    required this.cameraFileId,
    required this.destinationPath,
    this.mediaStoreUri,
    this.verification,
    this.targetKind = 'appPrivate',
    this.targetId = '',
    this.publishState = PublishState.pending,
    required this.state,
    required this.bytesTransferred,
    required this.totalBytes,
    required this.attemptCount,
    this.lastError,
    this.cameraId = '',
    this.fileName = '',
    this.sourceVersion,
    this.thumbnailCacheKey,
    this.sourceCapturedAt,
    this.sourceName,
    this.sourceDirectory,
    this.photoIdentity,
    this.checksum,
    this.temporaryPath,
    this.lastActivityAt,
    this.unverifiedPartial = false,
  });

  final String id;
  final String cameraFileId;
  final String destinationPath;
  final String? mediaStoreUri;
  final PublicationStatus? verification;

  bool get isSharedStorage =>
      targetKind == 'pictures' || targetKind == 'downloads';

  /// Stable target selection, separate from the collision-adjusted file path.
  final String targetKind;
  final String targetId;
  final PublishState publishState;
  final TransferState state;
  final int bytesTransferred;
  final int totalBytes;
  final int attemptCount;
  final String? lastError;
  final String cameraId;
  final String fileName;
  final String? sourceVersion;
  final String? thumbnailCacheKey;
  final DateTime? sourceCapturedAt;

  /// Names and directory are the camera's original metadata, never the
  /// collision-adjusted local destination filename.
  final String? sourceName;
  final String? sourceDirectory;

  /// Stable same-name photo group used to associate future local metadata work.
  final String? photoIdentity;
  final String? checksum;
  final String? temporaryPath;
  final DateTime? lastActivityAt;

  /// A complete `.part` was observed before its bytes could be checksummed.
  /// It must not be treated like a disposable stale partial after a restart.
  final bool unverifiedPartial;

  /// Compatibility with queue-v1 snapshots written before publication states.
  bool get commitPending => publishState == PublishState.publishing;

  TransferJob copyWith({
    TransferState? state,
    int? bytesTransferred,
    int? attemptCount,
    String? destinationPath,
    String? mediaStoreUri,
    bool clearMediaStoreUri = false,
    PublicationStatus? verification,
    bool clearVerification = false,
    PublishState? publishState,
    String? fileName,
    String? checksum,
    bool clearChecksum = false,
    String? temporaryPath,
    bool clearTemporaryPath = false,
    DateTime? lastActivityAt,
    bool? unverifiedPartial,
    String? lastError,
    bool clearError = false,
  }) => TransferJob(
    id: id,
    cameraFileId: cameraFileId,
    cameraId: cameraId,
    destinationPath: destinationPath ?? this.destinationPath,
    mediaStoreUri: clearMediaStoreUri
        ? null
        : mediaStoreUri ?? this.mediaStoreUri,
    verification: clearVerification || state == TransferState.queued
        ? null
        : verification ?? this.verification,
    targetKind: targetKind,
    targetId: targetId,
    publishState: publishState ?? this.publishState,
    fileName: fileName ?? this.fileName,
    state: state ?? this.state,
    bytesTransferred: bytesTransferred ?? this.bytesTransferred,
    totalBytes: totalBytes,
    attemptCount: attemptCount ?? this.attemptCount,
    sourceVersion: sourceVersion,
    thumbnailCacheKey: thumbnailCacheKey,
    sourceCapturedAt: sourceCapturedAt,
    sourceName: sourceName,
    sourceDirectory: sourceDirectory,
    photoIdentity: photoIdentity,
    checksum: clearChecksum ? null : checksum ?? this.checksum,
    temporaryPath: clearTemporaryPath
        ? null
        : temporaryPath ?? this.temporaryPath,
    lastActivityAt: lastActivityAt ?? this.lastActivityAt,
    unverifiedPartial: unverifiedPartial ?? this.unverifiedPartial,
    lastError: clearError ? null : lastError ?? this.lastError,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'cameraFileId': cameraFileId,
    'cameraId': cameraId,
    'fileName': fileName,
    'destinationPath': destinationPath,
    if (mediaStoreUri != null) 'mediaStoreUri': mediaStoreUri,
    if (verification != null) 'verification': verification!.name,
    'targetKind': targetKind,
    'targetId': targetId,
    'publishState': publishState.name,
    'state': state.name,
    'bytesTransferred': bytesTransferred,
    'totalBytes': totalBytes,
    'attemptCount': attemptCount,
    'lastError': lastError,
    'sourceVersion': sourceVersion,
    if (thumbnailCacheKey != null) 'thumbnailCacheKey': thumbnailCacheKey,
    'sourceCapturedAt': sourceCapturedAt?.toUtc().toIso8601String(),
    'sourceName': sourceName,
    'sourceDirectory': sourceDirectory,
    'photoIdentity': photoIdentity,
    'checksum': checksum,
    'temporaryPath': temporaryPath,
    'lastActivityAt': lastActivityAt?.toUtc().millisecondsSinceEpoch,
    if (unverifiedPartial) 'unverifiedPartial': true,
    'commitPending': commitPending,
  };

  factory TransferJob.fromJson(Map<String, dynamic> json) {
    final result = TransferJob(
      id: json['id'] as String,
      cameraFileId: json['cameraFileId'] as String,
      destinationPath: json['destinationPath'] as String,
      mediaStoreUri: json['mediaStoreUri'] as String?,
      verification: json['verification'] == null
          ? null
          : PublicationStatus.values.byName(json['verification'] as String),
      targetKind: json['targetKind'] as String? ?? 'appPrivate',
      targetId:
          json['targetId'] as String? ??
          File(json['destinationPath'] as String).parent.path,
      publishState: json['commitPending'] == true
          ? PublishState.publishing
          : json['publishState'] != null
          ? PublishState.values.byName(json['publishState'] as String)
          : json['state'] == 'completed'
          ? PublishState.published
          : PublishState.pending,
      state: TransferState.values.byName(json['state'] as String),
      bytesTransferred: json['bytesTransferred'] as int,
      totalBytes: json['totalBytes'] as int,
      attemptCount: json['attemptCount'] as int,
      lastError: json['lastError'] as String?,
      cameraId: json['cameraId'] as String? ?? '',
      fileName: json['fileName'] as String? ?? '',
      sourceVersion: json['sourceVersion'] as String?,
      thumbnailCacheKey: json['thumbnailCacheKey'] as String?,
      sourceName: json['sourceName'] as String?,
      sourceDirectory: json['sourceDirectory'] as String?,
      photoIdentity: json['photoIdentity'] as String?,
      sourceCapturedAt: json['sourceCapturedAt'] == null
          ? null
          : DateTime.parse(json['sourceCapturedAt'] as String),
      checksum: json['checksum'] as String?,
      temporaryPath: json['temporaryPath'] as String?,
      lastActivityAt: json['lastActivityAt'] == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(
              (json['lastActivityAt'] as num).toInt(),
              isUtc: true,
            ),
      unverifiedPartial: json['unverifiedPartial'] == true,
    );
    if (result.photoIdentity != null) {
      if (result.photoIdentity!.length > 4096) {
        throw const FormatException('Invalid photo identity');
      }
      // Older queue snapshots have no sourceName. They remain importable, but
      // cannot be trusted for a future metadata write to a physical original.
      if (result.sourceName != null) {
        final source = CameraFile(
          id: result.cameraFileId,
          name: result.sourceName!,
          extension: '',
          format: CameraFileFormat.fromFileName(result.sourceName!),
          byteLength: result.totalBytes,
          thumbnailKey: result.sourceVersion,
          directory: result.sourceDirectory,
        );
        if (!gallery.isPhoto(source) ||
            gallery.photoIdentity(source, cameraId: result.cameraId) !=
                result.photoIdentity) {
          throw const FormatException(
            'Photo identity differs from camera source',
          );
        }
      } else {
        try {
          final parts = jsonDecode(result.photoIdentity!);
          if (parts is! List ||
              parts.length != 3 ||
              parts[0] != 'photo' ||
              parts[1] is! String ||
              parts[2] is! String ||
              (parts[2] as String).isEmpty) {
            throw const FormatException('Invalid legacy photo identity');
          }
        } on FormatException {
          throw const FormatException('Invalid legacy photo identity');
        }
      }
    }
    if (result.id.isEmpty ||
        result.targetKind.isEmpty ||
        result.targetId.isEmpty ||
        (result.state == TransferState.completed &&
            result.publishState != PublishState.published) ||
        result.totalBytes < 0 ||
        result.bytesTransferred < 0 ||
        result.attemptCount < 0 ||
        (result.sourceName != null &&
            (result.sourceName!.isEmpty ||
                result.sourceName!.length > 1024 ||
                result.sourceName!.contains(RegExp(r'[/\\\x00]')))) ||
        (result.sourceDirectory != null &&
            result.sourceDirectory!.length > 2048) ||
        (result.checksum != null &&
            !RegExp(r'^[a-f0-9]{64}$').hasMatch(result.checksum!)) ||
        (result.lastActivityAt != null &&
            result.lastActivityAt!.millisecondsSinceEpoch < 0) ||
        (result.unverifiedPartial &&
            (result.publishState != PublishState.pending ||
                result.checksum != null))) {
      throw const FormatException('Invalid transfer job');
    }
    return result;
  }
}
