import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../data/local/gallery_preferences.dart';
import '../../data/local/thumbnail_disk_cache.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/ports/import_destination.dart';
import '../../domain/ports/camera_adapter.dart';
import '../../domain/ports/raw_preview_source.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/models/transfer_job.dart';
import 'camera_file_tile.dart';
import 'camera_calendar_controller.dart';
import 'format_filter_row.dart';
import 'gallery_controller.dart';
import 'gallery_date_controls.dart';
import 'gallery_feed.dart';
import 'gallery_import_dialog.dart';
import 'gallery_selection.dart';
import 'gallery_selection_bar.dart';
import 'photo_preview_gestures.dart';
import 'photo_preview_screen.dart';
import 'preview_import_result.dart';
import 'preview_service.dart';
import 'thumbnail_repository.dart';

class GalleryScreen extends StatefulWidget {
  const GalleryScreen({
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
    this.initialFiles,
    this.autoLoad = true,
    this.initialDate,
    this.initialFormat,
    this.selection,
    this.calendar,
    this.title,
    super.key,
  });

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
  final List<CameraFile>? initialFiles;
  final bool autoLoad;

  /// The date group to reveal first. Null opens the beginning of the feed.
  final String? initialDate;
  final CameraFileFormat? initialFormat;
  final GallerySelection? selection;
  final CameraCalendarController? calendar;
  final String? title;
  final VoidCallback? onOpenQueue;
  final Listenable? activity;
  final bool Function()? isTransferring;
  final bool Function()? isConnected;
  final int Function()? connectionEpoch;

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  late GalleryController _controller;
  late ThumbnailRepository _thumbnails;
  final _scroll = ScrollController();
  bool _viewportScheduled = false;
  bool _previewOpen = false;
  GalleryFeed? _feed;
  Timer? _idle;
  double _lastOffset = 0;
  bool _forward = true;
  bool _prefetch = false;
  String? _focusFileId;
  String? _anchorFileId;
  bool _restoringPosition = false;
  int _feedGeneration = 0;
  late PreviewService _previews;
  bool _resetThumbnailsAfterPreview = false;
  bool _importing = false;
  late int _epoch;
  late bool _connected;
  late int _calendarRevision;
  Object? _calendarSession;
  final _pendingRemoved = <String>{};

  @override
  void initState() {
    super.initState();
    _controller = GalleryController(
      adapter: widget.adapter,
      cameraId: widget.cameraId,
      preferences: widget.preferences,
      selection: widget.selection,
      initialFiles: widget.initialFiles,
      autoLoad: widget.autoLoad,
      usePreferencesDate: widget.calendar == null,
      initialFormat: widget.initialFormat,
    );
    _thumbnails = _newThumbnails();
    _previews = _newPreviews();
    _epoch = widget.connectionEpoch?.call() ?? 0;
    _connected = widget.isConnected?.call() ?? widget.cameraName != null;
    widget.activity?.addListener(_activityChanged);
    widget.calendar?.addListener(_calendarChanged);
    _calendarRevision = widget.calendar?.snapshotRevision ?? 0;
    _calendarSession = widget.calendar?.session;
    _controller.addListener(_scheduleViewport);
    _scroll.addListener(_scrollChanged);
  }

