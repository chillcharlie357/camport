import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../../app/app_theme.dart';
import '../../data/local/shared_storage.dart';
import '../../data/local/gallery_preferences.dart';
import '../../data/local/thumbnail_disk_cache.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/ports/import_destination.dart';
import '../../domain/ports/camera_adapter.dart';
import '../../domain/ports/raw_preview_source.dart';
import '../../domain/models/gallery_entry.dart';
import 'camera_file_tile.dart';
import 'format_filter_row.dart';
import 'gallery_controller.dart';
import 'gallery_date_controls.dart';
import 'photo_preview_screen.dart';
import 'preview_import_result.dart';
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
    this.onReadSavedPhoto,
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
  final Future<Uint8List> Function(String path)? onReadSavedPhoto;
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
  final _gridKey = GlobalKey();
  bool _viewportScheduled = false;
  bool _previewOpen = false;
  List<GalleryEntry> _renderedEntries = const [];
  bool _resetThumbnailsAfterPreview = false;
  bool _importing = false;
  late int _epoch;
  late bool _connected;

  @override
  void initState() {
    super.initState();
    _controller = GalleryController(
      adapter: widget.adapter,
      cameraId: widget.cameraId,
      preferences: widget.preferences,
    );
    _thumbnails = _newThumbnails();
    _epoch = widget.connectionEpoch?.call() ?? 0;
    _connected = widget.isConnected?.call() ?? widget.cameraName != null;
    widget.activity?.addListener(_activityChanged);
    _controller.addListener(_scheduleViewport);
    _scroll.addListener(_scheduleViewport);
  }

  @override
  void didUpdateWidget(covariant GalleryScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activity != widget.activity) {
      oldWidget.activity?.removeListener(_activityChanged);
      widget.activity?.addListener(_activityChanged);
    }
    if (oldWidget.adapter != widget.adapter ||
        oldWidget.cameraId != widget.cameraId) {
      _controller.removeListener(_scheduleViewport);
      _controller.dispose();
      _thumbnails.dispose();
      _controller = GalleryController(
        adapter: widget.adapter,
        cameraId: widget.cameraId,
        preferences: widget.preferences,
      )..addListener(_scheduleViewport);
      _thumbnails = _newThumbnails();
      _renderedEntries = const [];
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
    _scroll.dispose();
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
  )..setImportActive(widget.isTransferring?.call() ?? false);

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
        _controller.loadFiles();
      }
    }
  }

  void _resetThumbnails() {
    _thumbnails.dispose();
    _thumbnails = _newThumbnails();
  }

  Future<void> _clearThumbnailCache() async {
    await _thumbnails.clearCache();
    PaintingBinding.instance.imageCache.clear();
    _scheduleViewport();
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _importSelected() => _importFiles(_controller.selectedFiles);

  Future<void> _importFiles(List<CameraFile> files) async {
    final action = widget.onImport;
    if (action == null) {
      _showImportNotice();
      return;
    }
    if (_importing || files.isEmpty) return;
    setState(() => _importing = true);
    final counts = <CameraFileFormat, int>{};
    for (final file in files) {
      counts.update(file.format, (value) => value + 1, ifAbsent: () => 1);
    }
    try {
      final choice = await showDialog<_ImportChoice>(
        context: context,
        builder: (dialogContext) => _ImportDialog(
          files: files,
          counts: counts,
          hasSharedStorage: widget.hasSharedStorage,
        ),
      );
      if (!mounted || choice == null) return;
      final target = widget.resolveDestination?.call(choice.kind);
      if (target == null) {
        throw StateError('缺少保存目标，无法导入');
      }
      await action(files, target);
      if (!mounted) return;
      if (files.length == _controller.selectedCount &&
          files.every(_controller.isSelected)) {
        _controller.clearSelection();
      }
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
      if (!mounted || _previewOpen) return;
      final render = _gridKey.currentContext?.findRenderObject();
      if (_controller.isLoading ||
          render is! RenderSliverGrid ||
          !render.attached ||
          render.geometry?.visible != true) {
        _thumbnails.setViewport(visible: const []);
        return;
      }
      final entries = _renderedEntries;
      final layout = render.gridDelegate.getLayout(render.constraints);
      // Use paint extent, not cache extent: Flutter builds offscreen tiles too.
      final start = layout
          .getMinChildIndexForScrollOffset(
            render.constraints.scrollOffset + render.constraints.overlap,
          )
          .clamp(0, entries.length);
      final end =
          (layout.getMaxChildIndexForScrollOffset(
                    render.constraints.scrollOffset +
                        render.geometry!.paintExtent,
                  ) +
                  1)
              .clamp(start, entries.length);
      // A partially visible row at both edges can already fill the
      // extra row budget. Always keep the visible items.
      final delegate =
          render.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      final columns = delegate.crossAxisCount;
      final stride = delegate.mainAxisExtent! + delegate.mainAxisSpacing;
      final rows = (render.constraints.viewportMainAxisExtent / stride).ceil();
      final prefetchEnd = _controller.hasMore || end - start > rows * columns
          ? end
          : (end + columns).clamp(end, entries.length);
      _thumbnails.setViewport(
        visible: entries
            .sublist(start, end)
            .map((e) => e.representative)
            .toList(),
        prefetch: entries
            .sublist(end, prefetchEnd)
            .map((e) => e.representative)
            .toList(),
      );
    });
  }

  Future<void> _openPreview(GalleryEntry entry) async {
    _previewOpen = true;
    _thumbnails.setViewport(visible: const []);
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => PhotoPreviewScreen(
          entry: entry,
          controller: _controller,
          thumbnails: _thumbnails,
          rawPreviews: widget.adapter is RawPreviewSource
              ? widget.adapter as RawPreviewSource
              : null,
          isDemo: widget.cameraName == null,
          onImport: widget.onImportForView,
          readSavedPhoto: widget.onReadSavedPhoto,
        ),
      ),
    );
    if (!mounted) return;
    _previewOpen = false;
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

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        // Filtering/grouping runs when gallery data changes, not on every pixel
        // of scrolling. The viewport uses the same snapshot as the grid.
        _renderedEntries = _controller.visibleEntries;
        _scheduleViewport();
        return Scaffold(
          appBar: AppBar(
            title: const Text('相机图库'),
            actions: [
              if (widget.onOpenQueue != null)
                IconButton(
                  tooltip: '导入队列',
                  onPressed: widget.onOpenQueue,
                  icon: const Icon(Icons.download_outlined),
                ),
              GalleryOverflowMenu(
                controller: _controller,
                allowReload: true,
                isDemo: widget.cameraName == null,
                onClearCache: _clearThumbnailCache,
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: LayoutBuilder(
              builder: (context, constraints) {
                return CustomScrollView(
                  controller: _scroll,
                  slivers: [
                    SliverToBoxAdapter(
                      child: _PreviewNotice(
                        cameraName: widget.cameraName,
                        connected: _connected,
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: GalleryDateControls(controller: _controller),
                    ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                        child: Wrap(
                          spacing: 16,
                          runSpacing: 8,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '文件',
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            Text(
                              '${_renderedEntries.length} 项 · ${_controller.hasMore ? '已载入 ' : ''}${_controller.visibleFiles.length} 个文件',
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                            Text(
                              '${GalleryFormatFilter(format: _controller.activeFormat, count: 0).label} · ${_controller.mergeRawJpeg ? '合并显示' : '独立显示'}',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                    PinnedHeaderSliver(
                        child: Material(
                          color: AppTheme.canvas,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 4,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    _controller.scanStatus,
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                ),
                                if (_controller.loadError != null ||
                                    _controller.loadMoreError != null)
                                  TextButton(
                                    onPressed: widget.isConnected?.call() == false
                                        ? null
                                        : _controller.hasMore
                                        ? _controller.loadMoreFiles
                                        : _controller.loadFiles,
                                    child: const Text('重试'),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (_controller.persistenceError != null)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: TextButton(
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 48),
                            ),
                            onPressed: _controller.preferences.retry,
                            child: const Text('本机设置读取或保存失败，点击重试'),
                          ),
                        ),
                      ),
                    if (_controller.isLoading)
                      const SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (_controller.loadError != null)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _GalleryMessage(
                          icon: Icons.error_outline,
                          title: widget.cameraName == null
                              ? '相机文件载入失败'
                              : '相机文件载入失败',
                          detail: widget.cameraName == null
                              ? '请重新载入图库。'
                              : '请检查相机连接后，从更多菜单重新载入。${_controller.loadError ?? ''}',
                        ),
                      )
                    else if (_controller.visibleFiles.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: _GalleryMessage(
                          icon: Icons.photo_library_outlined,
                          title: _controller.selectedDate == null
                              ? '没有此格式的文件'
                              : _controller.hasMore
                              ? '已扫描结果中暂无此日期的文件'
                              : '没有此日期的文件',
                          detail: _controller.loadMoreError != null
                              ? '扫描暂停，点击重试继续。'
                              : _controller.hasMore
                              ? '正在继续扫描相机文件信息。'
                              : '选择其他日期或格式以查看文件。',
                        ),
                      )
                    else
                      _buildFileGrid(constraints.maxWidth),
                    const SliverToBoxAdapter(child: SizedBox(height: 20)),
                  ],
                );
              },
            ),
          ),
          bottomNavigationBar: _SelectionBar(
            selectedCount: _controller.selectedCount,
            isDemo: widget.onImport == null,
            onClear: _controller.clearSelection,
            onImport: _importSelected,
          ),
        );
      },
    );
  }

  Widget _buildFileGrid(double width) {
    const gridGap = 8.0;
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    final columns = (width / (scale > 1.4 ? 320 : 220))
        .floor()
        .clamp(width < 360 || scale > 1.4 ? 1 : 2, 6)
        .toInt();
    final tileWidth = (width - 40 - (columns - 1) * gridGap) / columns;
    final tileHeight = tileWidth * .75 + 142 * scale;
    final entries = _renderedEntries;

    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
      sliver: SliverGrid(
        key: _gridKey,
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          mainAxisExtent: tileHeight,
          crossAxisSpacing: gridGap,
          mainAxisSpacing: gridGap,
        ),
        delegate: SliverChildBuilderDelegate((context, index) {
          final entry = entries[index];
          return CameraFileTile(
            entry: entry,
            selection: _controller.selectionFor(entry),
            thumbnails: _thumbnails,
            onVisibleFrame: _controller.recordVisibleImage,
            onTap: () => _openPreview(entry),
            onToggleSelection: () => _controller.toggleEntrySelection(entry),
          );
        }, childCount: entries.length),
      ),
    );
  }
}

