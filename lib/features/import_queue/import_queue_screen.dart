import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app/app_runtime.dart';
import '../../app/app_theme.dart';
import '../../app/prototype_widgets.dart';
import '../../data/local/shared_storage.dart';
import '../../data/local/thumbnail_disk_cache.dart';
import '../../domain/models/transfer_job.dart';
import '../../domain/ports/camera_adapter.dart';
import '../gallery/photo_preview_gestures.dart';
import '../gallery/preview_download_state.dart';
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

String? _errorLabel(TransferJob job) =>
    job.lastError?.replaceFirst(RegExp(r'^(Bad state|Exception): '), '');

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

bool _supportsPublishedThumbnail(String name) {
  final lower = name.toLowerCase();
  return _isPreviewableName(name) ||
      lower.endsWith('.arw') ||
      lower.endsWith('.dng') ||
      lower.endsWith('.cr2');
}

String _photoLabel(TransferJob job) {
  final extension = job.fileName.contains('.')
      ? job.fileName.split('.').last.toUpperCase()
      : '';
  final format = switch (extension) {
    'JPG' || 'JPEG' => 'JPEG',
    'ARW' || 'DNG' || 'CR2' => 'RAW',
    _ => extension,
  };
  return [
    if (format.isNotEmpty) format,
    _formatBytes(job.totalBytes),
  ].join(' · ');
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
    if (job.thumbnailCacheKey != null) return job.thumbnailCacheKey;
    final namespace = runtime.thumbnailNamespace;
    final cameraId = runtime.profile?.id;
    if (namespace != null && cameraId != null) {
      _thumbnailNamespaces[cameraId] = namespace;
    }
    final jobNamespace = _thumbnailNamespaces[job.cameraId];
    if (jobNamespace == null) return null;
    return ThumbnailDiskCache.keyFor(
      jobNamespace,
      job.cameraFileId,
      job.sourceVersion,
      job.totalBytes,
      job.sourceCapturedAt,
    );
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
        final palette = context.prototype;
        final running = runtime.queue.isRunning;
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
        final notices = <Widget>[
          if (runtime.cameraNetworkNotice case final notice?)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: PrototypeCard(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.wifi_off, size: 18, color: palette.dim),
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
          if (actionError != null || recoveryWarning != null)
            PrototypeCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (actionError != null)
                    Text(actionError, style: TextStyle(color: palette.danger)),
                  if (recoveryWarning != null) Text(recoveryWarning),
                  if (actionError != null && !running && _hasEligible)
                    _TransferAction(
                      label: '重试继续导入',
                      onPressed: _resume,
                      color: palette.accent,
                    ),
                ],
              ),
            ),
        ];
        final temporary = showTemporaryCard
            ? _TemporaryFilesCard(
                summary: temporarySummary,
                loading: _loadingTemporarySummary,
                cleaning: _cleaningTemporaryFiles,
                warning: temporaryWarning,
                onCleanup: _confirmCleanupTemporaryFiles,
              )
            : null;
        final summary = jobs.isEmpty
            ? null
            : _QueueSummary(
                jobs: jobs,
                connected: runtime.connected,
                onReconnect: !running && _hasEligible ? _resume : null,
              );
        Widget footer() => _QueueFooter(jobs: jobs);
        final rows = [
          for (var index = 0; index < jobs.length; index++)
            _JobRow(
              key: ValueKey(jobs[index].id),
              job: jobs[index],
              runtime: runtime,
              thumbnailKey: _thumbnailKey(jobs[index]),
              onRetry: () => _retry(jobs[index]),
              onResume: () => _resumeJob(jobs[index]),
              onPause: () => _pauseJob(jobs[index]),
              onOpen: () => _openDetail(jobs[index]),
            ),
        ];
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
            child: LayoutBuilder(
              builder: (context, constraints) {
                final size = MediaQuery.sizeOf(context);
                final tablet = size.shortestSide >= 600;
                final wide =
                    size.width > size.height && constraints.maxWidth >= 520;
                if (wide && !tablet && jobs.isNotEmpty) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(18, 0, 18, 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SizedBox(
                          width: 200,
                          child: ListView(
                            children: [?summary, ?temporary, ...notices],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _QueueList(rows: rows, footer: footer()),
                        ),
                      ],
                    ),
                  );
                }
                if (wide && tablet && jobs.isNotEmpty) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(26, 0, 26, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: constraints.maxHeight * 0.62,
                          ),
                          child: SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [?summary, ?temporary, ...notices],
                            ),
                          ),
                        ),
                        Expanded(
                          child: _QueueList(rows: rows, footer: footer()),
                        ),
                      ],
                    ),
                  );
                }
                final inset = tablet ? 24.0 : 16.0;
                return Padding(
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  child: CustomScrollView(
                    slivers: [
                      SliverList.list(
                        children: [
                          ...notices,
                          ?summary,
                          ?temporary,
                          if (empty) _EmptyState(connected: runtime.connected),
                        ],
                      ),
                      if (jobs.isNotEmpty)
                        DecoratedSliver(
                          decoration: BoxDecoration(
                            color: palette.surface,
                            borderRadius: BorderRadius.circular(
                              tablet ? 20 : 17,
                            ),
                          ),
                          sliver: SliverList.list(
                            key: const Key('queue-list'),
                            children: [...rows, footer()],
                          ),
                        ),
                      SliverToBoxAdapter(
                        child: SizedBox(height: tablet ? 16 : 10),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

class _QueueList extends StatelessWidget {
  const _QueueList({required this.rows, required this.footer});

  final List<Widget> rows;
  final Widget footer;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    return PrototypeCard(
      key: const Key('queue-list'),
      margin: EdgeInsets.zero,
      padding: EdgeInsets.zero,
      color: palette.surface,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(17),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final cap = MediaQuery.sizeOf(context).shortestSide >= 600
                      ? 96.0
                      : 58.0;
                  final height = math.min(
                    cap,
                    constraints.maxHeight / rows.length,
                  );
                  return ListView.builder(
                    padding: EdgeInsets.zero,
                    itemCount: rows.length,
                    itemBuilder: (_, index) => ConstrainedBox(
                      constraints: BoxConstraints(minHeight: height),
                      child: rows[index],
                    ),
                  );
                },
              ),
            ),
            footer,
          ],
        ),
      ),
    );
  }
}

