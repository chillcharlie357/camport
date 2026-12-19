import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/prototype_widgets.dart';
import '../../data/local/gallery_preferences.dart';
import '../../data/local/thumbnail_disk_cache.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/models/transfer_job.dart';
import '../../domain/ports/camera_adapter.dart';
import '../../domain/ports/import_destination.dart';
import 'camera_calendar_controller.dart';
import 'format_filter_row.dart';
import 'gallery_date_controls.dart';
import 'gallery_import_dialog.dart';
import 'gallery_screen.dart';
import 'gallery_selection_bar.dart';
import 'preview_import_result.dart';

typedef CameraReconnectStatus = ({
  bool pending,
  bool inFlight,
  bool exhausted,
  String? error,
  int retries,
  int maxRetries,
});

const CameraReconnectStatus idleCameraReconnectStatus = (
  pending: false,
  inFlight: false,
  exhausted: false,
  error: null,
  retries: 0,
  maxRetries: 0,
);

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
    this.networkNotice,
    this.reconnectStatus,
    this.onRetryReconnect,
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
  final String? Function()? networkNotice;
  final CameraReconnectStatus Function()? reconnectStatus;
  final VoidCallback? onRetryReconnect;

  @override
  State<CameraCalendarScreen> createState() => _CameraCalendarScreenState();
}

