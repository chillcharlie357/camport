import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/models/photo_exif_metadata.dart';
import '../../domain/models/transfer_job.dart';
import '../../domain/ports/raw_preview_source.dart';
import '../../data/dev_log.dart';
import '../saved_photo.dart';
import 'camera_thumbnail.dart';
import 'format_filter_row.dart';
import 'gallery_controller.dart';
import 'gallery_selection_bar.dart';
import 'photo_details_panel.dart';
import 'photo_metadata_loader.dart';
import 'photo_preview_filmstrip.dart';
import 'photo_preview_layout.dart';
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
    this.loadCurrentPreview,
    this.onCurrentChanged,
    this.isDemo = true,
    this.onImport,
    this.readSavedPhoto,
    this.importedJobs,
    this.activity,
    this.computeHistogram,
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
  final Iterable<TransferJob> Function()? importedJobs;
  final Listenable? activity;

  /// Computes an RGB histogram for already-displayed encoded preview bytes.
  /// Defaults to a bounded background isolate calculation.
  final Future<PreviewHistogram?> Function(Uint8List)? computeHistogram;

  @override
  State<PhotoPreviewScreen> createState() => _PhotoPreviewScreenState();
}

class _PhotoPreviewScreenState extends State<PhotoPreviewScreen> {
  static const int _previewWarnMs = 2500;

  late final PageController _pageController;
  late List<GalleryEntry> _entries;
  late int _currentIndex;
  late String _memberId;
  final _zoom = TransformationController();
  bool _zoomed = false;

