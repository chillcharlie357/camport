import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../data/local/gallery_preferences.dart';
import '../../data/local/thumbnail_disk_cache.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/transfer_job.dart';
import '../../domain/ports/camera_adapter.dart';
import '../../domain/ports/import_destination.dart';
import 'camera_calendar_controller.dart';
import 'gallery_import_dialog.dart';
import 'gallery_screen.dart';
import 'gallery_selection_bar.dart';
import 'preview_import_result.dart';

class CameraCalendarScreen extends StatefulWidget {
  const CameraCalendarScreen({
    required this.calendar,
    required this.adapter,
    this.preferences,
    this.cameraName,
    this.cameraId,
    this.diskCache,
    this.cacheNamespace,
    this.onImport,
    this.onOpenQueue,
    this.activity,
    this.isTransferring,
    this.isConnected,
    this.connectionEpoch,
    this.resolveDestination,
    this.hasSharedStorage = false,
    this.onImportForView,
    this.onRetryDownload,
    this.onReadSavedPhoto,
    this.importedJobs,
    this.readImportedPhoto,
    this.disposeCalendar = false,
    super.key,
  });

  final CameraCalendarController calendar;
  final CameraAdapter adapter;
  final GalleryPreferences? preferences;
  final String? cameraName;
  final String? cameraId;
  final ThumbnailDiskCache? diskCache;
  final String? cacheNamespace;
  final Future<void> Function(List<CameraFile>, ImportDestination)? onImport;
  final ImportDestination Function(String kind)? resolveDestination;
  final bool hasSharedStorage;
  final Future<PreviewImportResult> Function(List<CameraFile>)? onImportForView;
  final Future<PreviewImportResult> Function(CameraFile file, TransferJob job)?
  onRetryDownload;
  final Future<Uint8List> Function(String path)? onReadSavedPhoto;
  final Iterable<TransferJob> Function()? importedJobs;
  final Future<Uint8List> Function(TransferJob job)? readImportedPhoto;
  final bool disposeCalendar;
  final VoidCallback? onOpenQueue;
  final Listenable? activity;
  final bool Function()? isTransferring;
  final bool Function()? isConnected;
  final int Function()? connectionEpoch;

  @override
  State<CameraCalendarScreen> createState() => _CameraCalendarScreenState();
}