class _CameraCalendarScreenState extends State<CameraCalendarScreen>
    with WidgetsBindingObserver {
  static const _monthCount = 10000 * 12;
  late final PageController _pager;
  late DateTime _month;
  late int _page;
  late bool _connected;
  late int _epoch;
  String? _networkNotice;
  CameraReconnectStatus _reconnect = idleCameraReconnectStatus;
  int? _pendingPage;
  bool _userNavigated = false;
  bool _importing = false;
  Brightness? _appearance;
  String? _focusedDate;

  CameraCalendarController get calendar => widget.calendar;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _connected = _isConnected();
    _epoch = widget.connectionEpoch?.call() ?? 0;
    _networkNotice = widget.networkNotice?.call();
    _reconnect = _readReconnectStatus();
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
    _networkNotice = widget.networkNotice?.call();
    _reconnect = _readReconnectStatus();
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

  CameraReconnectStatus _readReconnectStatus() =>
      widget.reconnectStatus?.call() ?? idleCameraReconnectStatus;

  void _activityChanged() {
    if (!mounted) return;
    final connected = _isConnected();
    final epoch = widget.connectionEpoch?.call() ?? 0;
    final notice = widget.networkNotice?.call();
    final reconnect = _readReconnectStatus();
    if (connected == _connected &&
        epoch == _epoch &&
        notice == _networkNotice &&
        reconnect == _reconnect) {
      return;
    }
    final reconnected = connected && (!_connected || epoch != _epoch);
    setState(() {
      _connected = connected;
      _epoch = epoch;
      _networkNotice = notice;
      _reconnect = reconnect;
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
            appearance: _appearance,
            onAppearanceChanged: (value) {
              if (mounted) setState(() => _appearance = value);
            },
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
    final preferences = widget.preferences ?? GalleryPreferences.shared;
    final theme = switch (_appearance) {
      Brightness.dark => AppTheme.dark,
      Brightness.light => AppTheme.light,
      null => Theme.of(context),
    };
    return Theme(
      data: theme,
      child: ListenableBuilder(
        listenable: Listenable.merge([
          calendar,
          calendar.selection,
          preferences,
        ]),
        builder: (context, _) {
          final counts = calendar.countsByDay;
          final wide = galleryLandscape(context);
          final tablet = MediaQuery.sizeOf(context).shortestSide >= 600;
          final tabletLandscape = wide && tablet;
          final inset = tablet ? (wide ? 26.0 : 24.0) : (wide ? 18.0 : 16.0);
          final progress = _buildCameraStatus(context);
          final shortcuts = _buildDateShortcuts(context, counts, preferences);
          return Scaffold(
            appBar: AppBar(
              toolbarHeight: wide ? 46 : 52,
              leadingWidth: 48,
              leading: Navigator.of(context).canPop()
                  ? IconButton(
                      tooltip: '返回',
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const PrototypeIcon('back'),
                    )
                  : null,
              titleSpacing: Navigator.of(context).canPop() ? 6 : 19,
              title: const Text('相机日历'),
              actions: [
                if (widget.onOpenQueue != null)
                  IconButton(
                    tooltip: '导入队列',
                    onPressed: widget.onOpenQueue,
                    icon: const PrototypeIcon('list'),
                  ),
                PopupMenuButton<String>(
                  tooltip: '更多',
                  icon: const PrototypeIcon('more'),
                  onSelected: (value) {
                    switch (value) {
                      case 'display':
                        _showDisplaySettings(context, preferences);
                      case 'sync':
                        unawaited(_sync());
                      case 'full':
                        unawaited(_sync(full: true));
                      case 'queue':
                        widget.onOpenQueue?.call();
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'display', child: Text('筛选与显示')),
                    PopupMenuItem(
                      value: 'sync',
                      enabled: _connected && !calendar.isScanning,
                      child: const Text('立即同步'),
                    ),
                    if (widget.onOpenQueue != null)
                      const PopupMenuItem(value: 'queue', child: Text('导入队列')),
                    PopupMenuItem(
                      value: 'full',
                      enabled: _connected && !calendar.isScanning,
                      child: const Text('完整重建元信息'),
                    ),
                  ],
                ),
              ],
            ),
            body: SafeArea(
              top: false,
              child: tabletLandscape
                  ? Padding(
                      padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
                      child: CustomScrollView(
                        slivers: [
                          SliverToBoxAdapter(
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(child: progress),
                                const SizedBox(width: 20),
                                Expanded(child: shortcuts),
                              ],
                            ),
                          ),
                          const SliverToBoxAdapter(child: SizedBox(height: 14)),
                          SliverLayoutBuilder(
                            builder: (context, constraints) =>
                                SliverToBoxAdapter(
                                  child: _buildCalendar(
                                    context,
                                    counts,
                                    wide: wide,
                                    availableHeight:
                                        constraints.viewportMainAxisExtent -
                                        constraints.precedingScrollExtent,
                                  ),
                                ),
                          ),
                        ],
                      ),
                    )
                  : SingleChildScrollView(
                      padding: EdgeInsets.fromLTRB(inset, 0, inset, 12),
                      child: wide
                          ? Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    children: [
                                      progress,
                                      const SizedBox(height: 14),
                                      shortcuts,
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 20),
                                Expanded(
                                  child: _buildCalendar(
                                    context,
                                    counts,
                                    wide: wide,
                                  ),
                                ),
                              ],
                            )
                          : Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                progress,
                                const SizedBox(height: 14),
                                _buildCalendar(context, counts, wide: wide),
                                const SizedBox(height: 9),
                                shortcuts,
                              ],
                            ),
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
      ),
    );
  }

  void _showDisplaySettings(
    BuildContext context,
    GalleryPreferences preferences,
  ) {
    unawaited(
      showGalleryDisplaySheet(
        context,
        calendar: calendar,
        preferences: preferences,
        onAppearanceChanged: (value) => setState(() => _appearance = value),
      ),
    );
  }

  Widget _buildCameraStatus(BuildContext context) {
    final theme = Theme.of(context);
    final palette = context.prototype;
    final lastSync = calendar.lastSync;
    final lastLabel = lastSync == null
        ? '尚未同步'
        : '上次同步 ${_timeLabel(lastSync)}';
    final cacheMessage = calendar.isStale
        ? '缓存可能已过期，重连后自动同步'
        : '缓存仍可查看，重连后自动同步';
    final syncMessage = calendar.isScanning
        ? calendar.hasSnapshot
              ? '正在核对相机内容… · $lastLabel'
              : '扫描中 · 已发现 ${calendar.totalCount} 个文件'
        : calendar.hasSnapshot && calendar.filters.first.count == 0
        ? '相机中没有文件 · $lastLabel'
        : '$lastLabel · ${calendar.totalCount} 个文件';
    final warning = calendar.error != null
        ? calendar.hasSnapshot
              ? '同步失败，仍显示上次完整结果'
              : '扫描中断，结果未完整'
        : calendar.persistenceError != null
        ? '本次结果未能缓存，下次连接时将重新核对'
        : _connected && calendar.isStale
        ? cacheMessage
        : null;
    return _surface(
      context,
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final name = Text(
                widget.cameraName ?? '相机',
                style: theme.textTheme.titleMedium?.copyWith(fontSize: 17),
              );
              final status = DecoratedBox(
                decoration: BoxDecoration(
                  color: palette.subtle,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 5,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_connected) ...[
                        Icon(Icons.circle, size: 10, color: palette.accent),
                        const SizedBox(width: 4),
                      ],
                      Text(
                        _connected ? '已连接' : '离线缓存',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: palette.accent,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
              );
              final textSize = MediaQuery.textScalerOf(context).scale(14);
              if (constraints.maxWidth < textSize * 12) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [name, const SizedBox(height: 4), status],
                );
              }
              return Row(
                children: [
                  Expanded(child: name),
                  const SizedBox(width: 8),
                  status,
                ],
              );
            },
          ),
          const SizedBox(height: 3),
          Semantics(
            liveRegion: true,
            child: Text(
              _connected ? syncMessage : cacheMessage,
              style: theme.textTheme.bodySmall,
            ),
          ),
          if (!_connected && lastSync != null)
            Text(lastLabel, style: theme.textTheme.bodySmall),
          if (warning != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(warning, style: theme.textTheme.bodySmall),
            ),
          if (_networkNotice case final notice?)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.wifi_off, size: 16, color: palette.dim),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(notice, style: theme.textTheme.bodySmall),
                  ),
                ],
              ),
            ),
          if (!_connected && (_reconnect.pending || _reconnect.exhausted))
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          _reconnect.exhausted
                              ? '自动重连失败'
                              : _reconnect.inFlight
                              ? '正在重新连接相机…'
                              : '正在自动重连相机…',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: palette.accent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: widget.onRetryReconnect,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(0, 34),
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(_reconnect.exhausted ? '重试连接' : '立即重试'),
                      ),
                    ],
                  ),
                  if (_reconnect.exhausted && _reconnect.error != null)
                    Text(
                      _reconnect.error!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: palette.danger,
                      ),
                    ),
                ],
              ),
            ),
          if (calendar.isScanning)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: LinearProgressIndicator(
                minHeight: 6,
                borderRadius: BorderRadius.all(Radius.circular(4)),
              ),
            ),
          if (_connected && calendar.error != null && !calendar.isScanning)
            TextButton(
              onPressed: () => unawaited(calendar.refresh()),
              child: const Text('重试'),
            ),
          if (!_connected && Navigator.of(context).canPop())
            TextButton(
              onPressed: () => Navigator.of(context).maybePop(),
              child: const Text('重新连接'),
            ),
        ],
      ),
    );
  }

  Widget _buildCalendar(
    BuildContext context,
    Map<String, int> counts, {
    required bool wide,
    double? availableHeight,
  }) {
    final theme = Theme.of(context);
    final palette = context.prototype;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final inlineCounts = wide && scale <= 1.25;
    final cellHeight = (inlineCounts ? 27.0 : 43.0) * (scale > 1 ? scale : 1);
    final today = DateTime.now();
    final todayKey = _dateKey(today);
    final latestKey = counts.keys
        .where((key) => key != 'unknown')
        .fold<String?>(
          null,
          (latest, key) =>
              latest == null || key.compareTo(latest) > 0 ? key : latest,
        );
    final focus = _focusedDate ?? latestKey;
    int weeksIn(DateTime month) =>
        (month.weekday -
            DateTime.monday +
            DateUtils.getDaysInMonth(month.year, month.month) +
            6) ~/
        7;
    final weeks = weeksIn(_month);
    final weekdayHeight = (wide ? 18.0 : 31.0) * math.max(1.0, scale);
    final gridHeight = weeks * (cellHeight + 4);
    final pager = LayoutBuilder(
      builder: (context, constraints) =>
          NotificationListener<ScrollStartNotification>(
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
                final height = availableHeight == null
                    ? cellHeight
                    : constraints.maxHeight / weeksIn(month) - 4;
                return OverflowBox(
                  alignment: Alignment.topCenter,
                  minHeight: 0,
                  maxHeight: 6 * (height + 4),
                  child: GalleryMonthGrid(
                    month: month,
                    counts: counts,
                    cellHeight: height,
                    inlineCounts: inlineCounts,
                    focusedDate: focus,
                    today: todayKey,
                    onSelectDate: (date) {
                      setState(() => _focusedDate = date);
                      _openFiles(date);
                    },
                  ),
                );
              },
            ),
          ),
    );
    final surface = _surface(
      context,
      padding: wide
          ? const EdgeInsets.fromLTRB(8, 2, 8, 6)
          : const EdgeInsets.fromLTRB(10, 7, 10, 15),
      child: Column(
        children: [
          Row(
            children: [
              _monthArrow(context, delta: -1, wide: wide),
              Expanded(
                child: Tooltip(
                  message: '选择年份',
                  child: TextButton(
                    onPressed: _chooseYear,
                    style: TextButton.styleFrom(
                      minimumSize: Size(0, wide ? 33 : 44),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: palette.accent,
                    ),
                    child: Text(
                      '${_month.year} 年 ${_month.month} 月',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ),
              _monthArrow(context, delta: 1, wide: wide),
            ],
          ),
          SizedBox(
            height: weekdayHeight,
            child: Row(
              children: [
                for (final day in '一二三四五六日'.split(''))
                  Expanded(
                    child: Center(
                      child: Text(day, style: theme.textTheme.bodySmall),
                    ),
                  ),
              ],
            ),
          ),
          if (availableHeight != null)
            Expanded(child: pager)
          else
            SizedBox(height: gridHeight, child: pager),
        ],
      ),
    );
    if (availableHeight == null) return surface;
    return SizedBox(
      height: math.max(
        availableHeight,
        gridHeight + weekdayHeight + 56 * math.max(1.0, scale),
      ),
      child: surface,
    );
  }

  Widget _monthArrow(
    BuildContext context, {
    required int delta,
    required bool wide,
  }) {
    final previous = delta < 0;
    return IconButton(
      tooltip: previous ? '上个月' : '下个月',
      onPressed: previous
          ? (_page == 0 ? null : () => _turnMonth(delta))
          : (_page == _monthCount - 1 ? null : () => _turnMonth(delta)),
      style: IconButton.styleFrom(
        minimumSize: Size(36, wide ? 33 : 44),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      icon: RotatedBox(
        quarterTurns: previous ? 0 : 2,
        child: const PrototypeIcon('back'),
      ),
    );
  }

  Widget _buildDateShortcuts(
    BuildContext context,
    Map<String, int> counts,
    GalleryPreferences preferences,
  ) {
    final unknown = counts['unknown'] ?? 0;
    final format = calendar.activeFormat;
    return _surface(
      context,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(
        children: [
          _shortcut(
            context,
            icon: 'gallery',
            label: '全部文件',
            detail:
                '共 ${calendar.totalCount} 个文件 · ${format == null ? '全部' : cameraFormatLabel(format)}格式',
            onTap: () => _openFiles(null),
          ),
          if (unknown > 0) ...[
            Divider(height: 1, color: context.prototype.line),
            _shortcut(
              context,
              icon: 'calendar',
              label: '未知日期',
              detail: '$unknown 个文件',
              onTap: () => _openFiles('unknown'),
            ),
          ],
          Divider(height: 1, color: context.prototype.line),
          _shortcut(
            context,
            icon: 'options',
            label: '筛选与显示',
            detail: preferences.mergeRawJpeg ? '合并同名照片' : '独立显示文件',
            onTap: () => _showDisplaySettings(context, preferences),
          ),
        ],
      ),
    );
  }

  Widget _shortcut(
    BuildContext context, {
    required String icon,
    required String label,
    required String detail,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final palette = context.prototype;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 63),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 9),
          child: Row(
            children: [
              PrototypeIcon(
                icon,
                size: icon == 'gallery' ? 16 : 23,
                color: palette.accent,
              ),
              SizedBox(width: icon == 'gallery' ? 18 : 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(detail, style: theme.textTheme.bodySmall),
                  ],
                ),
              ),
              RotatedBox(
                quarterTurns: 2,
                child: PrototypeIcon('back', size: 17, color: palette.accent),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _surface(
    BuildContext context, {
    required EdgeInsets padding,
    required Widget child,
  }) => Material(
    color: context.prototype.surface,
    borderRadius: BorderRadius.circular(17),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: padding, child: child),
  );

  String _dateKey(DateTime date) => DateTime.utc(
    date.year,
    date.month,
    date.day,
  ).toIso8601String().substring(0, 10);

  String _timeLabel(DateTime value) {
    final local = value.toLocal();
    final now = DateTime.now();
    final time =
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    return _dateKey(local) == _dateKey(now)
        ? time
        : '${local.month}月${local.day}日 $time';
  }
}