class _QueueFooter extends StatelessWidget {
  const _QueueFooter({required this.jobs});

  final List<TransferJob> jobs;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final total = jobs.fold<int>(0, (sum, job) => sum + job.totalBytes);
    final tablet = MediaQuery.sizeOf(context).shortestSide >= 600;
    return Padding(
      padding: EdgeInsets.fromLTRB(14, tablet ? 10 : 7, 14, tablet ? 12 : 9),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '共 ${jobs.length} 个文件',
              style: TextStyle(color: palette.dim, fontSize: 12),
            ),
          ),
          Text(
            _formatBytes(total),
            style: TextStyle(color: palette.dim, fontSize: 12),
          ),
        ],
      ),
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
  final tablet = MediaQuery.sizeOf(context).shortestSide >= 600;
  final titleSize = landscape == tablet ? 18.0 : (tablet ? 20.0 : 17.0);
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
        ?.copyWith(fontSize: titleSize, color: palette.foreground),
    title: Text(title),
    actions: actions,
  );
}

class _QueueSummary extends StatelessWidget {
  const _QueueSummary({
    required this.jobs,
    required this.connected,
    required this.onReconnect,
  });

  final List<TransferJob> jobs;
  final bool connected;
  final VoidCallback? onReconnect;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    final tablet = size.shortestSide >= 600;
    final phoneLandscape = landscape && !tablet && size.width >= 520;
    final tabletLandscape = tablet && landscape;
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
    final head = Column(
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
                  fontSize: phoneLandscape ? 14 : 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: 8),
            DecoratedBox(
              decoration: BoxDecoration(
                color: palette.subtle,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                child: Text(
                  _formatBytes(totalBytes),
                  key: const Key('queue-summary-size'),
                  style: TextStyle(color: palette.accent, fontSize: 12),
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
        const SizedBox(height: 5),
        Text(
          detail,
          key: const Key('queue-summary-detail'),
          style: TextStyle(color: palette.dim, fontSize: 12, height: 1.45),
        ),
        if (!connected && onReconnect != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Align(
              alignment: Alignment.centerLeft,
              child: _TransferAction(
                label: '重连相机',
                onPressed: onReconnect,
                color: palette.accent,
              ),
            ),
          ),
      ],
    );
    final stats = [
      _QueueStat(
        label: '全部文件',
        value: '${jobs.length} 个',
        compact: phoneLandscape,
      ),
      _QueueStat(label: '未完成', value: '$remaining 个', compact: phoneLandscape),
      _QueueStat(
        label: '连接状态',
        value: connected ? '已连接' : '未连接',
        compact: phoneLandscape,
      ),
    ];
    final Widget content;
    if (tabletLandscape) {
      content = Row(
        children: [
          Expanded(child: head),
          const SizedBox(width: 22),
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(left: BorderSide(color: palette.line)),
            ),
            child: Padding(
              padding: const EdgeInsets.only(left: 22),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var index = 0; index < stats.length; index++)
                    Padding(
                      padding: EdgeInsets.only(left: index == 0 ? 0 : 18),
                      child: stats[index],
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    } else if (tablet) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          head,
          const SizedBox(height: 14),
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: palette.line)),
            ),
            child: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: Row(
                children: [
                  for (final stat in stats)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: palette.background,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            child: stat,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    } else if (phoneLandscape) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          head,
          const SizedBox(height: 6),
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: palette.line)),
            ),
            child: Column(
              children: [
                for (final stat in stats)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            stat.label,
                            style: TextStyle(
                              color: palette.dim,
                              fontSize: phoneLandscape ? 12 : 13,
                            ),
                          ),
                        ),
                        Text(
                          stat.value,
                          style: TextStyle(
                            color: palette.foreground,
                            fontSize: phoneLandscape ? 12 : 13,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      );
    } else {
      content = head;
    }
    return PrototypeCard(
      key: const Key('queue-summary'),
      margin: EdgeInsets.only(bottom: tablet && !landscape ? 16 : 14),
      padding: tabletLandscape
          ? const EdgeInsets.symmetric(horizontal: 20, vertical: 14)
          : phoneLandscape
          ? const EdgeInsets.symmetric(horizontal: 13, vertical: 11)
          : EdgeInsets.all(tablet ? 18 : 15),
      child: content,
    );
  }
}

