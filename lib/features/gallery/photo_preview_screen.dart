import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/ports/raw_preview_source.dart';
import '../../data/dev_log.dart';
import '../saved_photo.dart';
import 'camera_thumbnail.dart';
import 'format_filter_row.dart';
import 'gallery_controller.dart';
import 'gallery_selection_bar.dart';
import 'preview_import_result.dart';
import 'preview_service.dart';
import 'thumbnail_repository.dart';

class PhotoPreviewScreen extends StatefulWidget {
  const PhotoPreviewScreen({
    required this.entry,
    required this.controller,
    required this.thumbnails,
    this.rawPreviews,
    this.previews,
    this.loadCurrentPreview,
    this.onCurrentChanged,
    this.isDemo = true,
    this.onImport,
    this.readSavedPhoto,
    super.key,
  });
  final GalleryEntry entry;
  final GalleryController controller;
  final ThumbnailRepository thumbnails;
  final RawPreviewSource? rawPreviews;

  /// Shared service used for synchronous cache hits and default loading.
  final PreviewService? previews;

  /// Optional scheduler entry point. It receives the file that is currently
  /// being requested, including nearby files prefetched ahead of a swipe, and
  /// must resolve to a preview for the same file version.
  final Future<PreviewImage?> Function(CameraFile)? loadCurrentPreview;

  /// Reports every member the viewer makes current, including a fallback after
  /// the previous file disappears from the camera.
  final ValueChanged<CameraFile>? onCurrentChanged;
  final bool isDemo;
  final Future<PreviewImportResult> Function(List<CameraFile>)? onImport;
  final Future<Uint8List> Function(String path)? readSavedPhoto;

  @override
  State<PhotoPreviewScreen> createState() => _PhotoPreviewScreenState();
}

class _PhotoPreviewScreenState extends State<PhotoPreviewScreen> {
  static const _viewerBackground = AppTheme.photoCanvas;
  static const int _previewWarnMs = 2500;

  late final PageController _pageController;
  late List<GalleryEntry> _entries;
  late int _currentIndex;
  late String _memberId;
  final _zoom = TransformationController();
  bool _zoomed = false;

  late final PreviewService _previews;
  bool _previewLoading = false;
  String? _loadedVersion;
  int _previewGeneration = 0;
  ValueChanged<PreviewOrigin>? _firstFrame;
  int _prefetchGeneration = 0;
  bool _prefetchRunning = false;
  final _prefetchQueue = <CameraFile>[];
  final _previewCache = <String, PreviewImage>{};
  final Map<String, _MemberSaveState> _saveStates = {};