  @override
  void didUpdateWidget(covariant GalleryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activity != widget.activity) {
      oldWidget.activity?.removeListener(_activityChanged);
      widget.activity?.addListener(_activityChanged);
    }
    if (oldWidget.calendar != widget.calendar) {
      oldWidget.calendar?.removeListener(_calendarChanged);
      widget.calendar?.addListener(_calendarChanged);
      _calendarRevision = widget.calendar?.snapshotRevision ?? 0;
      _calendarSession = widget.calendar?.session;
      _pendingRemoved.clear();
    }
    if (oldWidget.adapter != widget.adapter ||
        oldWidget.cameraId != widget.cameraId ||
        oldWidget.selection != widget.selection) {
      _controller.removeListener(_scheduleViewport);
      _controller.dispose();
      _previews.dispose();
      _thumbnails.dispose();
      _controller = GalleryController(
        adapter: widget.adapter,
        cameraId: widget.cameraId,
        preferences: widget.preferences,
        selection: widget.selection,
        initialFiles: widget.initialFiles,
        autoLoad: widget.autoLoad,
        usePreferencesDate: widget.calendar == null,
        initialFormat: widget.initialFormat,
      )..addListener(_scheduleViewport);
      _thumbnails = _newThumbnails();
      _previews = _newPreviews();
      _feed = null;
      _focusFileId = null;
      _anchorFileId = null;
      _epoch = widget.connectionEpoch?.call() ?? 0;
      if (_scroll.hasClients) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
        });
      }
    }
    _connected = widget.isConnected?.call() ?? widget.cameraName != null;
  }

  @override
  void dispose() {
    widget.activity?.removeListener(_activityChanged);
    widget.calendar?.removeListener(_calendarChanged);
    _scroll.dispose();
    _idle?.cancel();
    _previews.dispose();
    _thumbnails.dispose();
    _controller.removeListener(_scheduleViewport);
    _controller.dispose();
    super.dispose();
  }

  ThumbnailRepository _newThumbnails() => ThumbnailRepository(
    adapter: widget.adapter,
    namespace:
        widget.cacheNamespace ??
        'gallery:${DateTime.now().microsecondsSinceEpoch}',
    diskCache: widget.cacheNamespace == null ? null : widget.diskCache,
    onFileMissing: _fileMissing,
  )..setImportActive(widget.isTransferring?.call() ?? false);

  PreviewService _newPreviews() => PreviewService(
    thumbnails: _thumbnails,
    pairedRawFor: _controller.pairedRawFor,
    cameraId: widget.cameraId,
    jobs: widget.importedJobs,
    readImported: widget.readImportedPhoto,
    rawPreviews: widget.adapter is RawPreviewSource
        ? widget.adapter as RawPreviewSource
        : null,
  );

  void _activityChanged() {
    if (!mounted) return;
    _thumbnails.setImportActive(widget.isTransferring?.call() ?? false);
    final epoch = widget.connectionEpoch?.call() ?? 0;
    final connected = widget.isConnected?.call() ?? widget.cameraName != null;
    if (epoch != _epoch || connected != _connected) {
      _epoch = epoch;
      setState(() => _connected = connected);
      if (widget.isConnected?.call() == false) {
        _controller.interruptScan();
      } else {
        if (_previewOpen) {
          _resetThumbnailsAfterPreview = true;
        } else {
          _resetThumbnails();
        }
        if (widget.autoLoad) _controller.loadFiles();
      }
    }
  }

  void _fileMissing(CameraFile file) {
    final calendar = widget.calendar;
    if (calendar != null) {
      unawaited(calendar.removeFile(file.id, sourceVersion: file.thumbnailKey));
      return;
    }
    _controller.removeFile(file.id, sourceVersion: file.thumbnailKey);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('相机上已删除：${file.name}')));
  }

  void _calendarChanged() {
    final calendar = widget.calendar;
    if (!mounted || calendar == null) return;
    final session = calendar.session;
    if (session != _calendarSession) {
      _calendarSession = session;
      _calendarRevision = calendar.snapshotRevision;
      _pendingRemoved.clear();
      _controller.replaceFiles(calendar.files, complete: true);
      _feed = null;
      _focusFileId = null;
      _anchorFileId = null;
      _prefetch = false;
      _idle?.cancel();
      _idle = null;
      if (_scroll.hasClients) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
        });
      }
      return;
    }
    final revision = calendar.snapshotRevision;
    if (revision != _calendarRevision) {
      final galleryPaginationActive =
          _controller.isLoading ||
          _controller.isLoadingMore ||
          _controller.hasMore;
      if (!calendar.hasSnapshot && galleryPaginationActive) return;
      _calendarRevision = revision;
      final currentIds = {for (final file in calendar.files) file.id};
      _pendingRemoved.removeAll(currentIds);
      final removed = _controller.mergeFiles(
        calendar.files,
        complete: calendar.hasSnapshot,
      );
      _pendingRemoved.addAll(removed);
    }
    if (!calendar.hasSnapshot ||
        calendar.isScanning ||
        _pendingRemoved.isEmpty) {
      return;
    }
    final count = _pendingRemoved.length;
    _pendingRemoved.clear();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('相机上已删除 $count 个文件，图库已更新')));
  }

  void _resetThumbnails() {
    _previews.dispose();
    _thumbnails.dispose();
    _thumbnails = _newThumbnails();
    _previews = _newPreviews();
  }

  void _scrollChanged() {
    if (!_scroll.hasClients) return;
    if (_scroll.offset != _lastOffset) {
      _forward = _scroll.offset > _lastOffset;
      _lastOffset = _scroll.offset;
      _prefetch = false;
      _idle?.cancel();
      _idle = null;
      _captureAnchor();
    }
    _scheduleViewport();
  }

  void _captureAnchor() {
    if (_restoringPosition) return;
    final feed = _feed;
    if (feed == null || feed.isEmpty || !_scroll.hasClients) return;
    if (!_scroll.position.hasContentDimensions) return;
    final row = feed.rowAt(_scroll.offset);
    final current = _anchorFileId;
    if (current != null && feed.rowFor(current) == row) return;
    _anchorFileId = feed.entries[feed.rows[row].start].members.first.id;
  }

  Future<void> _clearThumbnailCache() async {
    _previews.clear();
    await _thumbnails.clearCache();
    PaintingBinding.instance.imageCache.clear();
    _scheduleViewport();
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _importSelected() => _importFiles(_controller.selectedFiles);

  Future<void> _importFiles(List<CameraFile> files) async {
    final action = widget.onImport;
    if (action == null || !_isConnected()) {
      _showImportNotice();
      return;
    }
    if (_importing || files.isEmpty) return;
    final selection = _controller.selection;
    final session = _calendarSession;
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
            session == _calendarSession &&
            selection == _controller.selection &&
            files.every(selection.stillSelected),
      );
      await action(confirmation.pendingFiles, confirmation.target);
      if (!mounted || session != _calendarSession) return;
      selection.removeImported(files);
      widget.onOpenQueue?.call();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('加入队列失败，选择已保留：$error')));
      }
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  void _scheduleViewport() {
    if (_viewportScheduled || !mounted) return;
    _viewportScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewportScheduled = false;
      if (!mounted || _previewOpen || _restoringPosition) return;
      final feed = _feed;
      if (feed == null || !_scroll.hasClients || feed.rows.isEmpty) {
        _thumbnails.setViewport(visible: const []);
        return;
      }
      final position = _scroll.position;
      if (!position.hasContentDimensions) return;
      _captureAnchor();
      final top = position.pixels;
      final bottom = top + position.viewportDimension;
      final first = feed.rowAt(top);
      var limit = first;
      while (limit < feed.limit && feed.imageTop(limit) < bottom) {
        limit++;
      }
      final start = feed.rows[first].start;
      final end = limit == first ? start : feed.rows[limit - 1].end;
      _thumbnails.setViewport(
        visible: [
          for (var index = start; index < end; index++)
            feed.entries[index].representative,
        ],
        prefetch: [
          if (_prefetch)
            for (final index in feed.adjacent(first, limit, forward: _forward))
              feed.entries[index].representative,
        ],
      );
      if (!_prefetch) {
        _idle ??= Timer(const Duration(milliseconds: 550), () {
          _idle = null;
          if (!mounted || _previewOpen) return;
          _prefetch = true;
          _scheduleViewport();
          WidgetsBinding.instance.ensureVisualUpdate();
        });
      }
      final before =
          position.extentBefore < position.viewportDimension &&
          feed.expand(before: true);
      final after =
          position.extentAfter < position.viewportDimension &&
          feed.expand(before: false);
      if (before || after) setState(() {});
    });
  }

  bool _hasVisibleThumbnail(CameraFile file) {
    final feed = _feed;
    final row = feed?.rowFor(file.id);
    if (feed == null || row == null || !_scroll.hasClients) return false;
    final position = _scroll.position;
    if (!position.hasContentDimensions) return false;
    final top = feed.imageTop(row);
    return top < position.pixels + position.viewportDimension &&
        top + feed.tileHeight > position.pixels &&
        _thumbnails.stateFor(file).bytes != null;
  }

  Future<void> _openPreview(GalleryEntry entry) async {
    _previewOpen = true;
    _idle?.cancel();
    _idle = null;
    _prefetch = false;
    CameraFile? current;
    _thumbnails.setViewport(visible: const []);
    await Navigator.of(context).push<void>(
      photoPreviewRoute(
        context: context,
        builder: (_) => PhotoPreviewScreen(
          entry: entry,
          controller: _controller,
          thumbnails: _thumbnails,
          previews: _previews,
          hasVisibleThumbnail: _hasVisibleThumbnail,
          importedJobs: widget.importedJobs,
          activity: widget.activity,
          onCurrentChanged: (file) => current = file,
          isDemo: !_isConnected() || widget.cameraName == null,
          onImport: widget.onImportForView,
          onRetryDownload: widget.onRetryDownload,
          isConnected: _isConnected,
          readSavedPhoto: widget.onReadSavedPhoto,
        ),
      ),
    );
    if (!mounted) return;
    _previewOpen = false;
    if (current != null &&
        !entry.members.any((file) => file.id == current!.id)) {
      setState(() => _focusFileId = current!.id);
    }
    if (_resetThumbnailsAfterPreview) {
      _resetThumbnailsAfterPreview = false;
      setState(_resetThumbnails);
    }
    _scheduleViewport();
    // A post-frame callback alone doesn't schedule a frame after pop settles.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _showImportNotice() {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('未连接相机，无法导入原片。'),
          duration: Duration(seconds: 3),
        ),
      );
  }

  bool _isConnected() =>
      widget.isConnected?.call() ?? widget.cameraName != null;

  GalleryFeed _syncFeed(double width, double viewportHeight) {
    final entries = _controller.visibleEntries;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final columns = (width / (scale > 1.4 ? 320 : 220)).floor().clamp(
      width < 360 || scale > 1.4 ? 1 : 2,
      6,
    );
    final tileWidth = (width - 40 - (columns - 1) * GalleryFeed.gap) / columns;
    final height = tileWidth * .75 + 142 * scale;
    final old = _feed;
    final focus = _focusFileId;
    if (old != null &&
        identical(old.entries, entries) &&
        old.columns == columns &&
        old.tileHeight == height &&
        old.pageSize == _controller.pageSize &&
        focus == null) {
      return old;
    }
    if (old != null) _captureAnchor();
    _focusFileId = null;
    final offset = _scroll.hasClients ? _scroll.offset : 0.0;
    final sameLayout =
        old != null &&
        identical(old.entries, entries) &&
        old.columns == columns &&
        old.tileHeight == height &&
        old.pageSize == _controller.pageSize;
    if (sameLayout && focus != null) {
      final row = old.rowFor(focus);
      if (row != null && row >= old.first && row < old.limit) {
        _anchorFileId = focus;
        _scheduleJump(old, old.imageTop(row), offset);
        return old;
      }
    }
    final feed = GalleryFeed(
      entries: entries,
      columns: columns,
      tileHeight: height,
      headerHeight: 28 + 24 * scale,
      pageSize: _controller.pageSize,
      date: widget.initialDate,
      fileId: focus,
    );
    _feed = feed;
    _feedGeneration++;
    if (focus != null && feed.rowFor(focus) != null) {
      _anchorFileId = focus;
    }
    final restore =
        old != null &&
        (widget.calendar != null || offset != 0) &&
        (focus == null || feed.rowFor(focus) == null);
    final target = restore
        ? feed.restorePosition(
            old,
            offset,
            fileId: _anchorFileId,
            viewportHeight: viewportHeight,
          )
        : 0.0;
    _scheduleJump(feed, target, offset);
    return feed;
  }

  void _scheduleJump(GalleryFeed feed, double target, double offset) {
    _restoringPosition = target != offset && !feed.isEmpty;
    if (!_restoringPosition) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(feed, _feed)) return;
      _restoringPosition = false;
      if (!_scroll.hasClients) return;
      final position = _scroll.position;
      _scroll.jumpTo(
        target.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
      _scheduleViewport();
      WidgetsBinding.instance.ensureVisualUpdate();
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_controller, widget.calendar]),
      builder: (context, _) {
        final calendar = widget.calendar;
        return Scaffold(
          appBar: AppBar(
            title: Text(widget.title ?? '相机图库'),
            actions: [
              if (widget.onOpenQueue != null)
                IconButton(
                  tooltip: '导入队列',
                  onPressed: widget.onOpenQueue,
                  icon: const Icon(Icons.download_outlined),
                ),
              GalleryOverflowMenu(
                controller: _controller,
                allowReload: calendar == null,
                isDemo: widget.cameraName == null,
                onClearCache: _clearThumbnailCache,
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final feed = _syncFeed(
                  constraints.maxWidth,
                  constraints.maxHeight,
                );
                _scheduleViewport();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PreviewNotice(
                      cameraName: widget.cameraName,
                      connected: _connected,
                    ),
                    if (calendar == null)
                      GalleryDateControls(controller: _controller),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 6, 20, 4),
                      child: Wrap(
                        spacing: 16,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            '${feed.entries.length} 项 · ${_controller.hasMore ? '已载入 ' : ''}${_controller.visibleFiles.length} 个文件',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          Text(
                            '${GalleryFormatFilter(format: _controller.activeFormat, count: 0).label} · ${_controller.mergeRawJpeg ? '合并显示' : '独立显示'}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    if (calendar == null)
                      _FeedStatus(
                        status: _controller.scanStatus,
                        showRetry:
                            _controller.loadError != null ||
                            _controller.loadMoreError != null,
                        retryEnabled: widget.isConnected?.call() != false,
                        onRetry: _controller.hasMore
                            ? _controller.loadMoreFiles
                            : _controller.loadFiles,
                      )
                    else if (calendar.isScanning || calendar.error != null)
                      _FeedStatus(
                        status: calendar.isScanning
                            ? calendar.hasSnapshot
                                  ? '正在核对相机内容'
                                  : '扫描中，结果未完整'
                            : '同步失败，已保留现有内容',
                        showRetry: !calendar.isScanning,
                        retryEnabled: _connected,
                        onRetry: calendar.refresh,
                      ),
                    if (_controller.persistenceError != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        child: TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          onPressed: _controller.preferences.retry,
                          child: const Text('本机设置读取或保存失败，点击重试'),
                        ),
                      ),
                    Expanded(
                      child: _controller.isLoading && feed.isEmpty
                          ? const Center(child: CircularProgressIndicator())
                          : _controller.loadError != null && feed.isEmpty
                          ? _GalleryMessage(
                              icon: Icons.error_outline,
                              title: '相机文件载入失败',
                              detail:
                                  '请检查相机连接后，从更多菜单重新载入。${_controller.loadError ?? ''}',
                            )
                          : feed.isEmpty
                          ? _GalleryMessage(
                              icon: Icons.photo_library_outlined,
                              title: _controller.activeFormat != null
                                  ? '没有此格式的文件'
                                  : _controller.hasMore
                                  ? '已扫描结果中暂无文件'
                                  : '相机中没有文件',
                              detail: _controller.loadMoreError != null
                                  ? '扫描暂停，点击重试继续。'
                                  : _controller.hasMore
                                  ? '正在继续扫描相机文件信息。'
                                  : _controller.activeFormat != null
                                  ? '切换其他格式以查看文件。'
                                  : '请检查相机内容后重新载入。',
                            )
                          : _buildFeed(feed),
                    ),
                  ],
                );
              },
            ),
          ),
          bottomNavigationBar: GallerySelectionBar(
            selectedCount: _controller.selectedCount,
            isDemo: widget.onImport == null,
            canImport: _connected,
            onClear: _controller.clearSelection,
            onImport: _importSelected,
          ),
        );
      },
    );
  }

  Widget _buildFeed(GalleryFeed feed) {
    final complete =
        widget.calendar?.hasSnapshot == true &&
        widget.calendar?.isScanning == false;
    final centerKey = ValueKey<String>('gallery-center-$_feedGeneration');
    final beforeKey = ValueKey<String>('gallery-before-$_feedGeneration');
    return CustomScrollView(
      controller: _scroll,
      center: centerKey,
      slivers: [
        if (feed.first == 0 && complete)
          const SliverToBoxAdapter(child: _FeedBoundary(label: '已到顶部')),
        SliverList.builder(
          key: beforeKey,
          itemCount: feed.center - feed.first,
          itemBuilder: (_, index) => _buildRow(feed, feed.center - index - 1),
        ),
        SliverList.builder(
          key: centerKey,
          itemCount: feed.limit - feed.center,
          itemBuilder: (_, index) => _buildRow(feed, feed.center + index),
        ),
        if (feed.limit == feed.rows.length && complete)
          const SliverToBoxAdapter(child: _FeedBoundary(label: '已到底部')),
      ],
    );
  }

  Widget _buildRow(GalleryFeed feed, int index) {
    final row = feed.rows[index];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (row.dayCount > 0 && feed.headerHeight > 0)
          SizedBox(
            height: feed.headerHeight,
            child: _DateGroupHeader(
              date: row.date,
              count: row.dayCount,
              format: _controller.activeFormat,
              allSelected: _controller.allSelectedForDate(row.date),
              onToggleSelection: () =>
                  _controller.toggleDateSelection(row.date),
            ),
          ),
        SizedBox(
          height: feed.tileHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var column = 0; column < feed.columns; column++) ...[
                  if (column > 0) const SizedBox(width: GalleryFeed.gap),
                  Expanded(
                    child: row.start + column < row.end
                        ? _tile(feed.entries[row.start + column])
                        : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: GalleryFeed.gap),
      ],
    );
  }

  Widget _tile(GalleryEntry entry) => CameraFileTile(
    entry: entry,
    selection: _controller.selectionFor(entry),
    thumbnails: _thumbnails,
    onVisibleFrame: (file) {
      if (_thumbnails.isVisible(file)) _controller.recordVisibleImage(file);
    },
    onTap: () => _openPreview(entry),
    onToggleSelection: () => _controller.toggleEntrySelection(entry),
  );
}

