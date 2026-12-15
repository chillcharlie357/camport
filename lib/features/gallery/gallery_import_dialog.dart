import 'package:flutter/material.dart';

import '../../data/local/shared_storage.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/models/transfer_job.dart';
import '../../domain/ports/import_destination.dart';
import '../import_queue/transfer_queue.dart';

final class GalleryImportChoice {
  const GalleryImportChoice(this.kind, {this.viewQueue = false});

  final String kind;
  final bool viewQueue;
}

final class GalleryImportSummary {
  const GalleryImportSummary({
    required this.pendingFiles,
    required this.skippedCount,
  });

  final List<CameraFile> pendingFiles;
  final int skippedCount;
}

final class GalleryImportConfirmation {
  const GalleryImportConfirmation(this.pendingFiles, this.target);

  final List<CameraFile> pendingFiles;
  final ImportDestination target;
}

/// Filters [files] against jobs already saved or queued for the same target.
///
/// A Pictures target sends non-image formats to Downloads, so each file is
/// matched against the target the runtime will actually enqueue it into.
GalleryImportSummary summarizeGalleryImport({
  required List<CameraFile> files,
  required Iterable<TransferJob> jobs,
  String? cameraId,
  ImportDestination Function(String kind)? resolveDestination,
  String kind = SharedStorageImportDestination.pictures,
  ImportDestination? target,
}) {
  final existing = jobs.toList(growable: false);
  final primary =
      target ?? (existing.isEmpty ? null : resolveDestination?.call(kind));
  final pending = <CameraFile>[];
  var skipped = 0;
  ImportDestination? downloads;
  var downloadsResolved = false;
  for (final file in files) {
    ImportDestination? fileTarget = primary;
    if (primary is SharedStorageImportDestination &&
        primary.kind == SharedStorageImportDestination.pictures &&
        !SharedStorageImportDestination.isImageName(file.name)) {
      if (!downloadsResolved) {
        downloadsResolved = true;
        downloads = resolveDestination?.call(
          SharedStorageImportDestination.downloads,
        );
      }
      fileTarget = downloads ?? primary;
    }
    final resolvedTarget = fileTarget;
    if (resolvedTarget != null &&
        existing.any(
          (job) => transferJobCoversSource(
            job,
            cameraId: cameraId,
            file: file,
            destination: resolvedTarget.directory,
            targetKind: resolvedTarget.kind,
            targetId: resolvedTarget.identity,
          ),
        )) {
      skipped++;
    } else {
      pending.add(file);
    }
  }
  return GalleryImportSummary(
    pendingFiles: List.unmodifiable(pending),
    skippedCount: skipped,
  );
}

Future<GalleryImportChoice?> showGalleryImportDialog(
  BuildContext context, {
  required List<CameraFile> files,
  required Iterable<TransferJob> jobs,
  String? cameraId,
  ImportDestination Function(String kind)? resolveDestination,
  required bool hasSharedStorage,
}) => showDialog<GalleryImportChoice>(
  context: context,
  builder: (_) => _ImportDialog(
    files: files,
    jobs: jobs,
    cameraId: cameraId,
    resolveDestination: resolveDestination,
    hasSharedStorage: hasSharedStorage,
  ),
);

/// Validates a confirmed import against the live session and selection, then
/// returns the files that still need to be enqueued for the chosen target.
GalleryImportConfirmation resolveGalleryImportChoice({
  required GalleryImportChoice choice,
  required List<CameraFile> files,
  required Iterable<TransferJob> Function()? importedJobs,
  required String? cameraId,
  required ImportDestination Function(String kind)? resolveDestination,
  required bool Function() isConnected,
  required bool Function() selectionStillSelected,
}) {
  if (!isConnected()) {
    throw StateError('相机已断开，请重连后重试');
  }
  if (!selectionStillSelected()) {
    throw StateError('所选文件已变化，请重新确认');
  }
  final target = resolveDestination?.call(choice.kind);
  if (target == null) {
    throw StateError('缺少保存目标，无法导入');
  }
  final summary = summarizeGalleryImport(
    files: files,
    jobs: importedJobs?.call() ?? const [],
    cameraId: cameraId,
    resolveDestination: resolveDestination,
    target: target,
  );
  return GalleryImportConfirmation(summary.pendingFiles, target);
}

class _ImportDialog extends StatefulWidget {
  const _ImportDialog({
    required this.files,
    required this.jobs,
    required this.cameraId,
    required this.resolveDestination,
    required this.hasSharedStorage,
  });

  final List<CameraFile> files;
  final Iterable<TransferJob> jobs;
  final String? cameraId;
  final ImportDestination Function(String kind)? resolveDestination;
  final bool hasSharedStorage;

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  String _kind = SharedStorageImportDestination.pictures;

  GalleryImportSummary _summary() => summarizeGalleryImport(
    files: widget.files,
    jobs: widget.jobs,
    cameraId: widget.cameraId,
    resolveDestination: widget.resolveDestination,
    kind: _kind,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final current = _summary();
    final pendingFiles = current.pendingFiles;
    final skippedCount = current.skippedCount;
    final totalBytes = pendingFiles.fold<int>(
      0,
      (sum, file) => sum + file.byteLength,
    );
    final counts = <CameraFileFormat, int>{};
    for (final file in pendingFiles) {
      counts.update(file.format, (value) => value + 1, ifAbsent: () => 1);
    }
    final summary = counts.entries
        .map((item) => '${cameraFormatLabel(item.key)} × ${item.value}')
        .join('　');
    final hasPending = pendingFiles.isNotEmpty;
    return AlertDialog(
      scrollable: true,
      title: Text('导入 ${pendingFiles.length} 个原始文件？'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _formatBytes(totalBytes),
            style: theme.textTheme.headlineMedium?.copyWith(
              color: colors.onSurface,
            ),
          ),
          if (summary.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              summary,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          if (skippedCount > 0) ...[
            const SizedBox(height: 10),
            Text(
              '跳过 $skippedCount 个已保存或已在队列的文件。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          if (widget.hasSharedStorage) ...[
            const SizedBox(height: 16),
            Text('保存位置', style: theme.textTheme.labelLarge),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: SharedStorageImportDestination.pictures,
                  label: Text('Pictures'),
                  icon: Icon(Icons.photo_library_outlined, size: 18),
                ),
                ButtonSegment(
                  value: SharedStorageImportDestination.downloads,
                  label: Text('Downloads'),
                  icon: Icon(Icons.download_outlined, size: 18),
                ),
              ],
              selected: {_kind},
              onSelectionChanged: (selection) =>
                  setState(() => _kind = selection.first),
            ),
            const SizedBox(height: 8),
            Text(
              _kind == SharedStorageImportDestination.pictures
                  ? 'Pictures/CamPort · JPEG、PNG 保存至相册，其余文件保存至下载目录'
                  : 'Downloads/CamPort · 全部原片保存到下载目录',
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            '导入保留原始格式与分辨率。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context)
                  .pop(GalleryImportChoice(_kind, viewQueue: !hasPending)),
          child: Text(hasPending ? '加入导入队列' : '查看导入队列'),
        ),
      ],
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
