import 'package:flutter/material.dart';

import '../../data/local/shared_storage.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/models/transfer_job.dart';

final class GalleryImportChoice {
  const GalleryImportChoice(this.kind, {this.viewQueue = false});

  final String kind;
  final bool viewQueue;
}

final class GalleryImportSummary {
  const GalleryImportSummary({
    required this.pendingFiles,
    required this.skippedCount,
    required this.totalBytes,
    required this.counts,
  });

  final List<CameraFile> pendingFiles;
  final int skippedCount;
  final int totalBytes;
  final Map<CameraFileFormat, int> counts;
}

bool _active(TransferJob job) =>
    job.state == TransferState.queued ||
    job.state == TransferState.connecting ||
    job.state == TransferState.copying ||
    job.state == TransferState.interrupted;

bool _matchesSource(
  TransferJob job,
  CameraFile file, {
  required String? cameraId,
}) {
  if (cameraId != null && job.cameraId != cameraId) return false;
  if (job.totalBytes != file.byteLength ||
      job.sourceVersion != file.thumbnailKey ||
      job.sourceCapturedAt?.toUtc() != file.capturedAt?.toUtc()) {
    return false;
  }
  if (_active(job)) {
    return job.cameraFileId == file.id &&
        (job.sourceName == null || job.sourceName == file.name) &&
        (job.sourceDirectory == null || job.sourceDirectory == file.directory);
  }
  return job.state == TransferState.completed &&
      job.verification != PublicationStatus.unknown &&
      job.sourceVersion != null &&
      job.sourceVersion!.isNotEmpty &&
      job.sourceName == file.name &&
      job.sourceDirectory == file.directory;
}

GalleryImportSummary summarizeGalleryImport({
  required List<CameraFile> files,
  required Iterable<TransferJob> jobs,
  String? cameraId,
}) {
  final existing = jobs.toList(growable: false);
  final pending = <CameraFile>[];
  var skipped = 0;
  for (final file in files) {
    if (existing.any((job) => _matchesSource(job, file, cameraId: cameraId))) {
      skipped++;
    } else {
      pending.add(file);
    }
  }
  final counts = <CameraFileFormat, int>{};
  var totalBytes = 0;
  for (final file in pending) {
    counts.update(file.format, (value) => value + 1, ifAbsent: () => 1);
    totalBytes += file.byteLength;
  }
  return GalleryImportSummary(
    pendingFiles: List.unmodifiable(pending),
    skippedCount: skipped,
    totalBytes: totalBytes,
    counts: Map.unmodifiable(counts),
  );
}

Future<GalleryImportChoice?> showGalleryImportDialog(
  BuildContext context, {
  required List<CameraFile> files,
  required bool hasSharedStorage,
  int skippedCount = 0,
}) {
  final totalBytes = files.fold<int>(0, (sum, file) => sum + file.byteLength);
  final counts = <CameraFileFormat, int>{};
  for (final format in CameraFileFormat.values) {
    final count = files.where((file) => file.format == format).length;
    if (count > 0) counts[format] = count;
  }
  return showDialog<GalleryImportChoice>(
    context: context,
    builder: (_) => _ImportDialog(
      files: files,
      counts: counts,
      totalBytes: totalBytes,
      skippedCount: skippedCount,
      hasSharedStorage: hasSharedStorage,
    ),
  );
}

class _ImportDialog extends StatefulWidget {
  const _ImportDialog({
    required this.files,
    required this.counts,
    required this.totalBytes,
    required this.skippedCount,
    required this.hasSharedStorage,
  });

  final List<CameraFile> files;
  final Map<CameraFileFormat, int> counts;
  final int totalBytes;
  final int skippedCount;
  final bool hasSharedStorage;

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  String _kind = SharedStorageImportDestination.pictures;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final summary = widget.counts.entries
        .map((item) => '${cameraFormatLabel(item.key)} × ${item.value}')
        .join('　');
    final hasPending = widget.files.isNotEmpty;
    return AlertDialog(
      scrollable: true,
      title: Text('导入 ${widget.files.length} 个原始文件？'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _formatBytes(widget.totalBytes),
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
          if (widget.skippedCount > 0) ...[
            const SizedBox(height: 10),
            Text(
              '跳过 ${widget.skippedCount} 个已保存或已在队列的文件。',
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
