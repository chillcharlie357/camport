import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app/app_runtime.dart';
import '../../domain/models/transfer_job.dart';
import '../saved_photo.dart';

String _stateLabel(TransferJob job) {
  if (job.state == TransferState.completed &&
      job.verification == PublicationStatus.unknown) {
    return '待核实';
  }
  return switch (job.state) {
    TransferState.queued => '待导入',
    TransferState.connecting => '连接中',
    TransferState.copying => '传输中',
    TransferState.interrupted => '已暂停',
    TransferState.completed => '已完成',
    TransferState.cancelled => '已取消',
    TransferState.failed => '失败',
  };
}

String _verificationLabel(PublicationStatus? status) => switch (status) {
  null => '未校验',
  PublicationStatus.matched => '已通过',
  PublicationStatus.missing => '文件缺失',
  PublicationStatus.lengthMismatch => '大小不符',
  PublicationStatus.contentMismatch => '内容不一致',
  PublicationStatus.unknown => '待核实',
};

String _targetLabel(TransferJob job) => switch (job.targetKind) {
  'appPrivate' => '应用私有目录',
  'pictures' => 'Pictures/CamPort',
  'downloads' => 'Downloads/CamPort',
  _ => job.targetId,
};

String _saveLocation(TransferJob job) =>
    job.mediaStoreUri ?? job.destinationPath;

String _publishLabel(TransferJob job) => switch (job.publishState) {
  PublishState.pending => '未发布',
  PublishState.verified => '已验证，待发布',
  PublishState.publishing =>
    job.state == TransferState.failed ? '发布结果待确认' : '发布中',
  PublishState.published => '已发布',
};

int _retryCount(TransferJob job) =>
    job.attemptCount > 0 ? job.attemptCount - 1 : 0;

double _jobProgress(TransferJob job) {
  if (job.totalBytes <= 0) return 0;
  return (job.bytesTransferred / job.totalBytes).clamp(0.0, 1.0);
}

bool _isPreviewableName(String name) {
  final lower = name.toLowerCase();
  return lower.endsWith('.jpg') ||
      lower.endsWith('.jpeg') ||
      lower.endsWith('.png');
}

/// Durable import queue viewer. Continue/pause drive [AppRuntime.resumeTransfers]
/// and [AppRuntime.pauseTransfers]; per-job pause, resume, retry, and cancel
/// affect one durable task. Original bytes and completed files are never
/// removed from here.
class ImportQueueScreen extends StatefulWidget {
  const ImportQueueScreen({required this.runtime, super.key});

  final AppRuntime runtime;

  @override
  State<ImportQueueScreen> createState() => _ImportQueueScreenState();
}

class _ImportQueueScreenState extends State<ImportQueueScreen> {
  AppRuntime get runtime => widget.runtime;
  String? _actionError;

  bool get _hasEligible => runtime.queue.jobs.any(
    (job) =>
        job.state == TransferState.queued ||
        job.state == TransferState.interrupted,
  );

  Future<void> _resume() async {
    try {
      setState(() => _actionError = null);
      await runtime.resumeTransfers();
    } catch (error) {
      if (mounted) setState(() => _actionError = error.toString());
    }
  }

  Future<void> _pause() async {
    try {
      setState(() => _actionError = null);
      await runtime.pauseTransfers();
    } catch (error) {
      if (mounted) setState(() => _actionError = error.toString());
    }
  }

  Future<void> _retry(TransferJob job) async {
    try {
      setState(() => _actionError = null);
      await runtime.retryJob(job.id);
    } catch (error) {
      if (mounted) setState(() => _actionError = error.toString());
    }
  }

  Future<void> _resumeJob(TransferJob job) async {
    try {
      setState(() => _actionError = null);
      await runtime.resumeJob(job.id);
    } catch (error) {
      if (mounted) setState(() => _actionError = error.toString());
    }
  }

  Future<void> _pauseJob(TransferJob job) async {
    try {
      setState(() => _actionError = null);
      await runtime.pauseJob(job.id);
    } catch (error) {
      if (mounted) setState(() => _actionError = error.toString());
    }
  }

