import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../app/app_runtime.dart';
import '../../app/prototype_widgets.dart';
import '../../data/local/thumbnail_disk_cache.dart';
import '../../domain/models/transfer_job.dart';
import '../../domain/ports/camera_adapter.dart';
import '../saved_photo.dart';
import 'transfer_queue.dart';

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

String _progressPercent(TransferJob job) =>
    '${(_jobProgress(job) * 100).round()}%';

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
  final _thumbnailNamespaces = <String, String>{};
  TemporaryTransferSummary? _temporarySummary;
  bool _loadingTemporarySummary = true;
  bool _cleaningTemporaryFiles = false;
  bool _temporaryRefreshInFlight = false;
  bool _temporaryRefreshAgain = false;
  Timer? _temporaryRefreshTimer;

  @override
  void initState() {
    super.initState();
    runtime.queue.addListener(_queueChanged);
    runtime.queue.ready.then(
      (_) {
        if (mounted) unawaited(_refreshTemporarySummary());
      },
      onError: (Object _) {
        if (mounted) {
          setState(() => _loadingTemporarySummary = false);
        }
      },
    );
  }

  @override
  void dispose() {
    _temporaryRefreshTimer?.cancel();
    runtime.queue.removeListener(_queueChanged);
    super.dispose();
  }

  void _queueChanged() {
    _temporaryRefreshTimer?.cancel();
    _temporaryRefreshTimer = Timer(const Duration(milliseconds: 250), () {
      if (mounted) unawaited(_refreshTemporarySummary());
    });
  }

  Future<void> _refreshTemporarySummary() async {
    if (!mounted) return;
    if (_temporaryRefreshInFlight) {
      _temporaryRefreshAgain = true;
      return;
    }
    _temporaryRefreshInFlight = true;
    try {
      final summary = await runtime.queue.temporarySummary();
      if (!mounted) return;
      setState(() {
        _temporarySummary = summary;
        _loadingTemporarySummary = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingTemporarySummary = false);
    } finally {
      _temporaryRefreshInFlight = false;
      if (_temporaryRefreshAgain && mounted) {
        _temporaryRefreshAgain = false;
        unawaited(_refreshTemporarySummary());
      }
    }
  }

  bool get _hasEligible =>
      runtime.queue.jobs.any((job) => job.state.isRunnable);

  Future<void> _resume() => _run(runtime.resumeTransfers);

  Future<void> _pause() => _run(runtime.pauseTransfers);

  Future<void> _retry(TransferJob job) => _run(() => runtime.retryJob(job.id));

  Future<void> _resumeJob(TransferJob job) =>
      _run(() => runtime.resumeJob(job.id));

  Future<void> _pauseJob(TransferJob job) =>
      _run(() => runtime.pauseJob(job.id));

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _actionError = null);
    try {
      await action();
      unawaited(_refreshTemporarySummary());
    } catch (error) {
      if (!mounted) return;
      setState(() => _actionError = error.toString());
      if (ModalRoute.isCurrentOf(context) == false) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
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
    if (confirmed == true && mounted) {
      await _run(() => runtime.queue.cancel(job.id));
    }
  }

  Future<void> _reverify(TransferJob job) =>
      _run(() => runtime.queue.reverify(job.id));

  Future<void> _confirmCleanupTemporaryFiles() async {
    final summary = _temporarySummary;
    if (_cleaningTemporaryFiles || summary == null || !summary.hasCleanable) {
      return;
    }
    final count = summary.cleanableJobCount + summary.orphanFileCount;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('清理临时文件？'),
        content: Text(
          '将删除 $count 个可清理的临时文件（${_formatBytes(summary.cleanableBytes)}）。'
          '清理后对应未完成的导入需要重新开始传输；相机中的原片和已导入的原片不会被删除。',
        ),
        actions: [
          TextButton(
            key: const Key('cancel-cleanup-temporary-files'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('返回'),
          ),
          FilledButton(
            key: const Key('confirm-cleanup-temporary-files'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认清理'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _actionError = null;
      _cleaningTemporaryFiles = true;
    });
    try {
      final result = await runtime.queue.cleanupTemporaryFiles(
        scope: summary.cleanupScope,
      );
      if (!mounted) return;
      if (result.hasFailures) {
        setState(() => _actionError = result.errorMessage);
      } else if (result.removedFiles > 0) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '已清理 ${result.removedFiles} 个临时文件，释放 ${_formatBytes(result.freedBytes)}',
            ),
          ),
        );
      }
      await _refreshTemporarySummary();
    } catch (error) {
      if (mounted) setState(() => _actionError = error.toString());
    } finally {
      if (mounted) {
        setState(() => _cleaningTemporaryFiles = false);
      }
    }
  }

  String? _thumbnailKey(TransferJob job) {
    final namespace = runtime.thumbnailNamespace;
    final cameraId = runtime.profile?.id;
    if (namespace != null && cameraId != null) {
      _thumbnailNamespaces[cameraId] = namespace;
    }
    final jobNamespace = _thumbnailNamespaces[job.cameraId];
    if (jobNamespace == null) return null;
    return jsonEncode([
      'thumbnail-v3',
      jobNamespace,
      job.cameraFileId,
      job.sourceVersion,
      job.totalBytes,
      job.sourceCapturedAt?.toIso8601String(),
    ]);
  }

  void _openDetail(TransferJob job) {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => AnimatedBuilder(
            animation: Listenable.merge([runtime, runtime.queue]),
            builder: (_, _) {
              final current = runtime.queue.jobs.firstWhere(
                (item) => item.id == job.id,
              );
              return _JobDetailScreen(
                runtime: runtime,
                job: current,
                thumbnailKey: _thumbnailKey(current),
                onPause: () => _pauseJob(current),
                onResume: () => _resumeJob(current),
                onRetry: () => _retry(current),
                onCancel: () => _confirmCancel(current),
                onReverify: () => _reverify(current),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([runtime, runtime.queue]),
      builder: (context, _) {
        final jobs = runtime.queue.jobs;
        final running = runtime.queue.isRunning;
        final palette = context.prototype;
        final actionError = _actionError ?? runtime.error?.toString();
        final recoveryWarning = runtime.queue.recoveryWarning;
        final temporaryWarning = runtime.queue.temporaryCleanupWarning;
        final temporarySummary = _temporarySummary;
        final hasUnfinishedJob = jobs.any(
          (job) => job.state != TransferState.completed,
        );
        final showTemporaryCard =
            (temporarySummary?.hasFiles ?? false) ||
            temporaryWarning != null ||
            (temporarySummary == null && hasUnfinishedJob);
        final empty =
            jobs.isEmpty && actionError == null && recoveryWarning == null;
        final landscape =
            MediaQuery.orientationOf(context) == Orientation.landscape;
        final inset = landscape ? 26.0 : 16.0;
        return Scaffold(
          backgroundColor: palette.background,
          appBar: _transferAppBar(
            context,
            '导入队列',
            actions: [
              if (running || _hasEligible)
                IconButton(
                  tooltip: running ? '暂停全部任务' : '继续全部任务',
                  onPressed: running ? _pause : _resume,
                  icon: PrototypeIcon(running ? 'pause' : 'play'),
                ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: ListView.builder(
              scrollCacheExtent: const ScrollCacheExtent.pixels(1200),
              padding: EdgeInsets.fromLTRB(
                inset,
                0,
                inset,
                landscape ? 12 : 10,
              ),
              itemCount: jobs.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (runtime.cameraNetworkNotice case final notice?)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: PrototypeCard(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  Icons.wifi_off,
                                  size: 18,
                                  color: palette.dim,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    notice,
                                    style: TextStyle(
                                      color: palette.foreground,
                                      fontSize: 13,
                                      height: 1.45,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      if (jobs.isNotEmpty)
                        _QueueSummary(jobs: jobs, connected: runtime.connected),
                      if (showTemporaryCard)
                        _TemporaryFilesCard(
                          summary: temporarySummary,
                          loading: _loadingTemporarySummary,
                          cleaning: _cleaningTemporaryFiles,
                          warning: temporaryWarning,
                          onCleanup: _confirmCleanupTemporaryFiles,
                        ),
                      if (!runtime.connected && !running && _hasEligible)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 14),
                          child: _TransferAction(
                            label: '重连相机',
                            onPressed: _resume,
                            color: palette.accent,
                          ),
                        ),
                      if (actionError != null || recoveryWarning != null)
                        PrototypeCard(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (actionError != null)
                                Text(
                                  actionError,
                                  style: TextStyle(color: palette.danger),
                                ),
                              if (recoveryWarning != null)
                                Text(recoveryWarning),
                              if (actionError != null &&
                                  !running &&
                                  _hasEligible)
                                _TransferAction(
                                  label: '重试继续导入',
                                  onPressed: _resume,
                                  color: palette.accent,
                                ),
                            ],
                          ),
                        ),
                      if (empty) _EmptyState(connected: runtime.connected),
                    ],
                  );
                }
                final job = jobs[index - 1];
                return _JobRow(
                  key: ValueKey(job.id),
                  job: job,
                  cache: runtime.cache,
                  thumbnailKey: _thumbnailKey(job),
                  first: index == 1,
                  last: index == jobs.length,
                  onRetry: () => _retry(job),
                  onResume: () => _resumeJob(job),
                  onPause: () => _pauseJob(job),
                  onOpen: () => _openDetail(job),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

AppBar _transferAppBar(
  BuildContext context,
  String title, {
  List<Widget> actions = const [],
}) {
  final palette = context.prototype;
  final canGoBack = ModalRoute.of(context)?.impliesAppBarDismissal ?? false;
  final landscape = MediaQuery.orientationOf(context) == Orientation.landscape;
  return AppBar(
    automaticallyImplyLeading: false,
    leading: canGoBack
        ? Padding(
            padding: EdgeInsets.only(left: landscape ? 12 : 9),
            child: IconButton(
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const PrototypeIcon('back'),
            ),
          )
        : null,
    leadingWidth: landscape ? 56 : 53,
    titleSpacing: canGoBack ? 1 : 19,
    toolbarHeight: landscape ? 48 : 55,
    backgroundColor: palette.background,
    foregroundColor: palette.foreground,
    scrolledUnderElevation: 0,
    titleTextStyle: Theme.of(context).textTheme.titleLarge
        ?.copyWith(fontSize: 18, color: palette.foreground),
    title: Text(title),
    actions: actions,
  );
}

class _QueueSummary extends StatelessWidget {
  const _QueueSummary({required this.jobs, required this.connected});

  final List<TransferJob> jobs;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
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
        : '等待相机重新连接';
    return PrototypeCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '已完成 $completed / ${jobs.length}',
                  key: const Key('queue-summary-count'),
                  style: TextStyle(
                    color: palette.foreground,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: palette.subtle,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    child: Text(
                      _formatBytes(totalBytes),
                      key: const Key('queue-summary-size'),
                      style: TextStyle(color: palette.accent, fontSize: 12),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 9),
          _TransferProgress(
            indicatorKey: const Key('queue-overall-progress'),
            value: progress.clamp(0.0, 1.0),
            label: '总进度',
          ),
          const SizedBox(height: 4),
          Text(
            detail,
            key: const Key('queue-summary-detail'),
            style: TextStyle(color: palette.dim, fontSize: 12, height: 1.55),
          ),
        ],
      ),
    );
  }
}

class _TemporaryFilesCard extends StatelessWidget {
  const _TemporaryFilesCard({
    required this.summary,
    required this.loading,
    required this.cleaning,
    required this.warning,
    required this.onCleanup,
  });

  final TemporaryTransferSummary? summary;
  final bool loading;
  final bool cleaning;
  final String? warning;
  final VoidCallback onCleanup;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final value = summary;
    return PrototypeCard(
      key: const Key('temporary-files-card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '临时传输文件',
                  style: TextStyle(
                    color: palette.foreground,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (loading)
                Text(
                  '统计中…',
                  style: TextStyle(color: palette.dim, fontSize: 11),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (value == null && loading)
            Text(
              '正在统计占用…',
              key: const Key('temporary-summary-loading'),
              style: TextStyle(color: palette.dim, fontSize: 12, height: 1.55),
            )
          else if (value == null)
            Text(
              '暂时无法读取临时文件占用',
              key: const Key('temporary-summary-unavailable'),
              style: TextStyle(color: palette.dim, fontSize: 12, height: 1.55),
            )
          else ...[
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(
                  '共占用 ${_formatBytes(value.totalBytes)}',
                  key: const Key('temporary-summary-total'),
                  style: TextStyle(
                    color: palette.foreground,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  value.hasCleanable
                      ? '可清理 ${_formatBytes(value.cleanableBytes)}'
                      : '当前没有可清理的临时文件',
                  key: const Key('temporary-summary-cleanable'),
                  style: TextStyle(
                    color: value.hasCleanable ? palette.accent : palette.dim,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
            if (value.protectedBytes > 0) ...[
              const SizedBox(height: 4),
              Text(
                '受保护占用 ${_formatBytes(value.protectedBytes)}',
                key: const Key('temporary-summary-protected'),
                style: TextStyle(
                  color: palette.dim,
                  fontSize: 12,
                  height: 1.55,
                ),
              ),
            ],
            if (value.orphanFileCount > 0) ...[
              const SizedBox(height: 4),
              Text(
                '含 ${value.orphanFileCount} 个孤立临时文件（${_formatBytes(value.orphanBytes)}）',
                key: const Key('temporary-summary-orphans'),
                style: TextStyle(
                  color: palette.dim,
                  fontSize: 12,
                  height: 1.55,
                ),
              ),
            ],
          ],
          if (warning != null) ...[
            const SizedBox(height: 6),
            Text(
              warning!,
              key: const Key('temporary-cleanup-warning'),
              style: TextStyle(color: palette.danger, fontSize: 12),
            ),
          ],
          if (value != null && value.hasCleanable) ...[
            const SizedBox(height: 6),
            Text(
              '清理后对应未完成的导入需要重新开始传输。相机与已导入原片不会被删除。',
              style: TextStyle(color: palette.dim, fontSize: 12, height: 1.55),
            ),
            const SizedBox(height: 4),
            _TransferAction(
              key: const Key('cleanup-temporary-files'),
              label: cleaning ? '正在清理…' : '清理临时文件',
              onPressed: cleaning ? null : onCleanup,
              color: palette.accent,
            ),
          ],
        ],
      ),
    );
  }
}

class _TransferProgress extends StatelessWidget {
  const _TransferProgress({
    required this.value,
    required this.label,
    this.indicatorKey,
  });

  final double value;
  final String label;
  final Key? indicatorKey;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 6,
    child: Center(
      child: LinearProgressIndicator(
        key: indicatorKey,
        value: value,
        minHeight: 3,
        borderRadius: BorderRadius.circular(4),
        stopIndicatorRadius: 0,
        trackGap: 0,
        color: const Color(0xFF40769E),
        backgroundColor: const Color(0xFFCCCCCC),
        semanticsLabel: label,
      ),
    ),
  );
}

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.connected});

  final bool connected;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 8),
      child: Column(
        children: [
          PrototypeIcon('folder', size: 53, color: palette.accent),
          const SizedBox(height: 8),
          Text(
            '暂无导入任务',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          Text(
            '在图库选择文件后，导入任务会出现在这里。',
            textAlign: TextAlign.center,
            style: TextStyle(color: palette.dim, fontSize: 13, height: 1.55),
          ),
          if (Navigator.of(context).canPop()) ...[
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: _TransferAction(
                label: connected ? '浏览图库' : '返回',
                color: palette.accent,
                background: palette.subtle,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _JobRow extends StatelessWidget {
  const _JobRow({
    required this.job,
    required this.cache,
    required this.thumbnailKey,
    required this.first,
    required this.last,
    required this.onRetry,
    required this.onResume,
    required this.onPause,
    required this.onOpen,
    super.key,
  });

  final TransferJob job;
  final ThumbnailDiskCache cache;
  final String? thumbnailKey;
  final bool first;
  final bool last;
  final VoidCallback onRetry;
  final VoidCallback onResume;
  final VoidCallback onPause;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final copying = job.state == TransferState.copying;
    final status = _stateLabel(job);
    final action = switch (job.state) {
      TransferState.queued ||
      TransferState.connecting ||
      TransferState.copying => (
        key: 'pause',
        label: '暂停任务',
        icon: 'pause',
        tap: onPause,
      ),
      TransferState.interrupted => (
        key: 'resume',
        label: '继续任务',
        icon: 'play',
        tap: onResume,
      ),
      TransferState.failed || TransferState.cancelled => (
        key: 'retry',
        label: '重试',
        icon: 'sync',
        tap: onRetry,
      ),
      TransferState.completed => (
        key: 'detail',
        label: '导入详情',
        icon: 'back',
        tap: onOpen,
      ),
    };
    const radius = Radius.circular(17);
    return Material(
      color: palette.surface,
      borderRadius: BorderRadius.vertical(
        top: first ? radius : Radius.zero,
        bottom: last ? radius : Radius.zero,
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: InkWell(
                    onTap: onOpen,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        children: [
                          SizedBox.square(
                            dimension: 49,
                            child: _JobImage(
                              cache: cache,
                              cacheKey: thumbnailKey,
                              radius: 7,
                              fit: BoxFit.cover,
                            ),
                          ),
                          const SizedBox(width: 11),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  job.fileName,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15,
                                    color: palette.foreground,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Wrap(
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      '${_formatBytes(job.totalBytes)} · ',
                                      style: TextStyle(
                                        fontSize: 12,
                                        height: 1.55,
                                        color: palette.dim,
                                      ),
                                    ),
                                    Text(
                                      copying
                                          ? '$status ${_progressPercent(job)}'
                                          : status,
                                      style: TextStyle(
                                        fontSize: 12,
                                        height: 1.55,
                                        color: palette.dim,
                                      ),
                                    ),
                                  ],
                                ),
                                if (job.lastError case final error?
                                    when error.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      error,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12,
                                        height: 1.55,
                                        color: palette.danger,
                                      ),
                                    ),
                                  ),
                                if (copying) ...[
                                  const SizedBox(height: 9),
                                  _TransferProgress(
                                    value: _jobProgress(job),
                                    label: '文件进度',
                                  ),
                                  const SizedBox(height: 4),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  key: Key('${action.key}-${job.id}'),
                  tooltip: action.label,
                  onPressed: action.tap,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 44,
                    height: 44,
                  ),
                  icon: action.icon == 'back'
                      ? RotatedBox(
                          quarterTurns: 2,
                          child: PrototypeIcon(
                            'back',
                            size: 20,
                            color: palette.dim,
                          ),
                        )
                      : PrototypeIcon(action.icon),
                ),
              ],
            ),
            if (!last) Divider(height: 1, thickness: 1, color: palette.line),
          ],
        ),
      ),
    );
  }
}