class _ImportChoice {
  const _ImportChoice(this.kind);
  final String kind;
}

class _ImportDialog extends StatefulWidget {
  const _ImportDialog({
    required this.files,
    required this.counts,
    required this.hasSharedStorage,
  });

  final List<CameraFile> files;
  final Map<CameraFileFormat, int> counts;
  final bool hasSharedStorage;

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  String _kind = SharedStorageImportDestination.pictures;

  @override
  Widget build(BuildContext context) {
    final summary = widget.counts.entries
        .map((item) => '${cameraFormatLabel(item.key)} ${item.value} 个')
        .join(' · ');
    return AlertDialog(
      title: Text('导入 ${widget.files.length} 个原始文件？'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(summary),
          if (widget.hasSharedStorage) ...[
            const SizedBox(height: 16),
            Text('保存位置', style: Theme.of(context).textTheme.labelLarge),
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
                  ? 'Pictures/CamPort · 相册显示 JPEG/PNG，RAW 等存入 Downloads/CamPort'
                  : 'Downloads/CamPort · 文件管理器可找到，RAW 可能不在相册预览',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_ImportChoice(_kind)),
          child: const Text('加入导入队列'),
        ),
      ],
    );
  }
}

class _PreviewNotice extends StatelessWidget {
  const _PreviewNotice({this.cameraName, this.connected = false});
  final String? cameraName;
  final bool connected;

