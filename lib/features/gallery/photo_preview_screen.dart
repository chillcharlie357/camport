import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/prototype_widgets.dart';
import '../../data/exif_orientation.dart';
import '../../data/png_orientation.dart';
import '../../data/preview_codec.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/models/photo_exif_metadata.dart';
import '../../domain/models/transfer_job.dart';
import '../../domain/ports/camera_adapter.dart';
import '../../domain/ports/raw_preview_source.dart';
import '../../data/dev_log.dart';
import '../saved_photo.dart';
import 'camera_thumbnail.dart';
import 'format_filter_row.dart';
import 'gallery_controller.dart';
import 'photo_details_panel.dart';
import 'photo_metadata_loader.dart';
import 'photo_preview_filmstrip.dart';
import 'photo_preview_gestures.dart';
import 'photo_preview_layout.dart';
import 'photo_preview_settings.dart';
import 'preview_download_state.dart';
import 'preview_import_result.dart';
import 'preview_histogram.dart';
import 'preview_histogram_widget.dart';
import 'preview_service.dart';
import 'thumbnail_repository.dart';

class PhotoPreviewScreen extends StatefulWidget {
  const PhotoPreviewScreen({
    required this.entry,
    required this.controller,
    required this.thumbnails,
    this.rawPreviews,
    this.previews,
    this.hasVisibleThumbnail,
    this.loadCurrentPreview,
    this.onCurrentChanged,
    this.isDemo = true,
    this.onImport,
    this.readSavedPhoto,
    this.importedJobs,
    this.activity,
    this.onRetryDownload,
    this.isConnected,
    this.computeHistogram,
    super.key,
  });
  final GalleryEntry entry;
  final GalleryController controller;
  final ThumbnailRepository thumbnails;
  final RawPreviewSource? rawPreviews;

  /// Shared service used for synchronous cache hits and default loading.
  final PreviewService? previews;

  /// Whether the gallery can provide an on-screen thumbnail for a Hero flight.
  final bool Function(CameraFile)? hasVisibleThumbnail;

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
  final Iterable<TransferJob> Function()? importedJobs;
  final Listenable? activity;
  final Future<PreviewImportResult> Function(CameraFile file, TransferJob job)?
  onRetryDownload;
  final bool Function()? isConnected;

  /// Computes an RGB histogram for already-displayed encoded preview bytes.
  /// Defaults to a bounded background isolate calculation.
  final Future<PreviewHistogram?> Function(Uint8List)? computeHistogram;

  @override
  State<PhotoPreviewScreen> createState() => _PhotoPreviewScreenState();
}