class _CameraCalendarScreenState extends State<CameraCalendarScreen>
    with WidgetsBindingObserver {
  static const _monthCount = 10000 * 12;
  static const _dayHeight = 62.0;

  late final PageController _pager;
  late DateTime _month;
  late int _page;
  late bool _connected;
  late int _epoch;
  int? _pendingPage;
  bool _userNavigated = false;
  bool _importing = false;

  CameraCalendarController get calendar => widget.calendar;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _connected = _isConnected();
    _epoch = widget.connectionEpoch?.call() ?? 0;
    _month = _latestMonth() ?? _monthFor(_defaultPage());
    _page = _pageFor(_month);
    _pager = PageController(initialPage: _page);
    widget.activity?.addListener(_activityChanged);
    calendar.addListener(_calendarChanged);
    unawaited(calendar.ready);
    if (!calendar.hasSnapshot && !calendar.isScanning) {
      unawaited(calendar.refresh());
    }
  }

  @override
  void didUpdateWidget(covariant CameraCalendarScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activity != widget.activity) {
      oldWidget.activity?.removeListener(_activityChanged);
      widget.activity?.addListener(_activityChanged);
    }
    if (oldWidget.calendar != widget.calendar) {
      oldWidget.calendar.removeListener(_calendarChanged);
      widget.calendar.addListener(_calendarChanged);
      _pendingPage = null;
      _userNavigated = false;
      _calendarChanged();
      unawaited(calendar.ready);
      if (!calendar.hasSnapshot && !calendar.isScanning) {
        unawaited(calendar.refresh());
      }
    }
    _connected = _isConnected();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.activity?.removeListener(_activityChanged);
    calendar.removeListener(_calendarChanged);
    _pager.dispose();
    if (widget.disposeCalendar) calendar.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _isConnected()) {
      unawaited(calendar.refresh());
    }
  }

  bool _isConnected() =>
      widget.isConnected?.call() ?? widget.cameraName != null;

  void _activityChanged() {
    if (!mounted) return;
    final connected = _isConnected();
    final epoch = widget.connectionEpoch?.call() ?? 0;
    if (connected == _connected && epoch == _epoch) return;
    final reconnected = connected && (!_connected || epoch != _epoch);
    setState(() {
      _connected = connected;
      _epoch = epoch;
    });
    if (!connected) {
      calendar.markDisconnected();
    } else if (reconnected) {
      unawaited(calendar.refresh());
    }
  }

  void _calendarChanged() {
    if (!mounted || _userNavigated) return;
    final latest = _latestMonth();
    if (latest == null) return;
    final page = _pageFor(latest);
    if (_pendingPage == page) return;
    _pendingPage = page;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pager.hasClients || _pendingPage != page) return;
      _pendingPage = null;
      if (_userNavigated) return;
      if (page != _page) _pager.jumpToPage(page);
    });
  }

  DateTime? _latestMonth() {
    DateTime? latest;
    for (final key in calendar.countsByDay.keys) {
      final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(key);
      if (match == null) continue;
      final date = DateTime.tryParse(key);
      if (date == null) continue;
      if (latest == null || date.isAfter(latest)) latest = date;
    }
    return latest == null ? null : DateTime.utc(latest.year, latest.month);
  }

  int _defaultPage() {
    final now = DateTime.now();
    return _pageFor(DateTime.utc(now.year, now.month));
  }

  int _pageFor(DateTime month) => month.year * 12 + month.month - 1;

  DateTime _monthFor(int page) => DateTime.utc(page ~/ 12, page % 12 + 1);

  void _turnMonth(int delta) {
    _userNavigated = true;
    final target = _page + delta;
    if (target < 0 || target >= _monthCount) return;
    unawaited(
      _pager.animateToPage(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      ),
    );
  }

  Future<void> _chooseYear() async {
    _userNavigated = true;
    final year = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('选择年份'),
        content: SizedBox(
          width: 320,
          height: 280,
          child: YearPicker(
            firstDate: DateTime(1970),
            lastDate: DateTime(2100),
            selectedDate: _month,
            onChanged: (date) => Navigator.pop(context, date.year),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (mounted && year != null) {
      final page = _pageFor(DateTime.utc(year, _month.month));
      _pager.jumpToPage(page);
    }
  }

  Future<void> _sync({bool full = false}) async {
    if (!_isConnected()) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('相机未连接，暂时只能查看缓存')));
      return;
    }
    if (full) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('完整重建元信息？'),
          content: const Text('会重新读取相机上的全部文件信息，通常比日常同步慢。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('开始重建'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    await calendar.refresh(forceFull: full);
  }

  void _openFiles(String? date) {
    _userNavigated = true;
    if (_isConnected() && (!calendar.hasSnapshot || calendar.isStale)) {
      unawaited(calendar.refresh());
    }
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => GalleryScreen(
            adapter: widget.adapter,
            preferences: widget.preferences,
            cameraName: widget.cameraName,
            cameraId: widget.cameraId,
            diskCache: widget.diskCache,
            cacheNamespace: widget.cacheNamespace,
            onImport: widget.onImport,
            onOpenQueue: widget.onOpenQueue,
            activity: widget.activity,
            isTransferring: widget.isTransferring,
            isConnected: widget.isConnected,
            connectionEpoch: widget.connectionEpoch,
            resolveDestination: widget.resolveDestination,
            hasSharedStorage: widget.hasSharedStorage,
            onImportForView: widget.onImportForView,
            onRetryDownload: widget.onRetryDownload,
            onReadSavedPhoto: widget.onReadSavedPhoto,
            importedJobs: widget.importedJobs,
            readImportedPhoto: widget.readImportedPhoto,
            initialFiles: calendar.files,
            autoLoad: false,
            initialDate: date,
            initialFormat: calendar.activeFormat,
            selection: calendar.selection,
            calendar: calendar,
            title: '相机图库',
          ),
        ),
      ),
    );
  }

  List<CameraFile> get _selectedFiles {
    final selected = <CameraFile>[];
    final seen = <String>{};
    for (final file in calendar.files) {
      if (calendar.selection.contains(file.id) && seen.add(file.id)) {
        selected.add(file);
      }
    }
    for (final file in calendar.selection.snapshots) {
      if (seen.add(file.id)) selected.add(file);
    }
    return selected;
  }

  Future<void> _importSelected() async {
    final action = widget.onImport;
    if (!_isConnected() || action == null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('未连接相机，无法导入原片。')));
      return;
    }
    final files = _selectedFiles;
    if (_importing || files.isEmpty) return;
    final selection = calendar.selection;
    final session = calendar.session;
    final importedJobs = widget.importedJobs;
    setState(() => _importing = true);
    try {
      final choice = await showGalleryImportDialog(
        context,
        files: files,
        jobs: importedJobs?.call() ?? const [],
        cameraId: widget.cameraId,
        resolveDestination: widget.resolveDestination,
        hasSharedStorage: widget.hasSharedStorage,
      );
      if (!mounted || choice == null) return;
      if (choice.viewQueue) {
        widget.onOpenQueue?.call();
        return;
      }
      final confirmation = resolveGalleryImportChoice(
        choice: choice,
        files: files,
        importedJobs: importedJobs,
        cameraId: widget.cameraId,
        resolveDestination: widget.resolveDestination,
        isConnected: () => widget.isConnected?.call() != false,
        selectionStillSelected: () =>
            session == calendar.session &&
            selection == calendar.selection &&
            files.every(selection.stillSelected),
      );
      await action(confirmation.pendingFiles, confirmation.target);
      if (!mounted || session != calendar.session) return;
      selection.removeImported(files);
      widget.onOpenQueue?.call();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text('加入队列失败，选择已保留：$error')));
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([calendar, calendar.selection]),
      builder: (context, _) {
        final counts = calendar.countsByDay;
        return Scaffold(
          appBar: AppBar(
            title: const Text('相机日历'),
            actions: [
              IconButton(
                tooltip: '同步相机内容',
                onPressed: calendar.isScanning || !_connected
                    ? null
                    : () => unawaited(_sync()),
                icon: const Icon(Icons.sync),
              ),
              if (widget.onOpenQueue != null)
                IconButton(
                  tooltip: '导入队列',
                  onPressed: widget.onOpenQueue,
                  icon: const Icon(Icons.download_outlined),
                ),
              PopupMenuButton<String>(
                tooltip: '更多',
                enabled: _connected && !calendar.isScanning,
                onSelected: (value) {
                  if (value == 'sync') unawaited(_sync());
                  if (value == 'full') unawaited(_sync(full: true));
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'sync', child: Text('立即同步')),
                  PopupMenuItem(value: 'full', child: Text('完整重建元信息')),
                ],
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: CustomScrollView(
              slivers: [
                SliverToBoxAdapter(child: _buildCameraHeader(context)),
                SliverToBoxAdapter(child: _buildSyncState(context)),
                SliverToBoxAdapter(child: _buildFormatFilters(context)),
                SliverToBoxAdapter(child: _buildMonthHeader(context)),
                SliverToBoxAdapter(child: _buildWeekdays(context)),
                SliverToBoxAdapter(
                  child: SizedBox(
                    height: 6 * _dayHeight,
                    child: NotificationListener<ScrollStartNotification>(
                      onNotification: (event) {
                        if (event.dragDetails != null) _userNavigated = true;
                        return false;
                      },
                      child: PageView.builder(
                        controller: _pager,
                        itemCount: _monthCount,
                        onPageChanged: (page) {
                          setState(() {
                            _page = page;
                            _month = _monthFor(page);
                          });
                        },
                        itemBuilder: (context, page) {
                          final month = _monthFor(page);
                          return _MonthGrid(
                            month: month,
                            counts: counts,
                            onSelectDate: _openDatePage,
                          );
                        },
                      ),
                    ),
                  ),
                ),
                SliverToBoxAdapter(child: _buildDateShortcuts(context, counts)),
                const SliverToBoxAdapter(child: SizedBox(height: 24)),
              ],
            ),
          ),
          bottomNavigationBar: GallerySelectionBar(
            selectedCount: calendar.selection.count,
            isDemo: widget.onImport == null,
            canImport: _connected,
            onClear: calendar.selection.clear,
            onImport: () => unawaited(_importSelected()),
          ),
        );
      },
    );
  }

  void _openDatePage(String date) => _openFiles(date);

  Widget _buildCameraHeader(BuildContext context) {
    final name = widget.cameraName ?? '相机日历';
    final state = widget.cameraName == null
        ? '未连接 · 仅查看本机缓存'
        : _connected
        ? '已连接 · 打开日期后才读取缩略图'
        : '连接中断 · 缓存仍可查看';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name, style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 2),
                Text(state, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
          Text(
            '${calendar.totalCount} 个文件',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }

  Widget _buildSyncState(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final lastSync = calendar.lastSync;
    final lastLabel = lastSync == null
        ? '尚未同步'
        : '上次同步 ${_timeLabel(lastSync)}';
    final warning = calendar.isStale
        ? '缓存可能已过期，重新连接后会自动同步'
        : calendar.error != null
        ? calendar.hasSnapshot
              ? '同步失败，仍显示上次完整结果'
              : '扫描中断，结果未完整'
        : calendar.persistenceError != null
        ? '本次结果未能缓存，下次连接时将重新核对'
        : null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (calendar.isScanning)
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: LinearProgressIndicator(minHeight: 2),
            ),
          Row(
            children: [
              Icon(
                calendar.isScanning
                    ? Icons.sync
                    : calendar.error != null
                    ? Icons.error_outline
                    : Icons.cloud_done_outlined,
                size: 18,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  calendar.isScanning
                      ? calendar.hasSnapshot
                            ? '$lastLabel · 待核实'
                            : '扫描中 · 已发现 ${calendar.totalCount} 个文件'
                      : calendar.hasSnapshot &&
                            calendar.filters.first.count == 0
                      ? '相机中没有文件 · $lastLabel'
                      : lastLabel,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              if (calendar.error != null && _connected)
                TextButton(
                  onPressed: calendar.isScanning
                      ? null
                      : () => unawaited(calendar.refresh()),
                  child: const Text('重试'),
                ),
            ],
          ),
          if (warning != null)
            Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: scheme.tertiaryContainer,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                warning,
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: scheme.onTertiaryContainer),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildFormatFilters(BuildContext context) {
    final filters = calendar.filters;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Row(
        children: [
          for (final filter in filters) ...[
            ChoiceChip(
              label: Text('${filter.label} ${filter.count}'),
              selected: filter.format == calendar.activeFormat,
              onSelected: (_) => calendar.selectFormat(filter.format),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildMonthHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
      child: Row(
        children: [
          IconButton(
            tooltip: '上个月',
            onPressed: _page == 0 ? null : () => _turnMonth(-1),
            icon: const Icon(Icons.chevron_left),
          ),
          Expanded(
            child: Center(
              child: TextButton.icon(
                onPressed: _chooseYear,
                iconAlignment: IconAlignment.end,
                icon: const Icon(Icons.arrow_drop_down),
                label: Text(
                  '${_month.year}年${_month.month}月',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: '下个月',
            onPressed: _page >= _monthCount - 1 ? null : () => _turnMonth(1),
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    );
  }

  Widget _buildWeekdays(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 2, 20, 4),
      child: Row(
        children: [
          for (final day in '一二三四五六日'.split(''))
            Expanded(
              child: Center(
                child: Text(day, style: Theme.of(context).textTheme.bodySmall),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildDateShortcuts(BuildContext context, Map<String, int> counts) {
    final unknown = counts['unknown'] ?? 0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          OutlinedButton.icon(
            onPressed: () => _openFiles(null),
            icon: const Icon(Icons.photo_library_outlined, size: 18),
            label: Text('全部文件 · ${calendar.totalCount}'),
          ),
          if (unknown > 0)
            OutlinedButton.icon(
              onPressed: () => _openFiles('unknown'),
              icon: const Icon(Icons.help_outline, size: 18),
              label: Text('未知日期 · $unknown'),
            ),
        ],
      ),
    );
  }

  String _timeLabel(DateTime value) {
    final local = value.toLocal();
    final now = DateTime.now();
    final time =
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    if (local.year == now.year &&
        local.month == now.month &&
        local.day == now.day) {
      return '今天 $time';
    }
    return '${local.month}月${local.day}日 $time';
  }
}

class _MonthGrid extends StatelessWidget {
  const _MonthGrid({
    required this.month,
    required this.counts,
    required this.onSelectDate,
  });

  final DateTime month;
  final Map<String, int> counts;
  final ValueChanged<String> onSelectDate;

  @override
  Widget build(BuildContext context) {
    final offset = month.weekday - DateTime.monday;
    final days = DateUtils.getDaysInMonth(month.year, month.month);
    final prefix = month.toIso8601String().substring(0, 7);
    final now = DateTime.now();
    final today = DateTime.utc(now.year, now.month, now.day);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Table(
        children: [
          for (var firstDay = 1 - offset; firstDay <= days; firstDay += 7)
            TableRow(
              children: [
                for (var day = firstDay; day < firstDay + 7; day++)
                  if (day < 1 || day > days)
                    const SizedBox(
                      height: _CameraCalendarScreenState._dayHeight,
                    )
                  else
                    _buildDay(context, prefix, day, today),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildDay(
    BuildContext context,
    String prefix,
    int day,
    DateTime today,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final key = '$prefix-${day.toString().padLeft(2, '0')}';
    final count = counts[key] ?? 0;
    final date = DateTime.tryParse(key);
    final isToday =
        date != null &&
        date.year == today.year &&
        date.month == today.month &&
        date.day == today.day;
    final enabled = count > 0;
    return Semantics(
      button: enabled,
      enabled: enabled,
      label: enabled ? '$key · $count 个文件' : key,
      child: SizedBox(
        height: _CameraCalendarScreenState._dayHeight,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: TextButton(
            key: ValueKey('calendar-day-$key'),
            onPressed: enabled ? () => onSelectDate(key) : null,
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
                side: isToday
                    ? BorderSide(color: scheme.primary)
                    : BorderSide.none,
              ),
              backgroundColor: enabled ? scheme.surface : Colors.transparent,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      '$day',
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                        color: enabled
                            ? scheme.onSurface
                            : scheme.onSurface.withValues(alpha: 0.38),
                        fontWeight: enabled ? FontWeight.w600 : null,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                if (enabled)
                  Text(
                    '$count',
                    maxLines: 1,
                    style: Theme.of(context).textTheme.labelSmall
                        ?.copyWith(color: scheme.primary, letterSpacing: 0),
                  )
                else
                  const SizedBox(height: 11),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