class _JobImage extends StatefulWidget {
  const _JobImage({
    required this.cache,
    required this.cacheKey,
    required this.radius,
    required this.fit,
    this.large = false,
  });

  final ThumbnailDiskCache cache;
  final String? cacheKey;
  final double radius;
  final BoxFit fit;
  final bool large;

  @override
  State<_JobImage> createState() => _JobImageState();
}

class _JobImageState extends State<_JobImage> {
  Future<Uint8List?>? _thumbnail;

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void didUpdateWidget(_JobImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cacheKey != widget.cacheKey ||
        oldWidget.cache != widget.cache) {
      _read();
    }
  }

  void _read() {
    final key = widget.cacheKey;
    _thumbnail = key == null ? null : widget.cache.read(key);
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final placeholder = SizedBox(
      height: widget.large ? 174 : null,
      child: Center(
        child: PrototypeIcon(
          'folder',
          size: widget.large ? 38 : 23,
          color: widget.large ? const Color(0xFFA2A7AF) : palette.dim,
        ),
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: ColoredBox(
        color: widget.large ? const Color(0xFF090A0B) : palette.subtle,
        child: FutureBuilder<Uint8List?>(
          key: ValueKey(widget.cacheKey),
          future: _thumbnail,
          builder: (_, snapshot) {
            final bytes = snapshot.data;
            if (bytes == null || bytes.isEmpty) return placeholder;
            return Image(
              image: ResizeImage(
                MemoryImage(bytes),
                width: CameraAdapter.maxThumbnailEdge,
                height: CameraAdapter.maxThumbnailEdge,
                policy: ResizeImagePolicy.fit,
              ),
              excludeFromSemantics: true,
              width: double.infinity,
              fit: widget.fit,
              errorBuilder: (_, _, _) => placeholder,
            );
          },
        ),
      ),
    );
  }
}