  late final PreviewService _previews;
  late final PhotoMetadataLoader _metadataLoader;
  bool _previewLoading = false;
  String? _loadedVersion;
  int _previewGeneration = 0;
  int _metadataGeneration = 0;
  PhotoExifMetadata? _metadata;
  bool _detailsOpen = false;
  Offset? _infoSwipeStart;
  ValueChanged<PreviewOrigin>? _firstFrame;
  int _prefetchGeneration = 0;
  bool _prefetchRunning = false;
  final _prefetchQueue = <CameraFile>[];
  final _previewCache = <String, PreviewImage>{};
  final Map<String, _MemberSaveState> _saveStates = {};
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
    _zoom.dispose();
    super.dispose();
  }

  GalleryEntry get _currentEntry => _entries[_currentIndex];

  void _activityChanged() {
    if (mounted) setState(() {});
  }

  void _thumbnailsChanged() {
    if (mounted) _syncHistogram();
  }

  ({String key, Uint8List bytes, PreviewOrigin source})?
  _displayedHistogramSource(CameraFile file) {
    final saved = _saveStates[file.id];
    if (_isViewable(file) &&
        saved?.status == _SaveStatus.saved &&
        saved?.path != null) {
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
    final metadataGeneration = ++_metadataGeneration;
    final cachedMetadata = isPhoto(file)
        ? _metadataLoader.cachedFor(file)
        : null;
    setState(() {
      _memberId = file.id;
      _previewLoading = cached == null;
      _loadedVersion = _previews.versionFor(file);
      _metadata = cachedMetadata;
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
    final state = _saveStates[file.id];
    if (state?.status != _SaveStatus.saved) return null;
    final path = state?.path?.trim();
    return path == null || path.isEmpty ? null : path;
  }

  PhotoDetailsData _detailsData(CameraFile file) {
    final state = _saveStates[file.id];
    final verifiedJob = state == null || state.status == _SaveStatus.idle
        ? _verifiedSavedJobFor(file)
        : null;
    final saveState = switch (state?.status) {
      null || _SaveStatus.idle =>
        verifiedJob == null
            ? PhotoDetailsSaveState.idle
            : PhotoDetailsSaveState.saved,
      _SaveStatus.saving => PhotoDetailsSaveState.saving,
      _SaveStatus.queued => PhotoDetailsSaveState.queued,
      _SaveStatus.saved => PhotoDetailsSaveState.saved,
      _SaveStatus.failed => PhotoDetailsSaveState.failed,
    };
    return PhotoDetailsData(
      file: file,
      metadata: _metadata,
      saveState: saveState,
      saveError: saveState == PhotoDetailsSaveState.failed
          ? state?.error
          : null,
      savedPath: _savedLocationFor(file),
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
    _zoom.value = Matrix4.identity();
    _currentIndex = index;
    if (_pageController.hasClients) _pageController.jumpToPage(index);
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
    final saved = _savedPathFor(file);
    if (_isViewable(file) && saved != null) {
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
          return Semantics(
            container: true,
            image: true,
            label: '${file.name} $label',
            child: ExcludeSemantics(child: thumbnail),
          );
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
            _syncHistogram();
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
    _syncHistogram();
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

  Iterable<TransferJob> get _importedJobs =>
      widget.importedJobs?.call() ??
      _previews.jobs?.call() ??
      const <TransferJob>[];

  bool _jobMarksSaved(CameraFile file, TransferJob job) {
    if (job.state != TransferState.completed ||
        job.publishState != PublishState.published ||
        (job.verification != null &&
            job.verification != PublicationStatus.matched) ||
        job.cameraId != (widget.controller.cameraId ?? '') ||
        job.cameraFileId != file.id ||
        job.totalBytes != file.byteLength) {
      return false;
    }
    if (job.sourceName != null && job.sourceName != file.name) return false;
    if (job.sourceVersion != null && job.sourceVersion != file.thumbnailKey) {
      return false;
    }
    if (job.sourceDirectory != null && job.sourceDirectory != file.directory) {
      return false;
    }
    if (job.sourceCapturedAt != null &&
        job.sourceCapturedAt!.toUtc() != file.capturedAt?.toUtc()) {
      return false;
    }
    return true;
  }

  bool _entryIsSaved(GalleryEntry entry) {
    final jobs = _importedJobs;
    for (final member in entry.members) {
      if (_saveStates[member.id]?.status == _SaveStatus.saved) return true;
      for (final job in jobs) {
        if (_jobMarksSaved(member, job)) return true;
      }
    }
    return false;
  }

  TransferJob? _verifiedSavedJobFor(CameraFile file) {
    for (final job in _importedJobs) {
      if (_jobMarksSaved(file, job) && job.destinationPath.trim().isNotEmpty) {
        return job;
      }
    }
    return null;
  }

  /// Actual saved location for the current original. Session save results win
  /// over durable verified queue records; neither is shown while unsaved.
  String? _savedLocationFor(CameraFile file) {
    final state = _saveStates[file.id];
    if (state != null && state.status != _SaveStatus.idle) {
      return _savedPathFor(file);
    }
    return _savedPathFor(file) ??
        _verifiedSavedJobFor(file)?.destinationPath.trim();
  }

  String _saveStatusLabel(CameraFile file) {
    final state = _saveStates[file.id];
    if (state == null || state.status == _SaveStatus.idle) {
      return _verifiedSavedJobFor(file) == null ? '' : '已保存原片';
    }
    return switch (state.status) {
      _SaveStatus.saving => '正在传输原片…',
      _SaveStatus.saved => '已保存原片',
      _SaveStatus.queued => '已加入导入队列 · 继续传输中',
      _SaveStatus.failed => '导入失败：${state.error ?? '未知错误'}',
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
    return PhotoPreviewCanvas(
      overlay: [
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
        Align(
          alignment: Alignment.bottomRight,
          child: Padding(
            padding: const EdgeInsets.all(13),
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
        ),
      ],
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
    return PhotoPreviewInfoPanel(
      key: photoPreviewInfoPanelKey,
      child: AnimatedBuilder(
        animation: widget.thumbnails,
        builder: (context, _) {
          final theme = Theme.of(context);
          final mutedStyle = theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Listener(
                onPointerDown: _onInfoPointerDown,
                onPointerUp: _onInfoPointerUp,
                onPointerCancel: _onInfoPointerCancel,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    PhotoPreviewMetadata(
                      fileName: file.name,
                      position: _currentIndex + 1,
                      total: _entries.length,
                      captureTime: photoPreviewCaptureTimeLabel(file),
                      format: cameraFormatLabel(file.format),
                      size: _sizeLabel(file.byteLength),
                      previewSource: _qualityLabel(file),
                    ),
                    if (_metadata?.exposureSummaryLabels.isNotEmpty ?? false)
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: PhotoExposureSummary(
                          key: photoExposureSummaryKey,
                          metadata: _metadata,
                          onTap: _openDetails,
                        ),
                      ),
                  ],
                ),
              ),
              if (members.length > 1) ...[
                const SizedBox(height: 12),
                PhotoPreviewFormatTabs(
                  members: members,
                  current: file,
                  onSelected: _loadPreview,
                ),
              ],
              if (widget.controller.histogramVisible &&
                  _histogram != null &&
                  _histogramSource != null) ...[
                const SizedBox(height: 12),
                PreviewHistogramSection(
                  key: previewHistogramSectionKey,
                  histogram: _histogram!,
                  source: _histogramSource!,
                ),
              ],
              if (_saveStatusLabel(file).isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(_saveStatusLabel(file), style: mutedStyle),
              ],
              if (_savedLocationFor(file) case final savedPath?) ...[
                const SizedBox(height: 4),
                Text(
                  '保存位置：$savedPath',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: mutedStyle,
                ),
              ],
              if (widget.controller.persistenceError != null)
                TextButton(
                  onPressed: widget.controller.preferences.retry,
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  child: const Text('显示设置保存失败，点击重试'),
                ),
              if (widget.onImport != null) ...[
                const SizedBox(height: 12),
                Text(
                  '将保存 ${members.length} 个文件 · 合计 ${_sizeLabel(_totalBytes(members))}',
                  style: mutedStyle,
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
                      style: mutedStyle,
                    ),
                  ),
              ],
              const SizedBox(height: 8),
              Text(
                widget.isDemo ? '未连接相机，无法导入原片。' : '只有选择导入时才传输原片。',
                style: mutedStyle,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _body(BuildContext context, BoxConstraints constraints) {
    if (_entries.isEmpty) {
      return const PhotoPreviewCanvas(
        child: Center(
          child: Text('没有符合筛选条件的文件', style: TextStyle(color: Colors.white)),
        ),
      );
    }
    final landscape = isPhotoPreviewLandscape(constraints);
    final file = _currentFile;
    final base = PhotoPreviewLayout(
      canvas: LayoutBuilder(builder: _viewer),
      filmstrip: widget.controller.filmstripVisible
          ? PhotoPreviewFilmstrip(
              entries: _entries,
              currentIndex: _currentIndex,
              size: widget.controller.filmstripSize,
              landscape: landscape,
              thumbnails: widget.thumbnails,
              selectionFor: widget.controller.selectionFor,
              isSaved: _entryIsSaved,
              onSelected: _selectFromFilmstrip,
            )
          : null,
      panel: _detailsOpen && landscape
          ? _detailsPanel(
              file,
              borderRadius: const BorderRadius.horizontal(
                left: Radius.circular(16),
              ),
            )
          : _infoPanel(file, _currentEntry.members),
    );
    if (!_detailsOpen || landscape) return base;
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(
          excluding: true,
          child: IgnorePointer(ignoring: true, child: base),
        ),
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _closeDetails,
            child: const ColoredBox(color: Colors.black54),
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: constraints.maxWidth,
              maxHeight: constraints.maxHeight * .88,
            ),
            child: Listener(
              behavior: HitTestBehavior.opaque,
              child: _detailsPanel(
                file,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(22),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _detailsPanel(
    CameraFile file, {
    required BorderRadiusGeometry borderRadius,
  }) {
    return PhotoDetailsPanel(
      data: _detailsData(file),
      borderRadius: borderRadius,
      onClose: _closeDetails,
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = _entries.isEmpty || !_currentEntry.isPhotoEntry
        ? '文件预览'
        : _currentFile.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
    return PopScope<void>(
      canPop: !_detailsOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _detailsOpen) _closeDetails();
      },
      child: Scaffold(
        backgroundColor: photoPreviewCanvasColor,
        appBar: AppBar(
          backgroundColor: photoPreviewCanvasColor,
          foregroundColor: Colors.white,
          title: Text(title, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              key: photoPreviewDetailsButtonKey,
              tooltip: '拍摄详情',
              onPressed: _entries.isEmpty || _detailsOpen ? null : _openDetails,
              icon: const Icon(Icons.info_outline),
            ),
            GalleryOverflowMenu(
              controller: widget.controller,
              isDemo: widget.isDemo,
              showFilmstripSettings: true,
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