  @override
  Widget build(BuildContext context) {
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
                ?.copyWith(color: AppTheme.mutedText),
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
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32, color: AppTheme.mutedText),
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

class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.selectedCount,
    required this.isDemo,
    required this.onClear,
    required this.onImport,
  });

  final int selectedCount;
  final bool isDemo;
  final VoidCallback onClear;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final countLabel = Semantics(
      liveRegion: true,
      label: '已选择 $selectedCount 个文件',
      child: Text(
        '已选 $selectedCount 个文件',
        style: Theme.of(context).textTheme.titleMedium,
      ),
    );
    final clearButton = TextButton(
      onPressed: onClear,
      style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
      child: const Text('清除'),
    );
    final importButton = Tooltip(
      message: selectedCount == 0
          ? '先选择文件'
          : isDemo
          ? '未连接相机，无法导入'
          : '将所选原始文件加入导入队列',
      child: FilledButton.icon(
        onPressed: selectedCount == 0 ? null : onImport,
        icon: const Icon(Icons.file_download_outlined, size: 19),
        label: const Text('导入'),
        style: FilledButton.styleFrom(
          minimumSize: const Size(112, 52),
          padding: const EdgeInsets.symmetric(horizontal: 12),
        ),
      ),
    );

    return Container(
      decoration: const BoxDecoration(
        color: AppTheme.canvas,
        border: Border(top: BorderSide(color: AppTheme.line)),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final largeText =
                  MediaQuery.textScalerOf(context).scale(16) >= 20;
              final useStackedLayout = constraints.maxWidth < 440 || largeText;

              if (useStackedLayout) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Align(alignment: Alignment.centerLeft, child: countLabel),
                    if (selectedCount > 0)
                      Align(
                        alignment: Alignment.centerRight,
                        child: clearButton,
                      ),
                    const SizedBox(height: 8),
                    SizedBox(width: double.infinity, child: importButton),
                  ],
                );
              }

              return Row(
                children: [
                  Expanded(child: countLabel),
                  if (selectedCount > 0) ...[
                    clearButton,
                    const SizedBox(width: 8),
                  ],
                  importButton,
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