class _PreviewNotice extends StatelessWidget {
  const _PreviewNotice({this.cameraName, this.connected = false});
  final String? cameraName;
  final bool connected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final largeText = MediaQuery.textScalerOf(context).scale(16) >= 20;
          final title = Text(
            cameraName ?? '相机图库',
            style: Theme.of(context).textTheme.titleMedium,
          );
          final state = Text(
            cameraName == null
                ? '未连接 · 不会传输'
                : connected
                ? '已连接 · 按需预览'
                : '连接中断 · 缓存仍可查看',
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          );

          if (constraints.maxWidth < 300 || largeText) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [title, const SizedBox(height: 4), state],
            );
          }

          return Row(children: [title, const Spacer(), state]);
        },
      ),
    );
  }
}

class _FeedStatus extends StatelessWidget {
  const _FeedStatus({
    required this.status,
    required this.showRetry,
    required this.retryEnabled,
    required this.onRetry,
  });

  final String status;
  final bool showRetry;
  final bool retryEnabled;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 12, 2),
      child: Row(
        children: [
          Expanded(
            child: Text(status, style: Theme.of(context).textTheme.bodySmall),
          ),
          if (showRetry)
            TextButton(
              onPressed: retryEnabled ? onRetry : null,
              child: const Text('重试'),
            ),
        ],
      ),
    );
  }
}