class _TransferAction extends StatelessWidget {
  const _TransferAction({
    required this.label,
    required this.onPressed,
    required this.color,
    this.background,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final Color color;
  final Color? background;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: color,
      backgroundColor: background,
      minimumSize: const Size(0, 46),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      textStyle: TextStyle(
        fontSize: background == null ? 14 : 15,
        fontWeight: FontWeight.w600,
        letterSpacing: 0,
      ),
    ),
    child: Text(label, textAlign: TextAlign.center),
  );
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
  const _JobDetailScreen({
    required this.runtime,
    required this.job,
    required this.thumbnailKey,
    required this.onPause,
    required this.onResume,
    required this.onRetry,
    required this.onCancel,
    required this.onReverify,
  });

  final AppRuntime runtime;
  final TransferJob job;
  final String? thumbnailKey;
  final VoidCallback onPause;
  final VoidCallback onResume;
  final VoidCallback onRetry;
  final VoidCallback onCancel;
  final VoidCallback onReverify;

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

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final canPreview =
        job.state == TransferState.completed &&
        _isPreviewableName(job.fileName);
    final canReverify =
        job.isSharedStorage &&
        (job.state == TransferState.completed ||
            job.state == TransferState.failed);
    final canCancel =
        job.state.isInFlight || job.state == TransferState.interrupted;
    final action = switch (job.state) {
      TransferState.queued ||
      TransferState.connecting ||
      TransferState.copying => (label: '暂停', tap: onPause),
      TransferState.interrupted => (label: '继续', tap: onResume),
      TransferState.failed ||
      TransferState.cancelled => (label: '重试', tap: onRetry),
      TransferState.completed => (
        label: '查看本机照片',
        tap: () => _openLocal(context),
      ),
    };
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: landscape ? 174 : 320),
          child: _JobImage(
            cache: runtime.cache,
            cacheKey: thumbnailKey,
            radius: 12,
            fit: BoxFit.contain,
            large: true,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(3, 12, 3, 10),
          child: Semantics(
            header: true,
            child: Text(
              job.fileName,
              style: TextStyle(
                fontSize: 14,
                color: palette.foreground,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        PrototypeCard(
          child: Column(
            children: [
              _DetailRow(label: '状态', value: _stateLabel(job)),
              _DetailRow(label: '文件大小', value: _formatBytes(job.totalBytes)),
              _DetailRow(
                label: '进度',
                value: _progressPercent(job),
                description:
                    '${_formatBytes(job.bytesTransferred)} / ${_formatBytes(job.totalBytes)}',
              ),
            ],
          ),
        ),
      ],
    );
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PrototypeCard(
          child: Column(
            children: [
              _DetailRow(label: '保存目标', value: _targetLabel(job)),
              _DetailRow(label: '发布状态', value: _publishLabel(job)),
              _DetailRow(label: '重试次数', value: '${_retryCount(job)}'),
              if (job.publishState == PublishState.published ||
                  job.state == TransferState.completed ||
                  job.mediaStoreUri != null)
                _DetailRow(label: '保存位置', value: _saveLocation(job)),
              if (job.verification != null ||
                  job.state == TransferState.completed)
                _DetailRow(
                  label: '本机校验',
                  value: _verificationLabel(job.verification),
                ),
              if (job.lastError case final error? when error.isNotEmpty)
                _DetailRow(label: '最近错误', value: error),
            ],
          ),
        ),
        if (canPreview || job.state != TransferState.completed)
          _TransferAction(
            key: canPreview ? const Key('open-local-photo') : null,
            label: action.label,
            onPressed: action.tap,
            color: palette.onPrimaryButton,
            background: palette.primaryButton,
          ),
        if (canReverify)
          _TransferAction(
            key: const Key('detail-reverify'),
            label: '重新核验',
            onPressed: onReverify,
            color: palette.accent,
          ),
        if (canCancel)
          _TransferAction(
            key: Key('cancel-${job.id}'),
            label: '取消任务',
            onPressed: onCancel,
            color: palette.danger,
          ),
        if (job.checksum case final checksum?)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '本机 SHA-256',
                  style: TextStyle(color: palette.dim, fontSize: 12),
                ),
                const SizedBox(height: 5),
                Text(
                  checksum,
                  style: TextStyle(
                    color: palette.foreground,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    final inset = landscape ? 26.0 : 16.0;
    return Scaffold(
      backgroundColor: palette.background,
      appBar: _transferAppBar(context, '导入详情'),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = landscape && constraints.maxWidth >= 560;
            return SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                inset,
                0,
                inset,
                landscape ? 12 : 10,
              ),
              child: wide
                  ? Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: header),
                        const SizedBox(width: 20),
                        Expanded(child: details),
                      ],
                    )
                  : Column(children: [header, details]),
            );
          },
        ),
      ),
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({
    required this.label,
    required this.value,
    this.description,
  });

  final String label;
  final String value;
  final String? description;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final style = TextStyle(color: palette.foreground, fontSize: 14);
    final valueText = Text(value, textAlign: TextAlign.end, style: style);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: palette.line)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(vertical: landscape ? 9 : 11),
        child: Row(
          children: [
            Flexible(child: Text(label, style: style)),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: description == null
                  ? valueText
                  : Tooltip(message: description, child: valueText),
            ),
          ],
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