class _QueueStat extends StatelessWidget {
  const _QueueStat({
    required this.label,
    required this.value,
    this.compact = false,
  });

  final String label;
  final String value;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(color: palette.dim, fontSize: compact ? 11 : 12),
        ),
        const SizedBox(height: 3),
        Text(
          value,
          style: TextStyle(
            color: palette.foreground,
            fontSize: compact ? 12 : 15,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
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
    required this.runtime,
    required this.thumbnailKey,
    required this.onRetry,
    required this.onResume,
    required this.onPause,
    required this.onOpen,
    super.key,
  });

  final TransferJob job;
  final AppRuntime runtime;
  final String? thumbnailKey;
  final VoidCallback onRetry;
  final VoidCallback onResume;
  final VoidCallback onPause;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    final tablet = size.shortestSide >= 600;
    final phoneLandscape = landscape && !tablet;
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
    final thumbSize = phoneLandscape
        ? 38.0
        : tablet
        ? (landscape ? 52.0 : 56.0)
        : 49.0;
    final horizontal = tablet ? 18.0 : (phoneLandscape ? 12.0 : 14.0);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onOpen,
        child: Container(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: palette.line)),
          ),
          padding: EdgeInsets.symmetric(
            horizontal: horizontal,
            vertical: tablet ? 10 : (phoneLandscape ? 5 : 9),
          ),
          child: Row(
            children: [
              SizedBox.square(
                dimension: thumbSize,
                child: _JobImage(
                  key: Key('job-thumbnail-${job.id}'),
                  runtime: runtime,
                  localUri:
                      job.isSharedStorage &&
                          isVerifiedPublishedJob(job) &&
                          _supportsPublishedThumbnail(job.fileName)
                      ? job.mediaStoreUri
                      : null,
                  expectedSize: job.totalBytes,
                  cacheKey: thumbnailKey,
                  radius: 8,
                  fit: BoxFit.cover,
                  placeholderSize: phoneLandscape ? 19 : (tablet ? 26 : 23),
                ),
              ),
              SizedBox(width: tablet ? 14 : (phoneLandscape ? 9 : 11)),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      job.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: tablet ? 16 : 15,
                        color: palette.foreground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    DefaultTextStyle.merge(
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        color: palette.dim,
                      ),
                      child: Wrap(
                        children: [
                          Text('${_formatBytes(job.totalBytes)} · '),
                          Text(
                            copying
                                ? '$status ${_progressPercent(job)}'
                                : status,
                          ),
                        ],
                      ),
                    ),
                    if (_errorLabel(job) case final error?
                        when error.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          error,
                          maxLines: phoneLandscape ? 1 : 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.45,
                            color: palette.danger,
                          ),
                        ),
                      ),
                    if (copying) ...[
                      const SizedBox(height: 6),
                      _TransferProgress(
                        value: _jobProgress(job),
                        label: '文件进度',
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 4),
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
        ),
      ),
    );
  }
}

