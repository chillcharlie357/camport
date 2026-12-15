import 'dart:convert';

import '../../domain/models/camera_file.dart';
import '../../domain/models/transfer_job.dart';

enum PreviewDownloadPhase { idle, queued, transferring, saved, failed }

/// Stable key for one physical camera file. It includes the camera and source
/// revision so status never leaks across format siblings or replaced files.
String previewDownloadFileKey({
  required String cameraId,
  required CameraFile file,
}) => jsonEncode([
  cameraId,
  file.id,
  file.name,
  file.byteLength,
  file.thumbnailKey,
  file.directory,
  file.capturedAt?.toUtc().toIso8601String(),
]);

bool jobMatchesPreviewFile(
  TransferJob job, {
  required String cameraId,
  required CameraFile file,
}) {
  if (job.cameraId != cameraId) return false;
  if (job.totalBytes != file.byteLength) return false;
  if (job.sourceName != null && job.sourceName != file.name) return false;
  if (job.sourceVersion != null && job.sourceVersion != file.thumbnailKey) {
    return false;
  }
  if (job.sourceDirectory != null && job.sourceDirectory != file.directory) {
    return false;
  }
  if (job.sourceCapturedAt != null &&
      job.sourceCapturedAt!.toUtc() != file.capturedAt?.toUtc()) {
    return false;
  }
  if (job.cameraFileId == file.id) return true;
  // A reconnect can allocate a new camera handle for the same original. Only
  // treat a different handle as the same file when the complete immutable
  // source identity matches.
  return job.sourceVersion != null &&
      job.sourceVersion!.isNotEmpty &&
      job.sourceVersion == file.thumbnailKey &&
      job.sourceName != null &&
      job.sourceName == file.name &&
      job.sourceDirectory == file.directory &&
      job.sourceCapturedAt?.toUtc() == file.capturedAt?.toUtc();
}

/// Publication is verified only when the queue completed, committed the
/// published state, and (for shared storage) confirmed the target content.
bool isVerifiedPublishedJob(TransferJob job) {
  if (job.state != TransferState.completed ||
      job.publishState != PublishState.published) {
    return false;
  }
  if (job.isSharedStorage) return job.verification == PublicationStatus.matched;
  return job.verification == null ||
      job.verification == PublicationStatus.matched;
}

final class PreviewDownloadStatus {
  const PreviewDownloadStatus({
    required this.phase,
    required this.connected,
    this.job,
    this.path,
    this.error,
    this.unverified = false,
  });

  final PreviewDownloadPhase phase;
  final bool connected;
  final TransferJob? job;
  final String? path;
  final String? error;

  /// A completed shared job whose publication could not be confirmed.
  final bool unverified;

  bool get isSaved => phase == PreviewDownloadPhase.saved;
  bool get isActive =>
      phase == PreviewDownloadPhase.queued ||
      phase == PreviewDownloadPhase.transferring;

  bool get canStart => connected && phase == PreviewDownloadPhase.idle;
  bool get canRetry =>
      connected && phase == PreviewDownloadPhase.failed && !unverified;
  bool get canReverify => phase == PreviewDownloadPhase.failed && unverified;

  String get statusLabel => switch (phase) {
    PreviewDownloadPhase.idle => connected ? '待下载' : '待下载 · 未连接相机',
    PreviewDownloadPhase.queued => '排队中',
    PreviewDownloadPhase.transferring => '正在传输当前原片…',
    PreviewDownloadPhase.saved => '已保存原片',
    PreviewDownloadPhase.failed =>
      unverified
          ? '待核实：${error ?? '暂时无法核实共享存储中的原片'}'
          : '下载失败：${error ?? '未知错误'}',
  };

  String get actionTooltip => switch (phase) {
    PreviewDownloadPhase.idle => connected ? '下载当前格式' : '未连接相机，无法开始下载',
    PreviewDownloadPhase.queued => '排队中',
    PreviewDownloadPhase.transferring => '正在传输当前原片',
    PreviewDownloadPhase.saved => '已保存原片',
    PreviewDownloadPhase.failed =>
      unverified
          ? '重新核验'
          : connected
          ? '重试下载'
          : '未连接相机，无法重试',
  };
}

PreviewDownloadStatus resolvePreviewDownloadStatus({
  required CameraFile file,
  required String cameraId,
  required Iterable<TransferJob> jobs,
  required bool connected,
  bool pending = false,
  bool localQueued = false,
  String? localSavedPath,
  String? localError,
  bool localUnverified = false,
}) {
  TransferJob? active;
  TransferJob? unverified;
  TransferJob? failed;
  for (final job in jobs) {
    if (!jobMatchesPreviewFile(job, cameraId: cameraId, file: file)) continue;
    if (isVerifiedPublishedJob(job)) {
      return PreviewDownloadStatus(
        phase: PreviewDownloadPhase.saved,
        connected: connected,
        job: job,
        path: job.destinationPath,
      );
    }
    switch (job.state) {
      case TransferState.queued:
      case TransferState.connecting:
      case TransferState.copying:
        active = job;
      case TransferState.completed:
        if (job.isSharedStorage) {
          unverified = job;
        } else {
          failed = job;
        }
      case TransferState.failed:
      case TransferState.cancelled:
      case TransferState.interrupted:
        failed = job;
    }
  }
  if (active != null) {
    return PreviewDownloadStatus(
      phase: active.state == TransferState.queued
          ? PreviewDownloadPhase.queued
          : PreviewDownloadPhase.transferring,
      connected: connected,
      job: active,
    );
  }
  if (pending) {
    return PreviewDownloadStatus(
      phase: PreviewDownloadPhase.transferring,
      connected: connected,
    );
  }
  if (unverified != null) {
    return PreviewDownloadStatus(
      phase: PreviewDownloadPhase.failed,
      connected: connected,
      job: unverified,
      error:
          unverified.lastError ??
          (unverified.isSharedStorage ? '暂时无法核实共享存储中的原片' : '尚未确认发布成功，未标记为已保存'),
      unverified: true,
    );
  }
  if (failed != null) {
    return PreviewDownloadStatus(
      phase: PreviewDownloadPhase.failed,
      connected: connected,
      job: failed,
      error:
          failed.lastError ??
          (failed.state == TransferState.completed
              ? '尚未确认发布成功，未标记为已保存'
              : '导入失败'),
    );
  }
  if (localSavedPath != null) {
    return PreviewDownloadStatus(
      phase: PreviewDownloadPhase.saved,
      connected: connected,
      path: localSavedPath,
    );
  }
  if (localError != null) {
    return PreviewDownloadStatus(
      phase: PreviewDownloadPhase.failed,
      connected: connected,
      error: localError,
      unverified: localUnverified,
    );
  }
  return PreviewDownloadStatus(
    phase: localQueued
        ? PreviewDownloadPhase.queued
        : PreviewDownloadPhase.idle,
    connected: connected,
  );
}