  Future<void> _confirmCancel(TransferJob job) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('取消导入？'),
        content: const Text('相机中的原片不会被删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('返回'),
          ),
          FilledButton(
            key: const Key('confirm-cancel'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认取消'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _cancel(job);
  }

  Future<void> _cancel(TransferJob job) async {
    try {
      setState(() => _actionError = null);
      await runtime.queue.cancel(job.id);
    } catch (error) {
      if (mounted) setState(() => _actionError = error.toString());
    }
  }

  Future<void> _reverify(TransferJob job) async {
    try {
      setState(() => _actionError = null);
      await runtime.queue.reverify(job.id);
    } catch (error) {
      if (mounted) setState(() => _actionError = error.toString());
    }
  }

  void _openDetail(TransferJob job) {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => AnimatedBuilder(
            animation: runtime.queue,
            builder: (_, _) => _JobDetailScreen(
              runtime: runtime,
              job: runtime.queue.jobs.firstWhere((item) => item.id == job.id),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return AnimatedBuilder(
      animation: Listenable.merge([runtime, runtime.queue]),
      builder: (context, _) {
        final jobs = runtime.queue.jobs;
        final empty =
            jobs.isEmpty && runtime.error == null && _actionError == null;
        return Scaffold(
          appBar: AppBar(title: const Text('导入队列')),
          body: SafeArea(
            child: empty
                ? const _EmptyState()
                : Column(
                    children: [
                      _ControlBar(
                        running: runtime.queue.isRunning,
                        hasEligible: _hasEligible,
                        onResume: _resume,
                        onPause: _pause,
                      ),
                      if (runtime.error != null || _actionError != null)
                        _CenteredContent(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _actionError ?? runtime.error.toString(),
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: colors.error,
                                  ),
                                ),
                                if (!runtime.queue.isRunning && _hasEligible)
                                  TextButton(
                                    onPressed: _resume,
                                    child: const Text('重试继续导入'),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      if (runtime.queue.recoveryWarning != null)
                        _CenteredContent(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                            child: Text(
                              runtime.queue.recoveryWarning!,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                        ),
                      Expanded(
                        child: _CenteredContent(
                          child: ListView.builder(
                            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                            itemCount: jobs.length + 1,
                            itemBuilder: (context, index) {
                              if (index == 0) {
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: _QueueSummary(
                                    jobs: jobs,
                                    connected: runtime.connected,
                                  ),
                                );
                              }
                              final job = jobs[index - 1];
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 10),
                                child: _JobCard(
                                  job: job,
                                  onRetry: _retry,
                                  onResume: _resumeJob,
                                  onPause: _pauseJob,
                                  onCancel: _confirmCancel,
                                  onReverify: _reverify,
                                  onOpen: _openDetail,
                                ),
                              );
                            },
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}

class _CenteredContent extends StatelessWidget {
  const _CenteredContent({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: child,
    ),
  );
}

class _QueueSummary extends StatelessWidget {
  const _QueueSummary({required this.jobs, required this.connected});

  final List<TransferJob> jobs;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final completed = jobs
        .where((job) => job.state == TransferState.completed)
        .length;
    final remaining = jobs
        .where(
          (job) =>
              job.state != TransferState.completed &&
              job.state != TransferState.cancelled,
        )
        .length;
    final totalBytes = jobs.fold<int>(0, (sum, job) => sum + job.totalBytes);
    final transferred = jobs.fold<int>(
      0,
      (sum, job) =>
          sum +
          (job.bytesTransferred > job.totalBytes
              ? job.totalBytes
              : job.bytesTransferred),
    );
    final progress = totalBytes > 0 ? transferred / totalBytes : 0.0;
    final detail = remaining == 0
        ? '没有待处理的任务'
        : connected
        ? '还有 $remaining 个文件未完成'
        : '还有 $remaining 个文件未完成 · 等待连接相机';
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '已完成 $completed / ${jobs.length}',
                    key: const Key('queue-summary-count'),
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _formatBytes(totalBytes),
                  key: const Key('queue-summary-size'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                key: const Key('queue-overall-progress'),
                value: progress.clamp(0.0, 1.0),
                minHeight: 6,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              detail,
              key: const Key('queue-summary-detail'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.download_done_outlined,
              size: 40,
              color: colors.onSurfaceVariant,
            ),
            const SizedBox(height: 14),
            Text('暂无导入任务', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              '在图库选择文件后，导入任务会出现在这里。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ControlBar extends StatelessWidget {
  const _ControlBar({
    required this.running,
    required this.hasEligible,
    required this.onResume,
    required this.onPause,
  });

  final bool running;
  final bool hasEligible;
  final VoidCallback onResume;
  final VoidCallback onPause;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(bottom: BorderSide(color: colors.outlineVariant)),
      ),
      child: _CenteredContent(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
          child: Row(
            children: [
              Text('导入任务', style: theme.textTheme.titleMedium),
              const Spacer(),
              if (running)
                FilledButton(onPressed: onPause, child: const Text('暂停'))
              else if (hasEligible)
                FilledButton(onPressed: onResume, child: const Text('继续')),
            ],
          ),
        ),
      ),
    );
  }
}

class _JobCard extends StatelessWidget {
  const _JobCard({
    required this.job,
    required this.onRetry,
    required this.onResume,
    required this.onPause,
    required this.onCancel,
    required this.onReverify,
    required this.onOpen,
  });

  final TransferJob job;
  final ValueChanged<TransferJob> onRetry;
  final ValueChanged<TransferJob> onResume;
  final ValueChanged<TransferJob> onPause;
  final ValueChanged<TransferJob> onCancel;
  final ValueChanged<TransferJob> onReverify;
  final ValueChanged<TransferJob> onOpen;

  bool get _retryable =>
      job.state == TransferState.failed || job.state == TransferState.cancelled;

  bool get _resumable => job.state == TransferState.interrupted;

  bool get _pausable => job.state.isInFlight;

  bool get _cancellable =>
      job.state == TransferState.queued ||
      job.state == TransferState.connecting ||
      job.state == TransferState.copying ||
      job.state == TransferState.interrupted;

  bool get _reverifiable =>
      job.isSharedStorage &&
      (job.state == TransferState.completed ||
          job.state == TransferState.failed);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final progress = _jobProgress(job);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => onOpen(job),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      job.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _stateLabel(job),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: _stateColor(context, job),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            if (job.totalBytes > 0) ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(value: progress, minHeight: 6),
              ),
              const SizedBox(height: 6),
              Text(
                '${_formatBytes(job.bytesTransferred)} / ${_formatBytes(job.totalBytes)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
            if (job.lastError != null && job.lastError!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                job.lastError!,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
              ),
            ],
            if (_reverifiable ||
                _retryable ||
                _resumable ||
                _pausable ||
                _cancellable) ...[
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 4,
                children: [
                  if (_reverifiable)
                    TextButton(
                      key: Key('reverify-${job.id}'),
                      onPressed: () => onReverify(job),
                      child: const Text('重新核验'),
                    ),
                  if (_pausable)
                    TextButton(
                      key: Key('pause-${job.id}'),
                      onPressed: () => onPause(job),
                      child: const Text('暂停任务'),
                    ),
                  if (_resumable)
                    TextButton(
                      key: Key('resume-${job.id}'),
                      onPressed: () => onResume(job),
                      child: const Text('继续任务'),
                    ),
                  if (_retryable)
                    TextButton(
                      key: Key('retry-${job.id}'),
                      onPressed: () => onRetry(job),
                      child: const Text('重试'),
                    ),
                  if (_cancellable)
                    TextButton(
                      key: Key('cancel-${job.id}'),
                      onPressed: () => onCancel(job),
                      child: const Text('取消'),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LocalPhotoScreen extends StatelessWidget {
  const _LocalPhotoScreen({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(name)),
    body: SafeArea(
      child: Center(
        child: InteractiveViewer(
          minScale: 0.5,
          maxScale: 4,
          child: SavedPhoto.bytes(
            bytes,
            filename: name,
            cacheWidth: 2048,
            errorBuilder: (context, error, stack) => const Padding(
              padding: EdgeInsets.all(24),
              child: Text('本机文件无法解码，请使用文件管理器打开原始文件。'),
            ),
          ),
        ),
      ),
    ),
  );
}

class _JobDetailScreen extends StatelessWidget {
  const _JobDetailScreen({required this.runtime, required this.job});

  final AppRuntime runtime;
  final TransferJob job;

  Future<void> _openLocal(BuildContext context) async {
    try {
      final bytes = await runtime.readLocalPhoto(job);
      if (!context.mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => _LocalPhotoScreen(name: job.fileName, bytes: bytes),
        ),
      );
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('无法打开本机文件：$error')));
      }
    }
  }

  Future<void> _reverify(BuildContext context) async {
    try {
      await runtime.queue.reverify(job.id);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('无法重新核验：$error')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canPreview =
        job.state == TransferState.completed &&
        _isPreviewableName(job.fileName);
    final canReverify =
        job.isSharedStorage &&
        (job.state == TransferState.completed ||
            job.state == TransferState.failed);
    final progressPercent = (_jobProgress(job) * 100).round();
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(job.fileName, style: theme.textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(
          '${_stateLabel(job)} · ${_formatBytes(job.totalBytes)}',
          style: theme.textTheme.bodyMedium,
        ),
        if (canPreview) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const Key('open-local-photo'),
            onPressed: () => _openLocal(context),
            icon: const Icon(Icons.image_outlined),
            label: const Text('查看本机照片'),
          ),
        ],
        if (canReverify) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const Key('detail-reverify'),
            onPressed: () => _reverify(context),
            icon: const Icon(Icons.verified_user_outlined),
            label: const Text('重新核验'),
          ),
        ],
      ],
    );
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _DetailRow(label: '状态', value: _stateLabel(job)),
        const SizedBox(height: 12),
        _DetailRow(label: '文件大小', value: _formatBytes(job.totalBytes)),
        const SizedBox(height: 12),
        _DetailRow(
          label: '进度',
          value:
              '$progressPercent% · ${_formatBytes(job.bytesTransferred)} / ${_formatBytes(job.totalBytes)}',
        ),
        const SizedBox(height: 16),
        const Divider(height: 1),
        const SizedBox(height: 16),
        _DetailRow(label: '保存目标', value: _targetLabel(job)),
        const SizedBox(height: 12),
        _DetailRow(label: '发布状态', value: _publishLabel(job)),
        const SizedBox(height: 12),
        _DetailRow(label: '本机校验', value: _verificationLabel(job.verification)),
        const SizedBox(height: 12),
        _DetailRow(label: '保存位置', value: _saveLocation(job)),
        const SizedBox(height: 12),
        _DetailRow(label: '重试次数', value: '${_retryCount(job)}'),
        if (job.lastError != null && job.lastError!.isNotEmpty) ...[
          const SizedBox(height: 12),
          _DetailRow(label: '最近错误', value: job.lastError!),
        ],
        const SizedBox(height: 12),
        _DetailRow(label: '本机 SHA-256', value: job.checksum ?? '尚未计算'),
      ],
    );
    return Scaffold(
      appBar: AppBar(title: const Text('导入详情')),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 720;
            return SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 960),
                  child: wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(flex: 4, child: header),
                            const SizedBox(width: 24),
                            Expanded(flex: 5, child: details),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            header,
                            const SizedBox(height: 20),
                            details,
                          ],
                        ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: theme.textTheme.bodyMedium?.copyWith(color: colors.onSurface),
        ),
      ],
    );
  }
}

Color _stateColor(BuildContext context, TransferJob job) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final dark = theme.brightness == Brightness.dark;
  if (job.state == TransferState.completed &&
      job.verification == PublicationStatus.unknown) {
    return dark ? const Color(0xFFFFB74D) : const Color(0xFFB26A00);
  }
  return switch (job.state) {
    TransferState.completed =>
      dark ? const Color(0xFF81C784) : const Color(0xFF2E7D32),
    TransferState.failed => colors.error,
    TransferState.cancelled => colors.onSurfaceVariant,
    TransferState.copying => colors.primary,
    _ => colors.onSurface,
  };
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
