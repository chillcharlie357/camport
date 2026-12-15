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

/// Durable import queue viewer. Continue/pause drive [AppRuntime.resumeTransfers]
/// and [AppRuntime.pauseTransfers]; retry and cancel mutate the durable queue
/// directly. Original bytes and completed files are never removed from here.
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
      await runtime.queue.retry(job.id);
      await _resume();
    } catch (error) {
      if (mounted) setState(() => _actionError = error.toString());
    }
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
    return AnimatedBuilder(
      animation: Listenable.merge([runtime, runtime.queue]),
      builder: (context, _) => Scaffold(
        appBar: AppBar(title: const Text('导入队列')),
        body: SafeArea(
          child:
              runtime.queue.jobs.isEmpty &&
                  runtime.error == null &&
                  _actionError == null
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
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _actionError ?? runtime.error.toString(),
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: Theme.of(context).colorScheme.error,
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
                    if (runtime.queue.recoveryWarning != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                        child: Text(
                          runtime.queue.recoveryWarning!,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    Expanded(
                      child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                        itemCount: runtime.queue.jobs.length,
                        itemBuilder: (context, index) {
                          final job = runtime.queue.jobs[index];
                          return _JobCard(
                            job: job,
                            onRetry: _retry,
                            onCancel: _cancel,
                            onReverify: _reverify,
                            onOpen: _openDetail,
                          );
                        },
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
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
            Text('暂无导入任务', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text('在图库选择文件后，导入任务会出现在这里。', textAlign: TextAlign.center),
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
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(bottom: BorderSide(color: colors.outline)),
      ),
      child: Row(
        children: [
          Text('导入任务', style: Theme.of(context).textTheme.titleMedium),
          const Spacer(),
          if (running)
            FilledButton(onPressed: onPause, child: const Text('暂停'))
          else if (hasEligible)
            FilledButton(onPressed: onResume, child: const Text('继续')),
        ],
      ),
    );
  }
}

class _JobCard extends StatelessWidget {
  const _JobCard({
    required this.job,
    required this.onRetry,
    required this.onCancel,
    required this.onReverify,
    required this.onOpen,
  });

  final TransferJob job;
  final ValueChanged<TransferJob> onRetry;
  final ValueChanged<TransferJob> onCancel;
  final ValueChanged<TransferJob> onReverify;
  final ValueChanged<TransferJob> onOpen;

  bool get _retryable =>
      job.state == TransferState.failed ||
      job.state == TransferState.cancelled ||
      job.state == TransferState.interrupted;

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
    final progress = job.totalBytes > 0
        ? job.bytesTransferred / job.totalBytes
        : 0.0;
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
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _stateLabel(job),
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: _stateColor(job, Theme.of(context).colorScheme),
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
                child: LinearProgressIndicator(
                  value: progress.clamp(0.0, 1.0),
                  minHeight: 6,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '${_formatBytes(job.bytesTransferred)} / ${_formatBytes(job.totalBytes)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (job.lastError != null && job.lastError!.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                job.lastError!,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: Theme.of(context).colorScheme.error),
              ),
            ],
            if (_reverifiable || _retryable || _cancellable) ...[
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (_reverifiable)
                    TextButton(
                      key: Key('reverify-${job.id}'),
                      onPressed: () => onReverify(job),
                      child: const Text('重新核验'),
                    ),
                  if (_retryable)
                    TextButton(
                      key: Key('retry-${job.id}'),
                      onPressed: () => onRetry(job),
                      child: const Text('重试'),
                    ),
                  if (_cancellable) ...[
                    if (_retryable) const SizedBox(width: 4),
                    TextButton(
                      key: Key('cancel-${job.id}'),
                      onPressed: () => onCancel(job),
                      child: const Text('取消'),
                    ),
                  ],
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
    final canPreview =
        job.state == TransferState.completed &&
        (job.fileName.toLowerCase().endsWith('.jpg') ||
            job.fileName.toLowerCase().endsWith('.jpeg') ||
            job.fileName.toLowerCase().endsWith('.png'));
    return Scaffold(
      appBar: AppBar(title: const Text('导入详情')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    job.fileName,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 8),
                  Text('${_stateLabel(job)} · ${_formatBytes(job.totalBytes)}'),
                  if (canPreview) ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () => _openLocal(context),
                      icon: const Icon(Icons.image_outlined),
                      label: const Text('查看本机照片'),
                    ),
                  ],
                  if (job.isSharedStorage &&
                      (job.state == TransferState.completed ||
                          job.state == TransferState.failed)) ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: () => _reverify(context),
                      icon: const Icon(Icons.verified_user_outlined),
                      label: const Text('重新核验'),
                    ),
                  ],
                  const SizedBox(height: 20),
                  const Divider(height: 1),
                  const SizedBox(height: 16),
                  _DetailRow(
                    label: '本机 SHA-256',
                    value: job.checksum ?? '尚未计算',
                  ),
                  const SizedBox(height: 12),
                  _DetailRow(
                    label: '保存目标',
                    value: job.targetKind == 'appPrivate'
                        ? '应用私有目录'
                        : job.targetId,
                  ),
                  const SizedBox(height: 12),
                  _DetailRow(
                    label: '发布状态',
                    value: switch (job.publishState) {
                      PublishState.pending => '未发布',
                      PublishState.verified => '已验证，待发布',
                      PublishState.publishing =>
                        job.state == TransferState.failed ? '发布结果待确认' : '发布中',
                      PublishState.published => '已发布',
                    },
                  ),
                  const SizedBox(height: 12),
                  _DetailRow(label: '保存位置', value: job.destinationPath),
                  const SizedBox(height: 12),
                  _DetailRow(label: '重试次数', value: '${job.attemptCount}'),
                  if (job.lastError != null && job.lastError!.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    _DetailRow(label: '最近错误', value: job.lastError!),
                  ],
                ],
              ),
            ),
          ),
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 2),
        Text(
          value,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: Theme.of(context).colorScheme.onSurface),
        ),
      ],
    );
  }
}

Color _stateColor(TransferJob job, ColorScheme colors) {
  if (job.state == TransferState.completed &&
      job.verification == PublicationStatus.unknown) {
    return colors.tertiary;
  }
  return switch (job.state) {
    TransferState.completed =>
      colors.brightness == Brightness.dark
          ? const Color(0xFF81C784)
          : const Color(0xFF2E7D32),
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