class _JobImage extends StatefulWidget {
  const _JobImage({
    required this.runtime,
    required this.localUri,
    required this.expectedSize,
    required this.cacheKey,
    required this.radius,
    required this.fit,
    required this.placeholderSize,
    super.key,
  });

  final AppRuntime runtime;
  final String? localUri;
  final int expectedSize;
  final String? cacheKey;
  final double radius;
  final BoxFit fit;
  final double placeholderSize;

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
        oldWidget.localUri != widget.localUri ||
        oldWidget.expectedSize != widget.expectedSize ||
        oldWidget.runtime != widget.runtime) {
      _read();
    }
  }

  void _read() {
    final key = widget.cacheKey;
    final storage = widget.runtime.sharedStorageBackend;
    final uri = widget.localUri;
    final size = widget.expectedSize;
    _thumbnail = () async {
      if (key != null) {
        final bytes = await widget.runtime.cache.read(key);
        if (bytes != null && bytes.isNotEmpty) return bytes;
      }
      if (uri != null && storage is PublishedThumbnailSource) {
        return (storage as PublishedThumbnailSource).readThumbnail(uri, size);
      }
      return null;
    }();
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final placeholder = Center(
      child: PrototypeIcon(
        'folder',
        size: widget.placeholderSize,
        color: palette.dim,
      ),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: ColoredBox(
        color: palette.subtle,
        child: FutureBuilder<Uint8List?>(
          key: ValueKey((
            widget.cacheKey,
            widget.localUri,
            widget.expectedSize,
          )),
          future: _thumbnail,
          builder: (_, snapshot) {
            final bytes = snapshot.data;
            if (bytes == null || bytes.isEmpty) {
              return placeholder;
            }
            return Image(
              image: ResizeImage(
                MemoryImage(bytes),
                width: CameraAdapter.maxThumbnailEdge,
                policy: ResizeImagePolicy.fit,
              ),
              excludeFromSemantics: true,
              width: double.infinity,
              height: double.infinity,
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
    this.compact = false,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final Color color;
  final Color? background;
  final bool compact;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      foregroundColor: color,
      backgroundColor: background,
      minimumSize: Size(0, compact ? 38 : 46),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      textStyle: AppTypography.style(
        fontSize: compact || background == null ? 14 : 15,
        fontWeight: 600,
        letterSpacing: 0,
      ),
    ),
    child: Text(label, textAlign: TextAlign.center),
  );
}

class _DetailPhotoState {
  const _DetailPhotoState({this.bytes, this.isLocal = false});
  final Uint8List? bytes;
  final bool isLocal;
}

class _JobDetailScreen extends StatefulWidget {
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

  @override
  State<_JobDetailScreen> createState() => _JobDetailScreenState();
}

class _JobDetailScreenState extends State<_JobDetailScreen> {
  late Future<_DetailPhotoState> _photo;
  bool _opening = false;

  TransferJob get job => widget.job;
  AppRuntime get runtime => widget.runtime;

  bool get _canReadLocal =>
      job.state == TransferState.completed && _isPreviewableName(job.fileName);

  @override
  void initState() {
    super.initState();
    _photo = _loadDisplayPhoto();
  }

  @override
  void didUpdateWidget(covariant _JobDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.job;
    if (widget.thumbnailKey != oldWidget.thumbnailKey ||
        job.id != previous.id ||
        job.state != previous.state ||
        job.checksum != previous.checksum ||
        job.verification != previous.verification ||
        job.destinationPath != previous.destinationPath) {
      _photo = _loadDisplayPhoto();
    }
  }

  Future<_DetailPhotoState> _loadDisplayPhoto() async {
    final key = widget.thumbnailKey;
    if (key != null) {
      try {
        final bytes = await runtime.cache.read(key);
        if (bytes != null && bytes.isNotEmpty) {
          return _DetailPhotoState(bytes: bytes);
        }
      } catch (_) {}
    }
    if (job.isSharedStorage &&
        isVerifiedPublishedJob(job) &&
        _supportsPublishedThumbnail(job.fileName)) {
      final uri = job.mediaStoreUri;
      final storage = runtime.sharedStorageBackend;
      if (uri != null && storage is PublishedThumbnailSource) {
        try {
          final bytes = await (storage as PublishedThumbnailSource)
              .readThumbnail(uri, job.totalBytes);
          if (bytes != null && bytes.isNotEmpty) {
            return _DetailPhotoState(bytes: bytes);
          }
        } catch (_) {}
      }
    }
    return _loadLocalPhoto();
  }

  Future<_DetailPhotoState> _loadLocalPhoto() async {
    if (_canReadLocal) {
      try {
        final bytes = await runtime.readLocalPhoto(job);
        return _DetailPhotoState(bytes: bytes, isLocal: true);
      } catch (_) {}
    }
    return const _DetailPhotoState();
  }

  Future<void> _openViewer([_DetailPhotoState? preview]) async {
    if (_opening) return;
    _opening = true;
    try {
      var photo = preview;
      if (_canReadLocal && preview?.isLocal != true) {
        try {
          photo = _DetailPhotoState(
            bytes: await runtime.readLocalPhoto(job),
            isLocal: true,
          );
        } catch (error) {
          if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('无法打开本机文件：$error')));
        }
      }
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      final selected = photo;
      if (selected == null || selected.bytes?.isNotEmpty != true) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => _PhotoViewerScreen(job: job, photo: selected),
        ),
      );
    } finally {
      _opening = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final tablet = MediaQuery.sizeOf(context).shortestSide >= 600;
    final canPreview = _canReadLocal;
    final canReverify =
        job.isSharedStorage &&
        (job.state == TransferState.completed ||
            job.state == TransferState.failed);
    final canCancel =
        job.state.isInFlight || job.state == TransferState.interrupted;
    final primaryAction = switch (job.state) {
      TransferState.queued ||
      TransferState.connecting ||
      TransferState.copying => (label: '暂停', tap: widget.onPause),
      TransferState.interrupted => (label: '继续', tap: widget.onResume),
      TransferState.failed ||
      TransferState.cancelled => (label: '重试', tap: widget.onRetry),
      TransferState.completed => (label: '查看本机照片', tap: () => _openViewer()),
    };
    final compact = landscape && !tablet;
    final inset = landscape ? (tablet ? 20.0 : 12.0) : (tablet ? 24.0 : 16.0);
    final info = _buildInfo(context, landscape: landscape, tablet: tablet);
    final actions = <Widget>[
      if (canPreview || job.state != TransferState.completed)
        _TransferAction(
          key: Key(canPreview ? 'open-local-photo' : 'detail-primary-action'),
          label: primaryAction.label,
          compact: compact,
          onPressed: primaryAction.tap,
          color: palette.onPrimaryButton,
          background: palette.primaryButton,
        ),
      if (canReverify)
        _TransferAction(
          key: const Key('detail-reverify'),
          label: '重新核验',
          compact: compact,
          onPressed: widget.onReverify,
          color: palette.accent,
        ),
      if (canCancel)
        _TransferAction(
          key: Key('cancel-${job.id}'),
          label: '取消任务',
          compact: compact,
          onPressed: widget.onCancel,
          color: palette.danger,
        ),
    ];
    final Widget area = FutureBuilder<_DetailPhotoState>(
      future: _photo,
      builder: (context, snapshot) {
        final photo = snapshot.data ?? const _DetailPhotoState();
        return _DetailPhotoArea(
          job: job,
          photo: photo,
          tablet: tablet,
          onDecodeError: () {
            final current = _photo;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || _photo != current) return;
              setState(() {
                _photo = photo.isLocal
                    ? Future.value(const _DetailPhotoState())
                    : _loadLocalPhoto();
              });
            });
          },
          onOpen: photo.bytes == null || photo.bytes!.isEmpty
              ? null
              : () => _openViewer(photo),
        );
      },
    );
    final Widget infoColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              inset,
              landscape ? (tablet ? 16 : 9) : 12,
              inset,
              10,
            ),
            child: info,
          ),
        ),
        if (actions.isNotEmpty)
          Container(
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: palette.line)),
            ),
            padding: EdgeInsets.fromLTRB(
              inset,
              compact ? 7 : (tablet ? 12 : 10),
              inset,
              compact ? 8 : 10,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var index = 0; index < actions.length; index++) ...[
                  if (index > 0) const SizedBox(height: 2),
                  actions[index],
                ],
              ],
            ),
          ),
      ],
    );
    return Scaffold(
      backgroundColor: palette.background,
      appBar: _transferAppBar(context, '导入详情'),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (landscape) {
              final side = tablet ? 320.0 : 236.0;
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: area),
                  SizedBox(
                    width: side,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border(left: BorderSide(color: palette.line)),
                      ),
                      child: infoColumn,
                    ),
                  ),
                ],
              );
            }
            final ratio = tablet ? 2 / 3 : 3 / 4;
            final desired = (constraints.maxWidth - 2 * inset) * ratio;
            final height = math.min(
              tablet ? 430.0 : 300.0,
              math.min(desired, constraints.maxHeight * 0.52),
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.fromLTRB(inset, 0, inset, 4),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(tablet ? 16 : 14),
                    child: SizedBox(height: height, child: area),
                  ),
                ),
                Expanded(child: infoColumn),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildInfo(
    BuildContext context, {
    required bool landscape,
    required bool tablet,
  }) {
    final palette = context.prototype;
    final checksum = job.checksum;
    final compact = landscape && !tablet;
    final cardPadding = EdgeInsets.symmetric(
      horizontal: compact ? 10 : (tablet ? 16 : 15),
      vertical: compact ? 7 : (tablet ? 14 : 12),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      job.fileName,
                      style: TextStyle(
                        fontSize: tablet
                            ? (landscape ? 18 : 20)
                            : (compact ? 14 : 16),
                        color: palette.foreground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _photoLabel(job),
                    style: TextStyle(color: palette.dim, fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            DecoratedBox(
              key: const Key('detail-status'),
              decoration: BoxDecoration(
                color: palette.subtle,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                child: Text(
                  _stateLabel(job),
                  style: TextStyle(
                    color: palette.foreground,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
        SizedBox(height: compact ? 6 : 10),
        PrototypeCard(
          margin: EdgeInsets.only(bottom: compact ? 7 : 12),
          padding: cardPadding,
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
        PrototypeCard(
          margin: EdgeInsets.zero,
          padding: cardPadding,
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
              if (_errorLabel(job) case final error? when error.isNotEmpty)
                _DetailRow(label: '最近错误', value: error),
              if (checksum != null)
                _DetailRow(label: '本机 SHA-256', value: checksum, small: true),
            ],
          ),
        ),
      ],
    );
  }
}

class _DetailPhotoArea extends StatelessWidget {
  const _DetailPhotoArea({
    required this.job,
    required this.photo,
    required this.tablet,
    required this.onOpen,
    required this.onDecodeError,
  });

  final TransferJob job;
  final _DetailPhotoState photo;
  final bool tablet;
  final VoidCallback? onOpen;
  final VoidCallback onDecodeError;

  @override
  Widget build(BuildContext context) {
    final folder = Center(
      child: PrototypeIcon(
        'folder',
        key: const Key('detail-photo-fallback'),
        size: tablet ? 52 : 38,
        color: const Color(0xFFA2A7AF),
      ),
    );
    Widget onError(BuildContext context, Object error, StackTrace? stack) {
      onDecodeError();
      return folder;
    }

    final bytes = photo.bytes;
    final Widget image;
    if (bytes == null || bytes.isEmpty) {
      image = folder;
    } else if (photo.isLocal) {
      image = SavedPhoto.bytes(
        bytes,
        filename: job.fileName,
        cacheWidth: 2048,
        errorBuilder: onError,
      );
    } else {
      image = Image.memory(
        bytes,
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.contain,
        filterQuality: FilterQuality.medium,
        errorBuilder: onError,
      );
    }
    return Material(
      color: const Color(0xFF090A0B),
      child: GestureDetector(
        key: const Key('detail-photo'),
        behavior: HitTestBehavior.opaque,
        onTap: onOpen,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(child: image),
            Positioned(
              top: 8,
              right: 8,
              child: Material(
                color: const Color(0xAA0B0D10),
                shape: const CircleBorder(),
                child: IconButton(
                  key: const Key('detail-photo-expand'),
                  tooltip: '全屏查看',
                  onPressed: onOpen,
                  constraints: const BoxConstraints.tightFor(
                    width: 36,
                    height: 36,
                  ),
                  padding: EdgeInsets.zero,
                  icon: const Icon(
                    Icons.open_in_full,
                    size: 17,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
            if (bytes != null && bytes.isNotEmpty)
              Positioned(
                left: 10,
                bottom: 9,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0xAA0B0D10),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Text(
                      '点击查看大图',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        height: 1.2,
                        decoration: TextDecoration.none,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _PhotoViewerScreen extends StatefulWidget {
  const _PhotoViewerScreen({required this.job, required this.photo});

  final TransferJob job;
  final _DetailPhotoState photo;

  @override
  State<_PhotoViewerScreen> createState() => _PhotoViewerScreenState();
}

class _PhotoViewerScreenState extends State<_PhotoViewerScreen> {
  final _zoom = TransformationController();
  bool _decodeFailed = false;

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  void _toggleZoom(Offset point, Size viewport) {
    if (_decodeFailed) return;
    if (_zoom.value.getMaxScaleOnAxis() > 1.001) {
      _zoom.value = Matrix4.identity();
      return;
    }
    _zoom.value = photoPreviewZoomMatrix(focalPoint: point, viewport: viewport);
  }

  @override
  Widget build(BuildContext context) {
    final folder = Center(
      child: PrototypeIcon(
        'folder',
        key: const Key('viewer-photo-fallback'),
        size: 52,
        color: const Color(0xFFA2A7AF),
      ),
    );
    Widget onError(BuildContext context, Object error, StackTrace? stack) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _decodeFailed = true);
      });
      return const SizedBox.shrink();
    }

    final job = widget.job;
    final bytes = widget.photo.bytes!;
    final image = widget.photo.isLocal
        ? SavedPhoto.bytes(
            bytes,
            filename: job.fileName,
            cacheWidth: 2048,
            errorBuilder: onError,
          )
        : Image.memory(bytes, errorBuilder: onError);
    return Scaffold(
      key: const Key('photo-viewer'),
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: const Color(0xFF0C0D10),
        foregroundColor: Colors.white,
        elevation: 0,
        scrolledUnderElevation: 0,
        titleSpacing: 0,
        title: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    job.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    '${_photoLabel(job)} · ${_stateLabel(job)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFA2A7AF),
                      fontSize: 12,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0x33FFFFFF),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                child: Text(
                  _stateLabel(job),
                  style: const TextStyle(color: Colors.white, fontSize: 11),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
        ),
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final viewport = Size(constraints.maxWidth, constraints.maxHeight);
            return Stack(
              fit: StackFit.expand,
              children: [
                GestureDetector(
                  key: const Key('photo-viewer-backdrop'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).maybePop(),
                  child: _decodeFailed
                      ? folder
                      : InteractiveViewer(
                          transformationController: _zoom,
                          minScale: 1,
                          maxScale: photoPreviewMaxZoom,
                          child: Center(
                            child: GestureDetector(
                              key: const Key('photo-viewer-image'),
                              behavior: HitTestBehavior.opaque,
                              onTapUp: (details) {
                                final box =
                                    context.findRenderObject()! as RenderBox;
                                _toggleZoom(
                                  box.globalToLocal(details.globalPosition),
                                  viewport,
                                );
                              },
                              child: FittedBox(
                                fit: BoxFit.contain,
                                child: image,
                              ),
                            ),
                          ),
                        ),
                ),
                if (!_decodeFailed)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 14,
                    child: IgnorePointer(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0x99000000),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: const Text(
                            '点击图片放大 · 点击空白关闭',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Color(0xFFC9CED6),
                              fontSize: 11,
                              decoration: TextDecoration.none,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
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
    this.small = false,
  });

  final String label;
  final String value;
  final String? description;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final tablet = MediaQuery.sizeOf(context).shortestSide >= 600;
    final style = TextStyle(
      color: palette.foreground,
      fontSize: small ? 12 : 14,
    );
    final valueText = Text(value, textAlign: TextAlign.end, style: style);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: palette.line)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          vertical: landscape ? (tablet ? 10 : 5) : (tablet ? 11 : 9),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(label, style: style.copyWith(color: palette.dim)),
            ),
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
