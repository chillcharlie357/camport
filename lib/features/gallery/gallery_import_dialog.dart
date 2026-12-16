import 'package:flutter/material.dart';

import '../../app/prototype_widgets.dart';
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
}) => showModalBottomSheet<GalleryImportChoice>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: Colors.transparent,
  barrierColor: const Color(0x55000000),
  constraints: const BoxConstraints(maxWidth: double.infinity),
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
    final palette = context.prototype;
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
    final small = theme.textTheme.bodySmall?.copyWith(height: 1.55);
    final heading = theme.textTheme.titleMedium?.copyWith(fontSize: 17);
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    return LayoutBuilder(
      builder: (context, constraints) => Align(
        alignment: landscape ? Alignment.centerRight : Alignment.bottomCenter,
        heightFactor: 1,
        child: SizedBox(
          width: landscape ? 350 : double.infinity,
          height: landscape ? constraints.maxHeight : null,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: constraints.maxHeight * (landscape ? 1 : 0.9),
            ),
            child: Material(
              color: palette.dark ? const Color(0xFF191B1F) : palette.surface,
              borderRadius: landscape
                  ? const BorderRadius.horizontal(left: Radius.circular(16))
                  : const BorderRadius.vertical(top: Radius.circular(22)),
              clipBehavior: Clip.antiAlias,
              child: SafeArea(
                top: false,
                minimum: EdgeInsets.fromLTRB(22, landscape ? 4 : 12, 22, 26),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Semantics(
                            header: true,
                            child: Text(
                              '导入 ${pendingFiles.length} 个原始文件？',
                              style: heading,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: '取消',
                          onPressed: () => Navigator.of(context).pop(),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 44,
                            height: 44,
                          ),
                          icon: const PrototypeIcon('close'),
                        ),
                      ],
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            DecoratedBox(
                              decoration: BoxDecoration(
                                color: palette.background,
                                borderRadius: BorderRadius.circular(17),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(15),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _formatBytes(totalBytes),
                                      style: theme.textTheme.headlineMedium
                                          ?.copyWith(
                                            fontSize: 28,
                                            letterSpacing: -1,
                                          ),
                                    ),
                                    if (summary.isNotEmpty) ...[
                                      const SizedBox(height: 4),
                                      Text(summary, style: small),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(height: 14),
                            if (skippedCount > 0)
                              Text(
                                '跳过 $skippedCount 个已保存或已在队列的文件。',
                                style: small?.copyWith(fontSize: 13),
                              ),
                            const SizedBox(height: 19),
                            if (widget.hasSharedStorage) ...[
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 3,
                                ),
                                child: Text('保存位置', style: heading),
                              ),
                              const SizedBox(height: 10),
                              for (final kind in [
                                SharedStorageImportDestination.pictures,
                                SharedStorageImportDestination.downloads,
                              ])
                                _DestinationChoice(
                                  kind: kind,
                                  selected: _kind == kind,
                                  onTap: () => setState(() => _kind = kind),
                                ),
                            ],
                            const SizedBox(height: 8),
                            Text(
                              '导入保留原始格式与分辨率。',
                              style: small?.copyWith(fontSize: 13),
                            ),
                            const SizedBox(height: 14),
                            FilledButton(
                              style: FilledButton.styleFrom(
                                backgroundColor: palette.primaryButton,
                                foregroundColor: palette.onPrimaryButton,
                                minimumSize: const Size(0, 46),
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                textStyle: const TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: 0,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              onPressed: () => Navigator.of(context).pop(
                                GalleryImportChoice(
                                  _kind,
                                  viewQueue: !hasPending,
                                ),
                              ),
                              child: Text(
                                hasPending ? '加入导入队列' : '查看导入队列',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DestinationChoice extends StatelessWidget {
  const _DestinationChoice({
    required this.kind,
    required this.selected,
    required this.onTap,
  });

  final String kind;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final palette = context.prototype;
    final pictures = kind == SharedStorageImportDestination.pictures;
    return MergeSemantics(
      child: Semantics(
        checked: selected,
        inMutuallyExclusiveGroup: true,
        child: InkWell(
          key: ValueKey('import-destination-$kind'),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Row(
              children: [
                PrototypeIcon(
                  selected ? 'done' : 'check',
                  color: palette.accent,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        pictures ? 'Pictures/CamPort' : 'Downloads/CamPort',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: palette.foreground,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        pictures ? 'JPEG、PNG 保存至相册，其余文件保存至下载目录' : '全部原片保存到下载目录',
                        style: theme.textTheme.bodySmall?.copyWith(
                          height: 1.55,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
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