  @override
  void initState() {
    super.initState();
    _previews =
        widget.previews ??
        PreviewService(
          thumbnails: widget.thumbnails,
          pairedRawFor: widget.controller.pairedRawFor,
          cameraId: widget.controller.cameraId,
          rawPreviews: widget.rawPreviews,
        );
    _zoom.addListener(_zoomChanged);
    _memberId = widget.entry.representative.id;
    _entries = widget.controller.visibleEntries;
    _currentIndex = _indexOfMember();
    _pageController = PageController(
      initialPage: _currentIndex,
      keepPage: false,
    );
    widget.controller.addListener(_syncEntries);
    if (_entries.isNotEmpty) _loadPreview(_currentFile);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncEntries);
    if (widget.previews == null) _previews.dispose();
    _pageController.dispose();
    _zoom.dispose();
    super.dispose();
  }

  GalleryEntry get _currentEntry => _entries[_currentIndex];

  int _indexOfMember() {
    final index = _entries.indexWhere(
      (entry) => entry.members.any((member) => member.id == _memberId),
    );
    return index < 0 ? 0 : index;
  }

  void _syncEntries() {
    final entries = widget.controller.visibleEntries;
    if (identical(entries, _entries)) return;
    final previous = _memberId;
    final wasEmpty = _entries.isEmpty;
    final index = _currentIndex;
    setState(() {
      _entries = entries;
      if (entries.isEmpty) return;
      final memberIndex = entries.indexWhere(
        (entry) => entry.members.any((member) => member.id == _memberId),
      );
      if (memberIndex >= 0) {
        _currentIndex = memberIndex;
        if (!_currentEntry.members.any((member) => member.id == _memberId)) {
          _memberId = _currentEntry.representative.id;
        }
      } else {
        _currentIndex = index.clamp(0, entries.length - 1);
        _memberId = _currentEntry.representative.id;
      }
    });
    final liveIds = {
      for (final entry in entries)
        for (final member in entry.members) member.id,
    };
    _previewCache.removeWhere((id, _) => !liveIds.contains(id));
    if (entries.isEmpty) {
      _previewGeneration++;
      _prefetchGeneration++;
      _prefetchQueue.clear();
      _previewLoading = false;
      return;
    }
    final file = _currentFile;
    if (wasEmpty ||
        file.id != previous ||
        _previews.versionFor(file) != _loadedVersion) {
      _loadPreview(file);
    }
    final moved = _currentIndex != index;
    if (wasEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients) {
          _pageController.jumpToPage(_currentIndex);
        }
      });
    } else if (moved && _pageController.hasClients) {
      _pageController.jumpToPage(_currentIndex);
    }
  }

  CameraFile get _currentFile => _currentEntry.members.firstWhere(
    (file) => file.id == _memberId,
    orElse: () => _currentEntry.representative,
  );

  void _zoomChanged() {
    final zoomed = _zoom.value.getMaxScaleOnAxis() > 1.001;
    if (_zoomed != zoomed) setState(() => _zoomed = zoomed);
  }

  Future<void> _loadPreview(CameraFile file) async {
    _zoom.value = Matrix4.identity();
    final watch = Stopwatch()..start();
    final diagnostic = DiagnosticContext(
      operationId: DiagnosticIds.create('preview'),
    );
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.previewRequested,
          context: diagnostic,
          fields: {
            'file_id': file.id,
            'file_format': file.format.name,
            'quality': 'compressed',
          },
        ),
      ),
    );
    final generation = ++_previewGeneration;
    assert(() {
      _firstFrame = (origin) {
        if (!mounted ||
            generation != _previewGeneration ||
            _firstFrame == null) {
          return;
        }
        _firstFrame = null;
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.previewStage,
              context: diagnostic,
              fields: {
                'file_id': file.id,
                'stage': 'first_frame',
                'source': origin.name,
                'elapsed_ms': watch.elapsedMilliseconds,
              },
            ),
            verboseOnly: true,
          ),
        );
      };
      return true;
    }());
    final cached = _previewFor(file);
    setState(() {
      _memberId = file.id;
      _previewLoading = cached == null;
      _loadedVersion = _previews.versionFor(file);
    });
    widget.onCurrentChanged?.call(file);
    _prefetchGeneration++;
    _prefetchQueue.clear();
    PreviewImage? preview;
    Object? previewError;
    StackTrace? previewStack;
    try {
      preview =
          cached ??
          await _requestPreview(
            file,
            priority: PreviewPriority.current,
            isNeeded: () => mounted && generation == _previewGeneration,
          );
    } catch (error, stack) {
      previewError = error;
      previewStack = stack;
    }
    if (!mounted || generation != _previewGeneration) return;
    if (preview?.version != _previews.versionFor(file)) preview = null;
    final resolved = preview;
    if (resolved != null) _storePreview(file, resolved);
    setState(() {
      _previewLoading = false;
    });
    _scheduleNearbyPreviews();
    final loaded = resolved != null;
    final elapsedMs = watch.elapsedMilliseconds;
    final slow = elapsedMs > _previewWarnMs;
    assert(
      devLog(
        () => DiagnosticEvent(
          event: loaded
              ? DiagnosticEvents.previewLoaded
              : DiagnosticEvents.previewFailed,
          status: loaded ? DiagnosticStatus.ok : DiagnosticStatus.error,
          level: loaded
              ? slow
                    ? DiagnosticLogLevel.warning
                    : DiagnosticLogLevel.info
              : DiagnosticLogLevel.warning,
          context: diagnostic,
          fields: {
            'file_id': file.id,
            'file_format': file.format.name,
            'quality': resolved?.quality.name ?? 'thumbnail',
            'elapsed_ms': elapsedMs,
            'cached': cached != null,
            if (slow) ...{'slow': true, 'threshold_ms': _previewWarnMs},
            if (resolved != null) ...{
              'bytes': resolved.bytes.lengthInBytes,
              'source': resolved.source.name,
              'image_width': resolved.width,
              'image_height': resolved.height,
            },
          },
          error: previewError == null
              ? null
              : DiagnosticError.from(
                  previewError,
                  previewStack,
                  stage: 'preview',
                ),
        ),
        verboseOnly: true,
      ),
    );
  }

  Future<PreviewImage?> _requestPreview(
    CameraFile file, {
    required PreviewPriority priority,
    required bool Function() isNeeded,
  }) =>
      widget.loadCurrentPreview?.call(file) ??
      _previews.loadPreview(file, priority: priority, isNeeded: isNeeded);

  void _storePreview(CameraFile file, PreviewImage preview) {
    _previewCache.remove(file.id);
    _previewCache[file.id] = preview;
    while (_previewCache.length > 16) {
      _previewCache.remove(_previewCache.keys.first);
    }
  }

  PreviewImage? _previewFor(CameraFile file) {
    final version = _previews.versionFor(file);
    final cached = _previewCache[file.id];
    if (cached != null) {
      if (cached.version == version) return cached;
      _previewCache.remove(file.id);
    }
    final shared = _previews.cached(file);
    if (shared != null) _storePreview(file, shared);
    return shared;
  }

  void _forgetPreview(CameraFile file) {
    _previewCache.remove(file.id);
    _previews.invalidate(file);
  }

  /// Keeps at most the current photo and three neighbours on either side.
  void _scheduleNearbyPreviews() {
    if (!mounted || _entries.isEmpty) return;
    _prefetchQueue
      ..clear()
      ..addAll(_nearbyFiles());
    _startNearbyPreviews();
  }

  void _startNearbyPreviews() {
    if (!mounted || _prefetchRunning || _prefetchQueue.isEmpty) return;
    _prefetchRunning = true;
    unawaited(_runNearbyPreviews());
  }

  Iterable<CameraFile> _nearbyFiles() sync* {
    final seen = <String>{_currentFile.id};
    for (var distance = 1; distance <= 3; distance++) {
      for (final index in [
        _currentIndex - distance,
        _currentIndex + distance,
      ]) {
        if (index < 0 || index >= _entries.length) continue;
        final file = _entries[index].representative;
        if (seen.add(file.id)) yield file;
      }
    }
  }

  Future<void> _runNearbyPreviews() async {
    try {
      while (mounted) {
        if (_prefetchQueue.isEmpty) break;
        final generation = _prefetchGeneration;
        final file = _prefetchQueue.removeAt(0);
        final watch = Stopwatch()..start();
        var result = 'miss';
        final cached = _previewFor(file) != null;
        if (cached) result = 'cache_hit';
        try {
          if (!cached) {
            final preview = await _requestPreview(
              file,
              priority: PreviewPriority.nearby,
              isNeeded: () => mounted && generation == _prefetchGeneration,
            );
            if (!mounted) return;
            if (generation == _prefetchGeneration &&
                preview != null &&
                preview.version == _previews.versionFor(file)) {
              _storePreview(file, preview);
              setState(() {});
              result = 'hit';
            } else {
              result = 'stale';
            }
          }
        } catch (_) {
          // Nearby prefetch is best effort; the visible photo keeps priority.
          result = 'error';
        }
        final elapsedMs = watch.elapsedMilliseconds;
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.previewPrefetch,
              context: widget.thumbnails.diagnostic,
              fields: {
                'file_id': file.id,
                'prefetched': true,
                'cached': cached,
                'result': result,
                'elapsed_ms': elapsedMs,
                'prefetch_count': _prefetchQueue.length,
              },
            ),
            verboseOnly: true,
          ),
        );
      }
    } finally {
      _prefetchRunning = false;
      if (mounted && _prefetchQueue.isNotEmpty) _startNearbyPreviews();
    }
  }

  void _onPageChanged(int index) {
    if (index == _currentIndex || index >= _entries.length) return;
    _currentIndex = index;
    _loadPreview(_currentEntry.representative);
  }

  void _goTo(int index) {
    if (_zoomed || index < 0 || index >= _entries.length) return;
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeInOut,
    );
  }

  int? _dateTarget({required bool previous}) {
    if (_entries.isEmpty) return null;
    final date = _dateKeyAt(_currentIndex);
    if (previous) {
      for (var index = _currentIndex - 1; index >= 0; index--) {
        if (_dateKeyAt(index) != date) {
          while (index > 0 && _dateKeyAt(index - 1) == _dateKeyAt(index)) {
            index--;
          }
          return index;
        }
      }
      return null;
    }
    for (var index = _currentIndex + 1; index < _entries.length; index++) {
      if (_dateKeyAt(index) != date) return index;
    }
    return null;
  }

  String _dateKeyAt(int index) =>
      cameraDateKey(_entries[index].members.first) ?? 'unknown';

  void _goToDate({required bool previous}) {
    if (_zoomed) return;
    final target = _dateTarget(previous: previous);
    if (target != null) _goTo(target);
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    if (_zoomed) return;
    final velocity = details.primaryVelocity ?? 0;
    if (velocity.abs() < 250) return;
    _goToDate(previous: velocity > 0);
  }

  void _toggleZoom(Size size) {
    _zoom.value = _zoomed
        ? Matrix4.identity()
        : (Matrix4.diagonal3Values(2, 2, 1)
            ..setTranslationRaw(-size.width / 2, -size.height / 2, 0));
  }

  Widget _image(CameraFile file, {PreviewImage? preview}) {
    final state = _saveStates[file.id];
    final saved = state?.path;
    if (_isViewable(file) &&
        state?.status == _SaveStatus.saved &&
        saved != null) {
      return _SavedOriginal(
        key: ValueKey(file.id),
        path: saved,
        read: widget.readSavedPhoto,
        fallback: _fallbackImage(file, preview ?? _previewFor(file)),
      );
    }
    return _fallbackImage(file, preview ?? _previewFor(file));
  }

  Widget _thumbnail(CameraFile file) {
    final report = file.id == _memberId ? _firstFrame : null;
    return CameraThumbnail(
      file: file,
      repository: widget.thumbnails,
      darkBackground: true,
      compact: _previewLoading && file.id == _memberId,
      onVisibleFrame: report == null
          ? null
          : (_) => report(PreviewOrigin.thumbnail),
    );
  }

  Widget _fallbackImage(CameraFile file, PreviewImage? preview) {
    final thumbnail = _thumbnail(file);
    if (preview == null || preview.source == PreviewOrigin.thumbnail) {
      return thumbnail;
    }
    final label = switch (preview.quality) {
      PreviewQuality.embeddedPreview => '内嵌预览',
      PreviewQuality.compressed => '压缩预览',
      PreviewQuality.thumbnail => '缩略图',
    };
    final report = file.id == _memberId ? _firstFrame : null;
    return Image.memory(
      preview.bytes,
      key: file.format == CameraFileFormat.raw
          ? const ValueKey('raw-preview-image')
          : const ValueKey('compressed-preview-image'),
      fit: BoxFit.contain,
      semanticLabel: '${file.name} $label',
      frameBuilder: (context, child, frame, _) {
        if (frame == null && widget.thumbnails.stateFor(file).bytes != null) {
          return thumbnail;
        }
        if (frame != null && report != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
              report(preview.source);
            }
          });
        }
        return child;
      },
      errorBuilder: (_, _, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(_previewFor(file), preview)) {
            setState(() => _forgetPreview(file));
            widget.thumbnails.loadForPreview(file);
          }
        });
        return thumbnail;
      },
    );
  }

  bool _isViewable(CameraFile file) =>
      file.format == CameraFileFormat.jpeg ||
      file.format == CameraFileFormat.png;

  bool _hasViewableMember(List<CameraFile> members) => members.any(_isViewable);

  Future<void> _saveOriginal(List<CameraFile> members) async {
    if (members.any(
      (file) => _saveStates[file.id]?.status == _SaveStatus.saving,
    )) {
      return;
    }
    for (final file in members) {
      (_saveStates[file.id] ??= _MemberSaveState())
        ..status = _SaveStatus.saving
        ..error = null;
    }
    setState(() {});
    try {
      final selection = widget.controller.selection;
      final result = await widget.onImport!(members);
      selection.removeImported(
        members.where(
          (file) =>
              result.completed.containsKey(file.id) ||
              (result.queued.contains(file.id) &&
                  !result.failed.containsKey(file.id)),
        ),
      );
      if (!mounted) return;
      _applyImportResult(members, result);
    } catch (error) {
      if (!mounted) return;
      for (final file in members) {
        (_saveStates[file.id] ??= _MemberSaveState())
          ..status = _SaveStatus.failed
          ..path = null
          ..error = '$error';
      }
    }
    setState(() {});
  }

  void _applyImportResult(
    List<CameraFile> members,
    PreviewImportResult result,
  ) {
    for (final file in members) {
      final state = _saveStates[file.id] ??= _MemberSaveState();
      if (result.completed.containsKey(file.id)) {
        state
          ..status = _SaveStatus.saved
          ..path = result.completed[file.id]
          ..error = null;
      } else if (result.failed.containsKey(file.id)) {
        state
          ..status = _SaveStatus.failed
          ..path = null
          ..error = result.failed[file.id];
      } else if (result.queued.contains(file.id)) {
        state
          ..status = _SaveStatus.queued
          ..error = null;
      } else {
        state.status = _SaveStatus.idle;
      }
    }
  }

  String _qualityLabel(CameraFile file) {
    final raw = file.format == CameraFileFormat.raw;
    final preview = _previewFor(file);
    if (preview?.source == PreviewOrigin.pairedRaw) return '同拍 RAW 内嵌预览';
    if (preview != null) {
      return switch (preview.quality) {
        PreviewQuality.embeddedPreview => raw ? '内嵌预览 · 非 RAW 原图' : '内嵌预览',
        PreviewQuality.compressed => '压缩预览',
        PreviewQuality.thumbnail => raw ? '缩略图预览 · 画质有限' : '缩略图预览',
      };
    }
    if (_previewLoading) return '正在获取相机预览';
    if (!raw) return '缩略图预览';
    final thumbnail = widget.thumbnails.stateFor(file);
    if (thumbnail.status == ThumbnailStatus.unavailable ||
        thumbnail.status == ThumbnailStatus.error) {
      return '相机未提供可用预览 · 可手动导入 RAW 原片';
    }
    if (thumbnail.status != ThumbnailStatus.ready) return '正在加载缩略图';
    return '缩略图预览 · 画质有限';
  }

  String _sizeLabel(int byteLength) =>
      '${(byteLength / (1024 * 1024)).toStringAsFixed(1)} MB';

  int _totalBytes(List<CameraFile> members) =>
      members.fold(0, (sum, file) => sum + file.byteLength);

  bool _isSaving(List<CameraFile> members) =>
      members.any((file) => _saveStates[file.id]?.status == _SaveStatus.saving);

  String _saveStatusLabel(CameraFile file) {
    final state = _saveStates[file.id];
    if (state == null || state.status == _SaveStatus.idle) return '';
    return switch (state.status) {
      _SaveStatus.saving => '正在传输原片…',
      _SaveStatus.saved => '已保存原片',
      _SaveStatus.queued => '已加入导入队列 · 继续传输中',
      _SaveStatus.failed => '导入失败：${state.error ?? '未知错误'}',
      _SaveStatus.idle => '',
    };
  }

  String _memberStatusSuffix(CameraFile file) {
    final state = _saveStates[file.id];
    if (state == null || state.status == _SaveStatus.idle) return '';
    return switch (state.status) {
      _SaveStatus.saving => ' · 传输中',
      _SaveStatus.saved => ' · 已保存',
      _SaveStatus.queued => ' · 排队中',
      _SaveStatus.failed => ' · 失败',
      _SaveStatus.idle => '',
    };
  }

  Widget _page(int index) {
    final file = index == _currentIndex
        ? _currentFile
        : _entries[index].representative;
    final preview = _previewFor(file);
    if (index != _currentIndex) {
      return preview == null
          ? _thumbnail(file)
          : _image(file, preview: preview);
    }
    return InteractiveViewer(
      key: ValueKey(file.id),
      transformationController: _zoom,
      maxScale: 4,
      panEnabled: _zoomed,
      child: SizedBox.expand(child: _image(file, preview: preview)),
    );
  }

  Widget _edgeButton({required bool previous}) {
    return Align(
      alignment: previous ? Alignment.centerLeft : Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: IconButton(
          tooltip: previous ? '上一张' : '下一张',
          onPressed: () => _goTo(_currentIndex + (previous ? -1 : 1)),
          style: IconButton.styleFrom(
            minimumSize: const Size.square(48),
            backgroundColor: Colors.black45,
            foregroundColor: Colors.white,
          ),
          icon: Icon(previous ? Icons.chevron_left : Icons.chevron_right),
        ),
      ),
    );
  }

  Widget _viewer(BuildContext context, BoxConstraints constraints) {
    final hasPreviousDate = _dateTarget(previous: true) != null;
    final hasNextDate = _dateTarget(previous: false) != null;
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onVerticalDragEnd: _zoomed ? null : _onVerticalDragEnd,
            child: PageView.builder(
              controller: _pageController,
              physics: _zoomed
                  ? const NeverScrollableScrollPhysics()
                  : const ClampingScrollPhysics(),
              itemCount: _entries.length,
              onPageChanged: _onPageChanged,
              itemBuilder: (context, index) => _page(index),
            ),
          ),
        ),
        Align(
          alignment: Alignment.topCenter,
          child: IgnorePointer(
            child: Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black45,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                '${_currentIndex + 1} / ${_entries.length}',
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          ),
        ),
        if (!_zoomed && _currentIndex > 0) _edgeButton(previous: true),
        if (!_zoomed && _currentIndex < _entries.length - 1)
          _edgeButton(previous: false),
        if (!_zoomed && (hasPreviousDate || hasNextDate))
          Align(
            alignment: Alignment.bottomLeft,
            child: Padding(
              padding: const EdgeInsets.only(left: 13, bottom: 13),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasPreviousDate)
                    _dateButton(previous: true, icon: Icons.keyboard_arrow_up),
                  if (hasPreviousDate && hasNextDate) const SizedBox(height: 8),
                  if (hasNextDate)
                    _dateButton(
                      previous: false,
                      icon: Icons.keyboard_arrow_down,
                    ),
                ],
              ),
            ),
          ),
        Positioned(
          right: 13,
          bottom: 13,
          child: IconButton(
            tooltip: _zoomed ? '缩小查看' : '放大查看',
            onPressed: () => _toggleZoom(constraints.biggest),
            style: IconButton.styleFrom(
              minimumSize: const Size.square(48),
              backgroundColor: Colors.black45,
              foregroundColor: Colors.white,
              side: const BorderSide(color: Colors.white30),
            ),
            icon: Icon(_zoomed ? Icons.zoom_out : Icons.zoom_in),
          ),
        ),
      ],
    );
  }

  Widget _dateButton({required bool previous, required IconData icon}) {
    return IconButton(
      tooltip: previous ? '上一个拍摄日期' : '下一个拍摄日期',
      onPressed: () => _goToDate(previous: previous),
      style: IconButton.styleFrom(
        minimumSize: const Size.square(44),
        backgroundColor: Colors.black45,
        foregroundColor: Colors.white,
        side: const BorderSide(color: Colors.white30),
      ),
      icon: Icon(icon, size: 20),
    );
  }

  Widget _infoPanel(CameraFile file, List<CameraFile> members) {
    final colors = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: widget.thumbnails,
      builder: (context, _) => Container(
        color: colors.surface,
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: colors.onSurface),
                ),
                const SizedBox(height: 4),
                Text(
                  '${cameraDateKey(file) ?? '未知日期'} · ${cameraFormatLabel(file.format)} · ${_sizeLabel(file.byteLength)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Text(_qualityLabel(file)),
                if (_saveStatusLabel(file).isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    _saveStatusLabel(file),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (members.length > 1) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final member in members)
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            alignment: Alignment.centerLeft,
                            disabledForegroundColor: colors.primary,
                            backgroundColor: member.id == file.id
                                ? colors.surfaceContainerHighest
                                : null,
                            side: BorderSide(
                              color: member.id == file.id
                                  ? colors.primary
                                  : colors.outline,
                            ),
                          ),
                          onPressed: member.id == file.id
                              ? null
                              : () => _loadPreview(member),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                member.name,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                '${cameraFormatLabel(member.format)} · ${_sizeLabel(member.byteLength)}${_memberStatusSuffix(member)}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              if (_saveStates[member.id]?.path != null)
                                Text(
                                  '保存位置：${_saveStates[member.id]!.path}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
                if (widget.controller.persistenceError != null)
                  TextButton(
                    onPressed: widget.controller.preferences.retry,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: const Text('显示设置保存失败，点击重试'),
                  ),
                if (widget.onImport != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    '将保存 ${members.length} 个文件 · 合计 ${_sizeLabel(_totalBytes(members))}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: _isSaving(members)
                        ? null
                        : () => _saveOriginal(members),
                    icon: _isSaving(members)
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.file_download_outlined),
                    label: Text(
                      _isSaving(members)
                          ? '正在传输原片…'
                          : _hasViewableMember(members)
                          ? '查看并保存原图'
                          : '导入此 ${cameraFormatLabel(file.format)} 文件',
                    ),
                  ),
                  if (members.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        '将保存 ${members.length} 个文件，先完成可查看的 JPEG/PNG，RAW 继续在队列传输。',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                ],
                const SizedBox(height: 8),
                Text(
                  widget.isDemo ? '未连接相机，无法导入原片。' : '只有选择导入时才传输原片。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, BoxConstraints constraints) {
    if (_entries.isEmpty) {
      return const Center(
        child: Text('没有符合筛选条件的文件', style: TextStyle(color: Colors.white)),
      );
    }
    final wide =
        constraints.maxWidth > constraints.maxHeight &&
        constraints.maxWidth >= 600;
    return Flex(
      direction: wide ? Axis.horizontal : Axis.vertical,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: LayoutBuilder(builder: _viewer)),
        ConstrainedBox(
          constraints: wide
              ? BoxConstraints.tightFor(width: constraints.maxWidth * .4)
              : BoxConstraints(maxHeight: constraints.maxHeight * .45),
          child: _infoPanel(_currentFile, _currentEntry.members),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = _entries.isEmpty || !_currentEntry.isPhotoEntry
        ? '文件预览'
        : _currentFile.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
    return Scaffold(
      backgroundColor: _viewerBackground,
      appBar: AppBar(
        backgroundColor: _viewerBackground,
        foregroundColor: Colors.white,
        title: Text(title, overflow: TextOverflow.ellipsis),
        actions: [
          GalleryOverflowMenu(
            controller: widget.controller,
            isDemo: widget.isDemo,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: LayoutBuilder(builder: _body),
      ),
      bottomNavigationBar: GallerySelectionSummary(
        selection: widget.controller.selection,
        entry: _entries.isEmpty ? null : _currentEntry,
      ),
    );
  }
}

enum _SaveStatus { idle, saving, queued, saved, failed }

final class _MemberSaveState {
  _SaveStatus status = _SaveStatus.idle;
  String? path;
  String? error;
}

class _SavedOriginal extends StatefulWidget {
  const _SavedOriginal({
    required this.path,
    required this.read,
    required this.fallback,
    super.key,
  });

  final String path;
  final Future<Uint8List> Function(String path)? read;
  final Widget fallback;

  @override
  State<_SavedOriginal> createState() => _SavedOriginalState();
}

class _SavedOriginalState extends State<_SavedOriginal> {
  Future<Uint8List>? _bytes;

  @override
  void didUpdateWidget(_SavedOriginal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) _bytes = null;
  }

  @override
  Widget build(BuildContext context) {
    final read = widget.read;
    if (read == null) {
      return SavedPhoto.file(
        File(widget.path),
        key: const ValueKey('saved-original-image'),
        errorBuilder: (_, _, _) => widget.fallback,
      );
    }
    return FutureBuilder<Uint8List>(
      key: const ValueKey('saved-original-image'),
      future: _bytes ??= read(widget.path),
      builder: (context, snapshot) {
        if (snapshot.hasError || !snapshot.hasData) {
          return widget.fallback;
        }
        return SavedPhoto.bytes(
          snapshot.data!,
          filename: widget.path,
          errorBuilder: (_, _, _) => widget.fallback,
        );
      },
    );
  }
}