class _DateGroupHeader extends StatelessWidget {
  const _DateGroupHeader({
    required this.date,
    required this.count,
    required this.format,
    required this.allSelected,
    required this.onToggleSelection,
  });

  final String date;
  final int count;
  final CameraFileFormat? format;
  final bool allSelected;
  final VoidCallback onToggleSelection;

  @override
  Widget build(BuildContext context) {
    final parsed = DateTime.tryParse(date);
    final label = parsed == null
        ? '未知日期'
        : '${parsed.year}年${parsed.month}月${parsed.day}日';
    const weekdays = ['一', '二', '三', '四', '五', '六', '日'];
    final weekday = parsed == null ? null : '周${weekdays[parsed.weekday - 1]}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 2, 12, 2),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: label),
                  if (weekday != null)
                    TextSpan(
                      text: ' · $weekday',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
              style: Theme.of(context).textTheme.titleMedium,
              overflow: TextOverflow.ellipsis,
              maxLines: 1,
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            flex: 2,
            child: Text(
              '${format == null ? '全部格式' : cameraFormatLabel(format!)} · $count 个文件',
              style: Theme.of(context).textTheme.bodySmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 4),
          TextButton(
            key: ValueKey('select-day-$date'),
            onPressed: onToggleSelection,
            style: TextButton.styleFrom(
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              tapTargetSize: MaterialTapTargetSize.padded,
            ),
            child: Text(allSelected ? '取消全选' : '全选'),
          ),
        ],
      ),
    );
  }
}

class _FeedBoundary extends StatelessWidget {
  const _FeedBoundary({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
      child: Center(
        child: Text(
          label,
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

class _GalleryMessage extends StatelessWidget {
  const _GalleryMessage({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32, color: scheme.onSurfaceVariant),
            const SizedBox(height: 14),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(detail, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}