class _PhotoPreviewScreenState extends State<PhotoPreviewScreen>
    with TickerProviderStateMixin {
  static const int _previewWarnMs = 2500;

  late final PageController _pageController;
  late List<GalleryEntry> _entries;
  late int _currentIndex;
  late String _memberId;
  final _layoutKey = GlobalKey();
  final _canvasKey = GlobalKey();
  final _zoom = TransformationController();
  late final AnimationController _verticalOffset;
  late final AnimationController _zoomAnimation;
  Matrix4Tween _zoomTween = Matrix4Tween(
    begin: Matrix4.identity(),
    end: Matrix4.identity(),
  );
  bool _zoomed = false;
  bool _chromeVisible = true;
  bool _detailsOpen = false;
  bool _settingsOpen = false;
  Brightness? _previewBrightness;
  Offset? _doubleTapPosition;
  Size? _viewportSize;
  Size? _imagePixelSize;

  late final PreviewService _previews;
  late final PhotoMetadataLoader _metadataLoader;
  bool _previewLoading = false;
  String? _loadedVersion;
  int _previewGeneration = 0;
  int _metadataGeneration = 0;
  PhotoExifMetadata? _metadata;
  Offset? _infoSwipeStart;
  ValueChanged<PreviewOrigin>? _firstFrame;
  int _prefetchGeneration = 0;
  bool _prefetchRunning = false;
  final _prefetchQueue = <CameraFile>[];
  final _previewCache = <String, PreviewImage>{};
  final _savedOriginalSizes = <String, Size>{};
  final _localStates = <String, _LocalDownloadState>{};
  final _pending = <String>{};
  int _histogramGeneration = 0;
  String? _histogramRequestKey;
  Uint8List? _histogramRequestBytes;
  PreviewHistogram? _histogram;
  PreviewOrigin? _histogramSource;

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
    _metadataLoader = PhotoMetadataLoader(adapter: widget.thumbnails.adapter);
    _zoom.addListener(_zoomChanged);
    _verticalOffset = AnimationController.unbounded(vsync: this, value: 0);
    _zoomAnimation = AnimationController(
      vsync: this,
      duration: photoPreviewZoomDuration,
    )..addListener(_onZoomAnimationTick);
    _memberId = widget.entry.representative.id;
    _entries = widget.controller.visibleEntries;
    _currentIndex = _indexOfMember();
    _pageController = PageController(
      initialPage: _currentIndex,
      keepPage: false,
    );
    widget.controller.addListener(_syncEntries);
    widget.thumbnails.addListener(_thumbnailsChanged);
    widget.activity?.addListener(_activityChanged);
    if (_entries.isNotEmpty) _loadPreview(_currentFile);
  }

  @override
  void didUpdateWidget(covariant PhotoPreviewScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activity != widget.activity) {
      oldWidget.activity?.removeListener(_activityChanged);
      widget.activity?.addListener(_activityChanged);
    }
    if (oldWidget.thumbnails != widget.thumbnails) {
      oldWidget.thumbnails.removeListener(_thumbnailsChanged);
      widget.thumbnails.addListener(_thumbnailsChanged);
      _syncHistogram();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncEntries);
    widget.thumbnails.removeListener(_thumbnailsChanged);
    widget.activity?.removeListener(_activityChanged);
    _histogramGeneration++;
    if (widget.previews == null) _previews.dispose();
    _pageController.dispose();
    _verticalOffset.dispose();
    _zoomAnimation.dispose();
    _zoom.dispose();
    super.dispose();
  }

  GalleryEntry get _currentEntry => _entries[_currentIndex];

  void _activityChanged() {
    if (!mounted) return;
    setState(() {});
    _syncHistogram();
    _syncImageSize();
  }

  void _thumbnailsChanged() {
    if (!mounted) return;
    _syncHistogram();
    _syncImageSize();
  }

  Size? _imagePixelSizeFor(CameraFile file) {
    if (_isViewable(file)) {
      final path = _savedPathFor(file);
      if (path != null) {
        final saved = _savedOriginalSizes[path];
        if (saved != null) return saved;
      }
    }
    final preview = _previewFor(file);
    if (preview != null && preview.source != PreviewOrigin.thumbnail) {
      return savedOriginalDisplaySize(preview.bytes) ??
          Size(preview.width.toDouble(), preview.height.toDouble());
    }
    final thumbnail = widget.thumbnails.stateFor(file).bytes;
    if (thumbnail == null || thumbnail.isEmpty) return null;
    final size = savedOriginalDisplaySize(thumbnail);
    if (size == null || size.isEmpty) return null;
    final edge = math.max(size.width, size.height);
    final scale = edge > CameraAdapter.maxThumbnailEdge
        ? CameraAdapter.maxThumbnailEdge / edge
        : 1.0;
    return size * scale;
  }

  double _zoomLimit(Size viewport) {
    final size = _imagePixelSize;
    return photoPreviewZoomLimit(
      viewport: viewport,
      imageWidth: size?.width.round(),
      imageHeight: size?.height.round(),
    );
  }

  void _syncImageSize() {
    if (!mounted || _entries.isEmpty) return;
    final next = _imagePixelSizeFor(_currentFile);
    if (next == _imagePixelSize) return;
    setState(() => _imagePixelSize = next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _clampZoomToLimit();
    });
  }

  void _clampZoomToLimit() {
    final viewport = _viewportSize;
    if (viewport == null) return;
    final current = _zoom.value.getMaxScaleOnAxis();
    final limit = _zoomLimit(viewport);
    if (current <= limit + 0.001) return;
    _zoomAnimation.stop();
    final clamped = photoPreviewClampMatrix(
      _zoom.value,
      viewport,
      maxScale: limit,
    );
    if (photoPreviewMatrixDiffers(clamped, _zoom.value)) {
      _zoom.value = clamped;
    }
  }

  void _reportSavedOriginalSize(String path, Size size) {
    if (!mounted) return;
    _savedOriginalSizes.remove(path);
    _savedOriginalSizes[path] = size;
    while (_savedOriginalSizes.length > 8) {
      _savedOriginalSizes.remove(_savedOriginalSizes.keys.first);
    }
    if (_entries.isNotEmpty && _savedPathFor(_currentFile) == path) {
      _syncImageSize();
    }
  }

  ({String key, Uint8List bytes, PreviewOrigin source})?
  _displayedHistogramSource(CameraFile file) {
    if (_isViewable(file) && _savedPathFor(file) != null) {
      return null;
    }
    final preview = _previewFor(file);
    if (preview != null && preview.source != PreviewOrigin.thumbnail) {
      return (
        key: 'preview:${file.id}:${preview.source.name}:${preview.version}',
        bytes: preview.bytes,
        source: preview.source,
      );
    }
    final thumbnail = widget.thumbnails.stateFor(file).bytes;
    if (thumbnail == null || thumbnail.isEmpty) return null;
    return (
      key: 'thumbnail:${file.id}:${_previews.versionFor(file)}',
      bytes: thumbnail,
      source: PreviewOrigin.thumbnail,
    );
  }

  void _resetHistogram() {
    _histogramGeneration++;
    final hadChart = _histogram != null || _histogramSource != null;
    _histogramRequestKey = null;
    _histogramRequestBytes = null;
    _histogram = null;
    _histogramSource = null;
    if (hadChart && mounted) setState(() {});
  }

  void _syncHistogram() {
    if (!mounted) return;
    if (_entries.isEmpty || !widget.controller.histogramVisible) {
      _resetHistogram();
      return;
    }
    final file = _currentFile;
    final display = _displayedHistogramSource(file);
    if (display == null) {
      _resetHistogram();
      return;
    }
    if (_histogramRequestKey == display.key &&
        identical(_histogramRequestBytes, display.bytes)) {
      return;
    }
    final generation = ++_histogramGeneration;
    _histogramRequestKey = display.key;
    _histogramRequestBytes = display.bytes;
    if (_histogram != null || _histogramSource != null) {
      setState(() {
        _histogram = null;
        _histogramSource = null;
      });
    }
    Future<PreviewHistogram?> computation;
    try {
      computation =
          (widget.computeHistogram ?? computePreviewHistogramInBackground)(
            display.bytes,
          );
    } catch (_) {
      return;
    }
    unawaited(
      computation.then(
        (result) {
          if (!mounted ||
              generation != _histogramGeneration ||
              !widget.controller.histogramVisible) {
            return;
          }
          if (_histogramRequestKey != display.key ||
              !identical(_histogramRequestBytes, display.bytes)) {
            return;
          }
          setState(() {
            _histogram = result;
            _histogramSource = result == null ? null : display.source;
          });
        },
        onError: (Object _, StackTrace _) {
          if (!mounted || generation != _histogramGeneration) return;
          if (_histogramRequestKey != display.key) return;
          if (_histogram == null && _histogramSource == null) return;
          setState(() {
            _histogram = null;
            _histogramSource = null;
          });
        },
      ),
    );
  }

  int _indexOfMember() {
    final index = _entries.indexWhere(
      (entry) => entry.members.any((member) => member.id == _memberId),
    );
    return index < 0 ? 0 : index;
  }

  void _syncEntries() {
    final entries = widget.controller.visibleEntries;
    if (identical(entries, _entries)) {
      // Selection, saved and filmstrip preference changes keep the same entry
      // list but still alter visible markers or the strip itself.
      if (mounted) setState(() {});
      _syncHistogram();
      return;
    }
    final previous = _memberId;
    final wasEmpty = _entries.isEmpty;
    final index = _currentIndex;
    setState(() {
      _entries = entries;
      if (entries.isEmpty) {
        _metadata = null;
        _detailsOpen = false;
        return;
      }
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
      _metadataGeneration++;
      _prefetchGeneration++;
      _prefetchQueue.clear();
      _previewLoading = false;
      _imagePixelSize = null;
      _syncHistogram();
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
    _syncHistogram();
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
    _zoomAnimation.stop();
    _zoom.value = Matrix4.identity();
    _verticalOffset
      ..stop()
      ..value = 0;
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
    final metadataGeneration = ++_metadataGeneration;
    final cachedMetadata = isPhoto(file)
        ? _metadataLoader.cachedFor(file)
        : null;
    setState(() {
      _memberId = file.id;
      _previewLoading = cached == null;
      _loadedVersion = _previews.versionFor(file);
      _metadata = cachedMetadata;
      _imagePixelSize = _imagePixelSizeFor(file);
    });
    _syncHistogram();
    widget.onCurrentChanged?.call(file);
    if (isPhoto(file)) {
      unawaited(_loadMetadata(file, metadataGeneration));
    }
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
    _syncHistogram();
    _syncImageSize();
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

  Future<void> _loadMetadata(CameraFile file, int generation) async {
    final metadata = await _metadataLoader.load(
      file,
      isNeeded: () =>
          mounted &&
          generation == _metadataGeneration &&
          _currentFile.id == file.id,
    );
    if (!mounted ||
        generation != _metadataGeneration ||
        _currentFile.id != file.id) {
      return;
    }
    if (identical(metadata, _metadata)) return;
    setState(() => _metadata = metadata);
  }

  void _openDetails() {
    if (_entries.isEmpty || _detailsOpen) return;
    setState(() => _detailsOpen = true);
  }

  void _closeDetails() {
    if (!_detailsOpen) return;
    setState(() => _detailsOpen = false);
  }

  String? _savedPathFor(CameraFile file) {
    final status = _downloadStatus(file);
    if (!status.isSaved) return null;
    final path = status.path?.trim();
    return path == null || path.isEmpty ? null : path;
  }

  PhotoDetailsData _detailsData(CameraFile file) {
    final status = _downloadStatus(file);
    final saveState = switch (status.phase) {
      PreviewDownloadPhase.idle => PhotoDetailsSaveState.idle,
      PreviewDownloadPhase.queued => PhotoDetailsSaveState.queued,
      PreviewDownloadPhase.transferring => PhotoDetailsSaveState.saving,
      PreviewDownloadPhase.saved => PhotoDetailsSaveState.saved,
      PreviewDownloadPhase.failed => PhotoDetailsSaveState.failed,
    };
    return PhotoDetailsData(
      file: file,
      metadata: _metadata,
      saveState: saveState,
      saveError: saveState == PhotoDetailsSaveState.failed
          ? status.error
          : null,
      savedPath: status.isSaved ? _savedPathFor(file) : null,
    );
  }

  void _onInfoPointerDown(PointerDownEvent event) {
    _infoSwipeStart = event.position;
  }

  void _onInfoPointerUp(PointerUpEvent event) {
    final start = _infoSwipeStart;
    _infoSwipeStart = null;
    if (start == null) return;
    final delta = event.position - start;
    if (delta.dy <= -48 && delta.dy.abs() > delta.dx.abs()) {
      _openDetails();
    }
  }

  void _onInfoPointerCancel(PointerCancelEvent event) {
    _infoSwipeStart = null;
  }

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

  void _selectFromFilmstrip(int index) {
    if (index < 0 || index >= _entries.length || index == _currentIndex) {
      return;
    }
    _zoomAnimation.stop();
    _zoom.value = Matrix4.identity();
    _currentIndex = index;
    if (_pageController.hasClients) _pageController.jumpToPage(index);
    _loadPreview(_currentEntry.representative);
  }

  void _goTo(int index) {
    if (_zoomed ||
        index < 0 ||
        index >= _entries.length ||
        !_pageController.hasClients) {
      return;
    }
    final duration = photoPreviewMotionDuration(
      context,
      photoPreviewPageDuration,
    );
    if (duration == Duration.zero) {
      _pageController.jumpToPage(index);
      return;
    }
    _pageController.animateToPage(
      index,
      duration: duration,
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

  void _toggleChrome() {
    if (_detailsOpen) return;
    setState(() => _chromeVisible = !_chromeVisible);
  }

  void _onDoubleTapDown(TapDownDetails details) {
    _doubleTapPosition = details.localPosition;
  }

  void _onDoubleTap(Size viewport) {
    if (_zoom.value.getMaxScaleOnAxis() > 1.001) {
      _animateZoom(Matrix4.identity());
      return;
    }
    final limit = _zoomLimit(viewport);
    if (limit <= 1.001) return;
    final size = _imagePixelSize;
    _animateZoom(
      photoPreviewZoomMatrix(
        focalPoint:
            _doubleTapPosition ??
            Offset(viewport.width / 2, viewport.height / 2),
        viewport: viewport,
        scale: photoPreviewDoubleTapScale(
          viewport: viewport,
          imageWidth: size?.width.round(),
          imageHeight: size?.height.round(),
        ),
        maxScale: limit,
      ),
    );
  }

  void _toggleZoom(Size size) {
    final zoomed = _zoom.value.getMaxScaleOnAxis() > 1.001;
    if (zoomed) {
      _animateZoom(Matrix4.identity());
      return;
    }
    final limit = _zoomLimit(size);
    if (limit <= 1.001) return;
    final pixels = _imagePixelSize;
    _animateZoom(
      photoPreviewZoomMatrix(
        focalPoint: size.center(Offset.zero),
        viewport: size,
        scale: photoPreviewDoubleTapScale(
          viewport: size,
          imageWidth: pixels?.width.round(),
          imageHeight: pixels?.height.round(),
        ),
        maxScale: limit,
      ),
    );
  }

  void _animateZoom(Matrix4 target) {
    _zoomAnimation.stop();
    final current = _zoom.value.clone();
    if (photoPreviewMotionDisabled(context) ||
        !photoPreviewMatrixDiffers(current, target)) {
      _zoom.value = target;
      return;
    }
    _zoomTween = Matrix4Tween(begin: current, end: target);
    _zoomAnimation.forward(from: 0);
  }

  void _onZoomAnimationTick() {
    final curved = Curves.easeOutCubic.transform(_zoomAnimation.value);
    _zoom.value = _zoomTween.transform(curved);
  }

  void _trackViewport(Size size) {
    if (_viewportSize == size) return;
    final hadViewport = _viewportSize != null;
    _viewportSize = size;
    if (!hadViewport || !_zoomed) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_zoomed) return;
      _zoomAnimation.stop();
      final viewport = _viewportSize;
      if (viewport == null) return;
      final clamped = photoPreviewClampMatrix(
        _zoom.value,
        viewport,
        maxScale: _zoomLimit(viewport),
      );
      if (photoPreviewMatrixDiffers(clamped, _zoom.value)) {
        _zoom.value = clamped;
      }
    });
  }

  void _onVerticalDragStart(DragStartDetails details) {
    _zoomAnimation.stop();
    _verticalOffset.stop();
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    final limit = _viewportSize?.height ?? 1000;
    _verticalOffset.value = photoPreviewFollowVerticalOffset(
      _verticalOffset.value,
      details.primaryDelta ?? 0,
    ).clamp(-limit, limit).toDouble();
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    switch (resolvePhotoPreviewVerticalGesture(
      offset: _verticalOffset.value,
      velocity: velocity,
    )) {
      case PhotoPreviewVerticalGesture.dismiss:
        unawaited(_dismissPreview());
      case PhotoPreviewVerticalGesture.showDetails:
        _springVerticalBack(velocity: velocity);
        _openDetails();
      case PhotoPreviewVerticalGesture.cancel:
        _springVerticalBack(velocity: velocity);
    }
  }

  void _onVerticalDragCancel() {
    _springVerticalBack();
  }

  Future<void> _dismissPreview() async {
    final popped = await Navigator.of(context).maybePop();
    if (!popped && mounted) _springVerticalBack();
  }

  void _springVerticalBack({double velocity = 0}) {
    if (!mounted) return;
    if (_verticalOffset.value == 0 && velocity == 0) return;
    if (photoPreviewMotionDisabled(context)) {
      _verticalOffset.value = 0;
      return;
    }
    _verticalOffset.animateWith(
      photoPreviewSpringBack(start: _verticalOffset.value, velocity: velocity),
    );
  }

  Widget _image(CameraFile file, {PreviewImage? preview}) {
    final saved = _savedPathFor(file);
    if (_isViewable(file) && saved != null) {
      return _SavedOriginal(
        key: ValueKey(file.id),
        path: saved,
        read: widget.readSavedPhoto,
        onSize: (size) => _reportSavedOriginalSize(saved, size),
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
    final hasThumbnail = widget.thumbnails.stateFor(file).bytes != null;
    final fadeDuration = photoPreviewMotionDuration(
      context,
      photoPreviewImageTransitionDuration,
    );
    Widget thumbnailFallback() => Semantics(
      container: true,
      image: true,
      label: '${file.name} $label',
      child: ExcludeSemantics(child: thumbnail),
    );
    return Image.memory(
      preview.bytes,
      key: file.format == CameraFileFormat.raw
          ? const ValueKey('raw-preview-image')
          : const ValueKey('compressed-preview-image'),
      fit: BoxFit.contain,
      semanticLabel: '${file.name} $label',
      frameBuilder: (context, child, frame, _) {
        if (frame == null) {
          return hasThumbnail ? thumbnailFallback() : child;
        }
        if (report != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted && ModalRoute.isCurrentOf(context) == true) {
              report(preview.source);
            }
          });
        }
        if (!hasThumbnail) return child;
        return PhotoPreviewFrameFade(
          key: ValueKey(
            'preview-frame-${file.id}-${preview.version}-${preview.source.name}',
          ),
          duration: fadeDuration,
          fallback: thumbnail,
          child: child,
        );
      },
      errorBuilder: (_, _, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(_previewFor(file), preview)) {
            setState(() => _forgetPreview(file));
            widget.thumbnails.loadForPreview(file);
            _syncHistogram();
            _syncImageSize();
          }
        });
        return thumbnail;
      },
    );
  }

  bool _isViewable(CameraFile file) =>
      file.format == CameraFileFormat.jpeg ||
      file.format == CameraFileFormat.png;

  String _downloadKey(CameraFile file) => previewDownloadFileKey(
    cameraId: widget.controller.cameraId ?? '',
    file: file,
  );

  bool _isConnected() => widget.isConnected?.call() ?? !widget.isDemo;

  PreviewDownloadStatus _downloadStatus(CameraFile file) {
    final key = _downloadKey(file);
    final local = _localStates[key];
    final localFailed = local?.phase == _LocalDownloadPhase.failed;
    return resolvePreviewDownloadStatus(
      file: file,
      cameraId: widget.controller.cameraId ?? '',
      jobs: _importedJobs,
      connected: _isConnected(),
      pending: _pending.contains(key),
      localQueued: local?.phase == _LocalDownloadPhase.queued,
      localSavedPath: local?.phase == _LocalDownloadPhase.saved
          ? local?.path
          : null,
      localError: localFailed ? local?.error ?? '导入失败' : null,
      localUnverified: localFailed && (local?.unverified ?? false),
    );
  }

  bool _canActOnFailure(PreviewDownloadStatus status) {
    final hasJobAction = status.job != null && widget.onRetryDownload != null;
    if (status.unverified) {
      return hasJobAction || (status.connected && widget.onImport != null);
    }
    return status.canRetry && (hasJobAction || widget.onImport != null);
  }

  bool _canDownloadCurrent(CameraFile file, PreviewDownloadStatus status) {
    if (status.isActive || status.isSaved) return false;
    if (_pending.contains(_downloadKey(file))) return false;
    if (status.phase == PreviewDownloadPhase.idle) {
      return status.canStart && widget.onImport != null;
    }
    return status.phase == PreviewDownloadPhase.failed &&
        _canActOnFailure(status);
  }

  Future<void> _downloadCurrent() async {
    if (_entries.isEmpty ||
        (widget.onImport == null && widget.onRetryDownload == null)) {
      return;
    }
    final file = _currentFile;
    final status = _downloadStatus(file);
    if (!_canDownloadCurrent(file, status)) return;
    final key = _downloadKey(file);
    if (_pending.contains(key)) return;
    setState(() {
      _pending.add(key);
      _localStates.remove(key);
    });
    try {
      final result =
          status.phase == PreviewDownloadPhase.failed &&
              status.job != null &&
              widget.onRetryDownload != null
          ? await widget.onRetryDownload!(file, status.job!)
          : await widget.onImport!([file]);
      if (!mounted) return;
      setState(() {
        _pending.remove(key);
        final next = _localStateFor(file, result);
        if (next == null) {
          _localStates.remove(key);
        } else {
          _localStates[key] = next;
        }
      });
      _syncHistogram();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _pending.remove(key);
        _localStates[key] = _LocalDownloadState.failed('$error');
      });
    } finally {
      _pending.remove(key);
    }
  }

  _LocalDownloadState? _localStateFor(
    CameraFile file,
    PreviewImportResult result,
  ) {
    final path = result.completed[file.id];
    if (path != null) return _LocalDownloadState.saved(path);
    final failure = result.failed[file.id];
    if (failure != null) {
      return _LocalDownloadState.failed(
        failure,
        unverified: result.unverified.contains(file.id),
      );
    }
    if (result.queued.contains(file.id)) {
      return const _LocalDownloadState.queued();
    }
    return null;
  }

  String _qualityLabel(CameraFile file) {
    if (_isViewable(file) && _savedPathFor(file) != null) return '本机原片';
    final raw = file.format == CameraFileFormat.raw;
    final preview = _previewFor(file);
    if (preview?.source == PreviewOrigin.pairedRaw) return '同拍 RAW 内嵌预览';
    if (preview != null) {
      return switch (preview.quality) {
        PreviewQuality.embeddedPreview => raw ? '内嵌预览 · 非原片' : '内嵌预览',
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

  Iterable<TransferJob> get _importedJobs =>
      widget.importedJobs?.call() ??
      _previews.jobs?.call() ??
      const <TransferJob>[];

  bool _entryIsSaved(GalleryEntry entry) {
    return _downloadStatus(entry.representative).isSaved;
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
    final motionDisabled = photoPreviewMotionDisabled(context);
    Widget content = KeyedSubtree(
      key: ValueKey(file.id),
      child: _image(file, preview: preview),
    );
    if (!motionDisabled) {
      content = AnimatedSwitcher(
        duration: photoPreviewImageTransitionDuration,
        switchInCurve: Curves.easeOut,
        switchOutCurve: Curves.easeIn,
        layoutBuilder: (currentChild, previousChildren) => Stack(
          fit: StackFit.expand,
          children: [...previousChildren, ?currentChild],
        ),
        child: content,
      );
      content = HeroMode(
        enabled: widget.hasVisibleThumbnail?.call(file) == true,
        child: Hero(tag: photoPreviewHeroTag(file.id), child: content),
      );
    }
    return InteractiveViewer(
      transformationController: _zoom,
      minScale: 1.0,
      maxScale: _viewportSize == null
          ? photoPreviewMaxZoom
          : _zoomLimit(_viewportSize!),
      panEnabled: _zoomed,
      child: Listener(
        onPointerDown: (_) => _zoomAnimation.stop(),
        child: SizedBox.expand(child: content),
      ),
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
            minimumSize: const Size.square(44),
            backgroundColor: Colors.black38,
            foregroundColor: Colors.white,
          ),
          icon: Icon(
            previous ? Icons.chevron_left : Icons.chevron_right,
            size: 20,
          ),
        ),
      ),
    );
  }

  Widget _viewer(
    BuildContext context,
    BoxConstraints constraints, {
    required bool landscape,
  }) {
    final viewport = constraints.biggest;
    _trackViewport(viewport);
    final hasPreviousDate = _dateTarget(previous: true) != null;
    final hasNextDate = _dateTarget(previous: false) != null;
    final canVerticalDrag = !_zoomed && !_detailsOpen;
    return PhotoPreviewCanvas(
      immersive: !_chromeVisible,
      overlay: [
        if (landscape && _chromeVisible)
          Positioned(
            left: 6,
            top: 8,
            child: _backButton(context, landscape: true),
          ),
        if (_chromeVisible && !_zoomed && _currentIndex > 0)
          _edgeButton(previous: true),
        if (_chromeVisible && !_zoomed && _currentIndex < _entries.length - 1)
          _edgeButton(previous: false),
        if (_chromeVisible && !_zoomed && (hasPreviousDate || hasNextDate))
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
        if (_chromeVisible)
          Align(
            alignment: Alignment.bottomRight,
            child: Padding(
              padding: const EdgeInsets.all(13),
              child: IconButton(
                tooltip: _zoomed ? '缩小查看' : '放大查看',
                onPressed: () => _toggleZoom(viewport),
                style: IconButton.styleFrom(
                  minimumSize: const Size.square(44),
                  backgroundColor: Colors.black38,
                  foregroundColor: Colors.white,
                ),
                icon: Icon(_zoomed ? Icons.zoom_out : Icons.zoom_in, size: 20),
              ),
            ),
          ),
      ],
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _detailsOpen ? null : _toggleChrome,
        onDoubleTapDown: _onDoubleTapDown,
        onDoubleTap: () => _onDoubleTap(viewport),
        onVerticalDragStart: canVerticalDrag ? _onVerticalDragStart : null,
        onVerticalDragUpdate: canVerticalDrag ? _onVerticalDragUpdate : null,
        onVerticalDragEnd: canVerticalDrag ? _onVerticalDragEnd : null,
        onVerticalDragCancel: canVerticalDrag ? _onVerticalDragCancel : null,
        child: AnimatedBuilder(
          animation: _verticalOffset,
          child: PageView.builder(
            controller: _pageController,
            physics: _zoomed
                ? const NeverScrollableScrollPhysics()
                : const ClampingScrollPhysics(),
            itemCount: _entries.length,
            onPageChanged: _onPageChanged,
            itemBuilder: (context, index) => _page(index),
          ),
          builder: (context, child) {
            final offset = _verticalOffset.value;
            if (offset.abs() < 0.01) return child!;
            final height = viewport.height <= 0 ? 1.0 : viewport.height;
            final opacity = (1 - offset.abs() / height * .55).clamp(.45, 1.0);
            return Transform.translate(
              offset: Offset(0, offset),
              child: Opacity(opacity: opacity, child: child),
            );
          },
        ),
      ),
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

  Widget _downloadAction(BuildContext context, {required double iconSize}) {
    if (_entries.isEmpty) return const SizedBox.shrink();
    final file = _currentFile;
    final status = _downloadStatus(file);
    final busy = _pending.contains(_downloadKey(file)) || status.isActive;
    final enabled = !busy && _canDownloadCurrent(file, status);
    final scheme = Theme.of(context).colorScheme;
    final Widget icon;
    if (busy) {
      icon = Icon(
        status.phase == PreviewDownloadPhase.queued
            ? Icons.schedule
            : Icons.sync,
      );
    } else if (status.isSaved) {
      icon = PrototypeIcon('saved', size: iconSize, color: scheme.primary);
    } else if (status.phase == PreviewDownloadPhase.failed) {
      icon = Icon(status.unverified ? Icons.verified_outlined : Icons.refresh);
    } else {
      icon = PrototypeIcon(
        'download',
        size: iconSize,
        color: enabled
            ? scheme.onSurface
            : scheme.onSurface.withValues(alpha: .38),
      );
    }
    return IconButton(
      key: photoPreviewDownloadKey,
      tooltip: status.actionTooltip,
      onPressed: enabled ? _downloadCurrent : null,
      disabledColor: status.isSaved || busy ? scheme.primary : null,
      icon: icon,
    );
  }

  Widget? _histogramChart({
    required double height,
    required String caption,
    bool compact = false,
    VoidCallback? onTap,
    Key? key,
  }) {
    final histogram = _histogram;
    final source = _histogramSource;
    if (!widget.controller.histogramVisible ||
        histogram == null ||
        source == null) {
      return null;
    }
    return PreviewHistogramSection(
      key: key,
      histogram: histogram,
      source: source,
      height: height,
      compact: compact,
      caption: caption,
      onTap: onTap,
    );
  }

  Widget _infoPanel(
    CameraFile file, {
    required bool landscape,
    Widget? header,
    Widget? footer,
  }) {
    return PhotoPreviewInfoPanel(
      key: photoPreviewInfoPanelKey,
      landscape: landscape,
      header: header,
      footer: footer,
      child: AnimatedBuilder(
        animation: widget.thumbnails,
        builder: (context, _) {
          final theme = Theme.of(context);
          final scheme = theme.colorScheme;
          final mutedStyle = theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          );
          final status = _downloadStatus(file);
          final key = _downloadKey(file);
          final failed = status.phase == PreviewDownloadPhase.failed;
          final retryEnabled =
              failed && !_pending.contains(key) && _canActOnFailure(status);
          final size = file.byteLength > 0 ? _sizeLabel(file.byteLength) : null;
          final quality = _qualityLabel(file);
          final histogram = _histogramChart(
            key: previewHistogramSectionKey,
            height: landscape ? 87 : 48,
            compact: !landscape,
            caption: quality,
            onTap: _openDetails,
          );
          final source = Text(
            quality,
            key: photoPreviewSourceKey,
            textAlign: TextAlign.end,
            style: mutedStyle,
          );
          final members = _currentEntry.members;
          final showStatus =
              status.phase != PreviewDownloadPhase.idle || !status.connected;
          return Column(
            key: photoPreviewMetadataKey,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                key: showStatus ? null : photoPreviewDownloadStatusKey,
                value: showStatus ? null : status.statusLabel,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Row(
                    children: [
                      Flexible(
                        flex: 3,
                        child: members.length > 1
                            ? PhotoPreviewFormatTabs(
                                members: members,
                                current: file,
                                onSelected: _loadPreview,
                              )
                            : Text(
                                cameraFormatLabel(file.format),
                                style: mutedStyle?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: landscape
                            ? Text(
                                size ?? '',
                                textAlign: TextAlign.end,
                                style: mutedStyle,
                              )
                            : Wrap(
                                alignment: WrapAlignment.end,
                                spacing: 3,
                                children: [
                                  source,
                                  if (size != null)
                                    Text('· $size', style: mutedStyle),
                                ],
                              ),
                      ),
                    ],
                  ),
                ),
              ),
              Divider(height: 1, thickness: 1, color: scheme.outlineVariant),
              SizedBox(height: landscape ? 15 : 12),
              Listener(
                onPointerDown: _onInfoPointerDown,
                onPointerUp: _onInfoPointerUp,
                onPointerCancel: _onInfoPointerCancel,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight: !landscape && widget.controller.histogramVisible
                        ? 48
                        : 0,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_metadata?.exposureSummaryLabels.isNotEmpty ??
                                false) ...[
                              PhotoExposureSummary(
                                key: photoExposureSummaryKey,
                                metadata: _metadata,
                                onTap: _openDetails,
                              ),
                              SizedBox(height: landscape ? 8 : 5),
                            ],
                            Text(
                              photoPreviewCaptureTimeLabel(file),
                              style: mutedStyle,
                            ),
                          ],
                        ),
                      ),
                      if (!landscape && histogram != null) ...[
                        const SizedBox(width: 18),
                        SizedBox(width: 106, child: histogram),
                      ],
                    ],
                  ),
                ),
              ),
              if (landscape) ...[
                if (histogram != null) ...[
                  const SizedBox(height: 17),
                  KeyedSubtree(key: photoPreviewSourceKey, child: histogram),
                ] else ...[
                  const SizedBox(height: 7),
                  source,
                ],
              ],
              if (showStatus) ...[
                const SizedBox(height: 8),
                Text(
                  status.statusLabel,
                  key: photoPreviewDownloadStatusKey,
                  style: mutedStyle?.copyWith(
                    color: failed ? scheme.error : scheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (_savedPathFor(file) case final savedPath?) ...[
                const SizedBox(height: 4),
                Text(
                  '保存位置：$savedPath',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: mutedStyle,
                ),
              ],
              if (failed)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: photoPreviewRetryKey,
                    onPressed: retryEnabled ? _downloadCurrent : null,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    icon: Icon(
                      status.unverified
                          ? Icons.verified_outlined
                          : Icons.refresh,
                      size: 18,
                    ),
                    label: Text(status.unverified ? '重新核验' : '重试下载'),
                  ),
                ),
              if (widget.controller.persistenceError != null)
                TextButton(
                  onPressed: widget.controller.preferences.retry,
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  child: const Text('显示设置保存失败，点击重试'),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _body(BuildContext context, BoxConstraints constraints) {
    final theme = Theme.of(context);
    final landscape = isPhotoPreviewLandscape(constraints);
    final file = _entries.isEmpty ? null : _currentFile;
    final showDetails = file != null && _detailsOpen;
    final modalOpen = showDetails || _settingsOpen;
    final filmstrip = file != null && widget.controller.filmstripVisible
        ? Visibility(
            key: const ValueKey('preview-filmstrip-visibility'),
            visible: _chromeVisible,
            maintainState: true,
            child: PhotoPreviewFilmstrip(
              entries: _entries,
              currentIndex: _currentIndex,
              size: widget.controller.filmstripSize,
              landscape: landscape,
              thumbnails: widget.thumbnails,
              selectionFor: widget.controller.selectionFor,
              isSaved: _entryIsSaved,
              onSelected: _selectFromFilmstrip,
            ),
          )
        : null;
    final header = _chromeVisible
        ? _header(context, file, landscape: landscape)
        : null;
    final footer = _chromeVisible
        ? PhotoPreviewSelectionFooter(
            selection: widget.controller.selection,
            entry: file == null ? null : _currentEntry,
            landscape: landscape,
          )
        : null;
    final base = ColoredBox(
      color: !_chromeVisible
          ? Colors.black
          : landscape
          ? photoPreviewCanvasColor
          : theme.scaffoldBackgroundColor,
      child: SafeArea(
        bottom: _chromeVisible,
        child: PhotoPreviewLayout(
          key: _layoutKey,
          landscape: landscape,
          header: landscape ? null : header,
          canvas: file == null
              ? PhotoPreviewCanvas(
                  overlay: [
                    if (landscape && _chromeVisible)
                      Positioned(
                        left: 6,
                        top: 8,
                        child: _backButton(context, landscape: true),
                      ),
                  ],
                  child: const Center(
                    child: Text(
                      '没有符合筛选条件的文件',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                )
              : LayoutBuilder(
                  key: _canvasKey,
                  builder: (context, constraints) =>
                      _viewer(context, constraints, landscape: landscape),
                ),
          filmstrip: filmstrip,
          panel: landscape && showDetails && _chromeVisible
              ? const SizedBox.shrink()
              : !_chromeVisible
              ? null
              : file == null
              ? (landscape
                    ? PhotoPreviewInfoPanel(
                        landscape: true,
                        header: header,
                        footer: footer,
                        child: const SizedBox.shrink(),
                      )
                    : null)
              : _infoPanel(
                  file,
                  landscape: landscape,
                  header: landscape ? header : null,
                  footer: landscape
                      ? Padding(
                          padding: const EdgeInsets.fromLTRB(18, 0, 6, 8),
                          child: footer,
                        )
                      : null,
                ),
          footer: landscape ? null : footer,
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeFocus(
          excluding: modalOpen,
          child: ExcludeSemantics(
            excluding: modalOpen,
            child: IgnorePointer(ignoring: modalOpen, child: base),
          ),
        ),
        if (modalOpen) ...[
          ModalBarrier(
            color: const Color(0x55000000),
            dismissible: true,
            onDismiss: _settingsOpen ? _closeSettings : _closeDetails,
            semanticsLabel: MaterialLocalizations.of(context)
                .modalBarrierDismissLabel,
          ),
          SafeArea(
            top: false,
            bottom: false,
            child: Align(
              alignment: landscape
                  ? Alignment.centerRight
                  : Alignment.bottomCenter,
              child: SizedBox(
                width: landscape ? (showDetails ? 360 : 350) : double.infinity,
                height: landscape ? double.infinity : null,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: constraints.maxHeight * (landscape ? 1 : .88),
                  ),
                  child: FocusScope(
                    autofocus: true,
                    child: Listener(
                      behavior: HitTestBehavior.opaque,
                      child: showDetails
                          ? _detailsPanel(file, landscape: landscape)
                          : PhotoPreviewSettings(
                              controller: widget.controller,
                              brightness: theme.brightness,
                              onBrightnessChanged: (brightness) => setState(
                                () => _previewBrightness = brightness,
                              ),
                              onClose: _closeSettings,
                              onOpenGallerySettings: () =>
                                  _openGallerySettings(context),
                              landscape: landscape,
                            ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _detailsPanel(CameraFile file, {required bool landscape}) {
    return PhotoDetailsPanel(
      data: _detailsData(file),
      landscape: landscape,
      borderRadius: landscape
          ? const BorderRadius.horizontal(left: Radius.circular(16))
          : const BorderRadius.vertical(top: Radius.circular(22)),
      histogram: _histogramChart(height: 105, caption: _qualityLabel(file)),
      onClose: _closeDetails,
    );
  }

  Widget _backButton(BuildContext context, {bool landscape = false}) {
    return IconButton(
      tooltip: landscape
          ? '返回图库'
          : MaterialLocalizations.of(context).backButtonTooltip,
      onPressed: () => Navigator.of(context).maybePop(),
      style: landscape
          ? IconButton.styleFrom(
              minimumSize: const Size.square(44),
              backgroundColor: Colors.black54,
              foregroundColor: Colors.white,
            )
          : null,
      icon: PrototypeIcon(
        'back',
        size: 23,
        color: landscape
            ? Colors.white
            : Theme.of(context).colorScheme.onSurface,
      ),
    );
  }

  Widget _header(
    BuildContext context,
    CameraFile? file, {
    required bool landscape,
  }) {
    final theme = Theme.of(context);
    final iconSize = landscape ? 20.0 : 23.0;
    final title = PhotoPreviewTitle(
      fileName: file?.name ?? '文件预览',
      position: file == null
          ? null
          : '${_currentIndex + 1} / ${_entries.length}',
      landscape: landscape,
    );
    final actions = [
      if (file != null) _downloadAction(context, iconSize: iconSize),
      if (file != null)
        IconButton(
          key: photoPreviewDetailsButtonKey,
          tooltip: '拍摄详情',
          onPressed: _openDetails,
          icon: PrototypeIcon(
            'info',
            size: iconSize,
            color: theme.colorScheme.onSurface,
          ),
        ),
      IconButton(
        tooltip: '显示设置',
        onPressed: () => setState(() => _settingsOpen = true),
        icon: PrototypeIcon(
          'options',
          size: iconSize,
          color: theme.colorScheme.onSurface,
        ),
      ),
    ];
    final actionStyle = IconButton.styleFrom(
      iconSize: landscape ? 19 : 22,
      minimumSize: const Size.square(44),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.standard,
    );
    return IconButtonTheme(
      data: IconButtonThemeData(style: actionStyle),
      child: landscape
          ? Padding(
              padding: const EdgeInsets.fromLTRB(18, 10, 6, 0),
              child: Row(
                children: [
                  Expanded(child: title),
                  ...actions,
                ],
              ),
            )
          : SizedBox(
              height: 54,
              child: AppBar(
                primary: false,
                automaticallyImplyLeading: false,
                backgroundColor: theme.scaffoldBackgroundColor,
                foregroundColor: theme.colorScheme.onSurface,
                surfaceTintColor: Colors.transparent,
                scrolledUnderElevation: 0,
                toolbarHeight: 54,
                leadingWidth: 52,
                titleSpacing: 0,
                leading: _backButton(context),
                title: title,
                actions: actions,
                actionsPadding: const EdgeInsets.only(right: 8),
              ),
            ),
    );
  }

  void _closeSettings() => setState(() => _settingsOpen = false);

  void _openGallerySettings(BuildContext context) {
    _closeSettings();
    showGalleryDisplaySheet(context, controller: widget.controller);
  }

  @override
  Widget build(BuildContext context) {
    final theme = switch (_previewBrightness) {
      Brightness.dark => AppTheme.dark,
      Brightness.light => AppTheme.light,
      null => Theme.of(context),
    };
    return PopScope<void>(
      canPop: !_detailsOpen && !_settingsOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_settingsOpen) {
          _closeSettings();
        } else if (_detailsOpen) {
          _closeDetails();
        }
      },
      child: Theme(
        data: theme,
        child: Scaffold(
          backgroundColor: AppTheme.photoCanvas,
          body: LayoutBuilder(builder: _body),
        ),
      ),
    );
  }
}

enum _LocalDownloadPhase { queued, saved, failed }

final class _LocalDownloadState {
  const _LocalDownloadState._({
    required this.phase,
    this.path,
    this.error,
    this.unverified = false,
  });

  const _LocalDownloadState.queued()
    : this._(phase: _LocalDownloadPhase.queued);

  const _LocalDownloadState.saved(String path)
    : this._(phase: _LocalDownloadPhase.saved, path: path);

  const _LocalDownloadState.failed(String error, {bool unverified = false})
    : this._(
        phase: _LocalDownloadPhase.failed,
        error: error,
        unverified: unverified,
      );

  final _LocalDownloadPhase phase;
  final String? path;
  final String? error;
  final bool unverified;
}

class _SavedOriginal extends StatefulWidget {
  const _SavedOriginal({
    required this.path,
    required this.read,
    required this.fallback,
    required this.onSize,
    super.key,
  });

  final String path;
  final Future<Uint8List> Function(String path)? read;
  final Widget fallback;
  final ValueChanged<Size> onSize;

  @override
  State<_SavedOriginal> createState() => _SavedOriginalState();
}

class _SavedOriginalState extends State<_SavedOriginal> {
  Future<Uint8List>? _bytes;
  ImageStream? _fileStream;
  ImageStreamListener? _fileListener;
  Size? _reportedSize;

  @override
  void didUpdateWidget(_SavedOriginal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) {
      _bytes = null;
      _reportedSize = null;
      _stopFileProbe();
      if (widget.read == null) _probeFileSize();
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.read == null) _probeFileSize();
  }

  @override
  void dispose() {
    _stopFileProbe();
    super.dispose();
  }

  void _stopFileProbe() {
    final stream = _fileStream;
    final listener = _fileListener;
    if (stream != null && listener != null) {
      stream.removeListener(listener);
    }
    _fileStream = null;
    _fileListener = null;
  }

  void _probeFileSize() {
    _stopFileProbe();
    final stream = FileImage(File(widget.path))
        .resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, _) {
      _reportSize(
        Size(info.image.width.toDouble(), info.image.height.toDouble()),
      );
    }, onError: (_, _) {});
    _fileStream = stream;
    _fileListener = listener;
    stream.addListener(listener);
  }

  void _reportSize(Size size) {
    if (_reportedSize == size) return;
    _reportedSize = size;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onSize(size);
    });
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
        final size = savedOriginalDisplaySize(snapshot.data!);
        if (size != null) _reportSize(size);
        return SavedPhoto.bytes(
          snapshot.data!,
          filename: widget.path,
          errorBuilder: (_, _, _) => widget.fallback,
        );
      },
    );
  }
}

Size? savedOriginalDisplaySize(Uint8List bytes) {
  final header = inspectPreview(bytes);
  if (header == null || header.width <= 0 || header.height <= 0) return null;
  var width = header.width;
  var height = header.height;
  final orientation = switch (header.format) {
    CameraFileFormat.jpeg => readExifOrientationOrNull(bytes) ?? 1,
    CameraFileFormat.png => readPngOrientation(bytes),
    _ => 1,
  };
  if (orientation >= 5 && orientation <= 8) {
    final swapped = width;
    width = height;
    height = swapped;
  }
  return Size(width.toDouble(), height.toDouble());
}
