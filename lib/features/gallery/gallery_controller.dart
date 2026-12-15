import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import '../../data/local/gallery_preferences.dart';
import '../../domain/ports/camera_adapter.dart';
import '../../data/dev_log.dart';
import 'gallery_selection.dart';

final class GalleryFormatFilter {
  const GalleryFormatFilter({required this.format, required this.count});

  final CameraFileFormat? format;
  final int count;

  String get label => switch (format) {
    null => '全部',
    CameraFileFormat.raw => 'RAW',
    CameraFileFormat.jpeg => 'JPEG',
    CameraFileFormat.png => 'PNG',
    CameraFileFormat.mp4 => 'MP4',
    CameraFileFormat.avchd => 'AVCHD',
    CameraFileFormat.other => '其他',
  };
}

final class GalleryDateFilter {
  const GalleryDateFilter({required this.key, required this.count});
  final String? key;
  final int count;
  String get label => key == null
      ? '全部日期'
      : key == 'unknown'
      ? '未知日期'
      : key!;
}

String? cameraDateKey(CameraFile file) {
  final date = file.capturedAt;
  if (date == null) return null;
  return '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
}

String galleryEntryDateKey(GalleryEntry entry) =>
    cameraDateKey(entry.representative) ?? 'unknown';

// Compare the recorded calendar fields even when only some timestamps carry Z.
int? _cameraClock(DateTime? date) => date == null
    ? null
    : DateTime.utc(
        date.year,
        date.month,
        date.day,
        date.hour,
        date.minute,
        date.second,
        date.millisecond,
        date.microsecond,
      ).microsecondsSinceEpoch;

final class GalleryController extends ChangeNotifier {
  GalleryController({
    required this._adapter,
    this.cameraId,
    GalleryPreferences? preferences,
    GallerySelection? selection,
    List<CameraFile>? initialFiles,
    bool autoLoad = true,
    this.usePreferencesDate = true,
    this.fixedDate,
    CameraFileFormat? initialFormat,
  }) : preferences = preferences ?? GalleryPreferences.shared,
       selection = selection ?? GallerySelection(),
       _ownsSelection = selection == null,
       _activeFormat = initialFormat {
    this.preferences.addListener(_preferencesChanged);
    this.selection.addListener(_selectionChanged);
    if (initialFiles != null) {
      // A date page receives only its cached subset. Treat it as partial so
      // selections made on other dates remain intact.
      _replaceAll(initialFiles, complete: false);
      _isLoading = false;
    } else if (autoLoad) {
      loadFiles();
    }
  }

  final GalleryPreferences preferences;
  final String? cameraId;
  final GallerySelection selection;
  final bool _ownsSelection;
  final bool usePreferencesDate;
  String? fixedDate;
  final _identities = <String, String>{};
  Map<(String, DateTime), CameraFile?>? _rawByCapture;

  CameraFile? pairedRawFor(CameraFile jpeg) {
    final capturedAt = jpeg.capturedAt;
    final identity = _identities[jpeg.id];
    final current = _byId[jpeg.id];
    if (jpeg.format != CameraFileFormat.jpeg ||
        capturedAt == null ||
        identity == null ||
        jpeg.directory?.trim().isNotEmpty != true ||
        jpeg.thumbnailKey?.isNotEmpty != true ||
        current == null ||
        current.format != jpeg.format ||
        current.byteLength != jpeg.byteLength ||
        current.thumbnailKey != jpeg.thumbnailKey ||
        current.capturedAt != capturedAt ||
        current.directory != jpeg.directory ||
        current.name != jpeg.name) {
      return null;
    }
    final index = _rawByCapture ??= _indexRawFiles();
    return index[(identity, capturedAt.toUtc())];
  }

  Map<(String, DateTime), CameraFile?> _indexRawFiles() {
    final index = <(String, DateTime), CameraFile?>{};
    for (final file in _files) {
      final capturedAt = file.capturedAt;
      if (file.format != CameraFileFormat.raw ||
          capturedAt == null ||
          file.directory?.trim().isNotEmpty != true) {
        continue;
      }
      final key = (_identities[file.id]!, capturedAt.toUtc());
      final ambiguous = index.containsKey(key);
      index[key] = ambiguous || file.thumbnailKey?.isNotEmpty != true
          ? null
          : file;
    }
    return index;
  }

  void _preferencesChanged() {
    _invalidateView();
    if (!_isDisposed) notifyListeners();
  }

  bool get mergeRawJpeg => preferences.mergeRawJpeg;
  void setMergeRawJpeg(bool value) => preferences.setMergeRawJpeg(value);
  String? get selectedDate => usePreferencesDate
      ? (preferences.dateCameraId == cameraId ? preferences.selectedDate : null)
      : fixedDate;
  void selectDate(String? value) {
    if (_isDisposed) return;
    if (!usePreferencesDate) {
      if (fixedDate == value) return;
      fixedDate = value;
      _invalidateView();
      notifyListeners();
      return;
    }
    preferences.setSelectedDate(value, cameraId: cameraId);
  }

  GalleryTimeOrder get timeOrder => preferences.timeOrder;
  void setTimeOrder(GalleryTimeOrder value) {
    if (_isDisposed || preferences.timeOrder == value) return;
    preferences.setTimeOrder(value);
    // Scan direction follows the sort order. When the enumeration is still
    // incomplete, restart it in the new direction so the next pages match what
    // the user asked for. Once the full set is loaded, re-sorting in place is
    // enough (and avoids re-enumerating the whole card).
    if (isLoading || hasMore) loadFiles();
  }

  int get pageSize => preferences.pageSize;
  void setPageSize(int value) => preferences.setPageSize(value);

  bool get filmstripVisible => preferences.filmstripVisible;
  void setFilmstripVisible(bool value) =>
      preferences.setFilmstripVisible(value);
  FilmstripSize get filmstripSize => preferences.filmstripSize;
  void setFilmstripSize(FilmstripSize value) =>
      preferences.setFilmstripSize(value);
  bool get histogramVisible => preferences.histogramVisible;
  void setHistogramVisible(bool value) =>
      preferences.setHistogramVisible(value);

  Object? get persistenceError => preferences.error;

  List<GalleryEntry>? _entries;

  void _invalidateView() {
    _rawByCapture = null;
    _visibleFiles = null;
    _entries = null;
  }

  List<GalleryEntry> get visibleEntries => _entries ??= galleryEntries(
    files: visibleFiles,
    identities: _identities,
    merge: mergeRawJpeg,
  );

  /// true = all, false = none, null = a partially selected merged entry.
  bool? selectionFor(GalleryEntry entry) => selection.selectionFor(entry);

  void toggleEntrySelection(GalleryEntry entry) => selection.toggleEntry(entry);

  bool removeFile(String id, {String? sourceVersion}) {
    if (_isDisposed) return false;
    final file = _byId[id];
    if (file == null) return false;
    if (sourceVersion != null && sourceVersion != file.thumbnailKey) {
      return false;
    }
    _invalidateView();
    _byId.remove(id);
    _identities.remove(id);
    selection.remove(id);
    notifyListeners();
    return true;
  }

  bool allSelectedForDate(String date) {
    final entries = visibleEntries
        .where((entry) => galleryEntryDateKey(entry) == date)
        .toList(growable: false);
    return entries.isNotEmpty &&
        entries.every((entry) => selection.selectionFor(entry) == true);
  }

  void toggleDateSelection(String date) {
    final entries = visibleEntries
        .where((entry) => galleryEntryDateKey(entry) == date)
        .toList(growable: false);
    if (entries.isEmpty) return;
    selection.setSelected(
      [for (final entry in entries) ...entry.members],
      selected: !entries.every(
        (entry) => selection.selectionFor(entry) == true,
      ),
    );
  }

  /// Members with the same photo filename key, even when the gallery is split or
  /// format-filtered. Inspecting these does not add hidden files to selection.
  List<CameraFile> membersFor(GalleryEntry entry) => List.unmodifiable(
    _files.where((file) => _identities[file.id] == entry.identity),
  );

  Set<String> get selectedFileIds => selection.ids;
  List<CameraFile> get selectedFiles {
    final loaded = _files.map((f) => f.id).toSet();
    return List.unmodifiable([
      ..._files.where(isSelected),
      ...selection.snapshots.where(
        (f) => selection.contains(f.id) && !loaded.contains(f.id),
      ),
    ]);
  }

  final CameraAdapter _adapter;
  final _byId = <String, CameraFile>{};
  Iterable<CameraFile> get _files => _byId.values;
  String? _nextCursor;
  final _seenCursors = <String>{};
  bool _isLoadingMore = false;
  Object? _loadMoreError;
  CameraFileFormat? _activeFormat;
  bool _isLoading = true;
  Object? _loadError;
  int _requestGeneration = 0;
  bool _isDisposed = false;
  final _scanClock = Stopwatch();
  bool _hasDate = false;
  bool _hasImage = false;
  int _pageIndex = 0;
  DiagnosticContext _diagnostic = const DiagnosticContext();

  void _recordTime(String event) {
    final diagnosticEvent = switch (event) {
      'firstImage' => DiagnosticEvents.galleryScanFirstImage,
      'firstDate' => DiagnosticEvents.galleryScanFirstDate,
      'complete' => DiagnosticEvents.galleryScanCompleted,
      _ => DiagnosticEvents.galleryScanInterrupted,
    };
    assert(
      devLog(
        () => DiagnosticEvent(
          event: diagnosticEvent,
          context: _diagnostic,
          duration: _scanClock.elapsed,
          fields: {
            'scanned': scannedCount,
            'items': scannedCount,
            'page': _pageIndex,
            'has_more': hasMore,
          },
        ),
      ),
    );
  }

  void recordVisibleImage(CameraFile file) {
    if (_isDisposed || _hasImage || !identical(_byId[file.id], file)) return;
    _hasImage = true;
    _recordTime('firstImage');
  }

  List<CameraFile>? _visibleFiles;
  List<CameraFile> get visibleFiles => _visibleFiles ??= _filterAndSort();

  List<CameraFile> _filterAndSort() {
    final files = [
      for (final (index, file) in _files.indexed)
        if ((_activeFormat == null || file.format == _activeFormat) &&
            (selectedDate == null ||
                (cameraDateKey(file) ?? 'unknown') == selectedDate))
          (index: index, file: file, clock: _cameraClock(file.capturedAt)),
    ];
    files.sort((a, b) {
      final first = a.clock;
      final second = b.clock;
      // Keep camera order for ties, including all undated files.
      if (first == second) return a.index.compareTo(b.index);
      if (first == null) return 1;
      if (second == null) return -1;
      return timeOrder == GalleryTimeOrder.newestFirst
          ? second.compareTo(first)
          : first.compareTo(second);
    });
    return List.unmodifiable(files.map((item) => item.file));
  }

  List<GalleryDateFilter> get dateFilters {
    final counts = <String, int>{};
    var total = 0;
    for (final file in _files) {
      if (_activeFormat != null && file.format != _activeFormat) continue;
      total++;
      final key = cameraDateKey(file) ?? 'unknown';
      counts.update(key, (count) => count + 1, ifAbsent: () => 1);
    }
    final dates = counts.keys.where((key) => key != 'unknown').toList()
      ..sort((a, b) => b.compareTo(a));
    return List.unmodifiable([
      GalleryDateFilter(key: null, count: total),
      for (final date in dates)
        GalleryDateFilter(key: date, count: counts[date]!),
      if (counts.containsKey('unknown'))
        GalleryDateFilter(key: 'unknown', count: counts['unknown']!),
    ]);
  }

  int get scannedCount => _files.length;

  String get scanStatus {
    final paused = loadError != null || loadMoreError != null;
    if (!paused && !isLoading && !hasMore) return '全库结果 · 共 $scannedCount 个文件';
    final state = paused ? '扫描暂停' : '扫描中';
    return '$state · 已扫描 $scannedCount 个文件，结果未完整';
  }

  List<GalleryFormatFilter> get filters {
    final counts = <CameraFileFormat, int>{};
    for (final file in _files) {
      counts.update(file.format, (count) => count + 1, ifAbsent: () => 1);
    }

    const order = [
      CameraFileFormat.jpeg,
      CameraFileFormat.raw,
      CameraFileFormat.png,
      CameraFileFormat.mp4,
      CameraFileFormat.avchd,
      CameraFileFormat.other,
    ];
    return [
      GalleryFormatFilter(format: null, count: _files.length),
      for (final format in order)
        if (counts.containsKey(format))
          GalleryFormatFilter(format: format, count: counts[format]!),
    ];
  }

  CameraFileFormat? get activeFormat => _activeFormat;
  bool get isLoading => _isLoading;
  bool get hasMore => _nextCursor != null;
  bool get isLoadingMore => _isLoadingMore;
  Object? get loadMoreError => _loadMoreError;
  Object? get loadError => _loadError;
  int get selectedCount => selection.count;
  bool isSelected(CameraFile file) => selection.isSelected(file);

  void _selectionChanged() {
    if (!_isDisposed) notifyListeners();
  }

  void interruptScan() {
    if (_isDisposed || (!isLoading && !hasMore)) return;
    _requestGeneration++;
    _isLoading = false;
    _isLoadingMore = false;
    _nextCursor = null;
    _loadMoreError = StateError('相机连接中断');
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.galleryScanInterrupted,
          status: DiagnosticStatus.cancelled,
          level: DiagnosticLogLevel.warning,
          context: _diagnostic,
          duration: _scanClock.elapsed,
          fields: {'scanned': scannedCount, 'page': _pageIndex},
        ),
      ),
    );
    notifyListeners();
  }

  Future<void> loadFiles() async {
    if (_isDisposed) return;

    _scanClock
      ..reset()
      ..start();
    final pageWatch = Stopwatch();
    _hasDate = false;
    _hasImage = false;
    _pageIndex = 0;
    _diagnostic = DiagnosticContext(
      operationId: DiagnosticIds.create('gallery'),
      scanId: DiagnosticIds.create('scan'),
    );
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.galleryScanStarted,
          context: _diagnostic,
          fields: {
            'page_size': pageSize,
            'newest_first': timeOrder == GalleryTimeOrder.newestFirst,
          },
        ),
      ),
    );
    final requestGeneration = ++_requestGeneration;
    _isLoading = true;
    _loadError = null;
    _invalidateView();
    _byId.clear();
    _identities.clear();
    _nextCursor = null;
    _seenCursors.clear();
    _isLoadingMore = false;
    _loadMoreError = null;
    notifyListeners();
    try {
      await preferences.ready;
      if (!_isCurrentRequest(requestGeneration)) return;
      pageWatch.start();
      final page = await _adapter.listFiles(
        newestFirst: timeOrder == GalleryTimeOrder.newestFirst,
      );
      if (!_isCurrentRequest(requestGeneration)) return;
      _acceptPage(page.items, page.nextCursor);
      _pageIndex++;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.galleryPageLoaded,
            context: _diagnostic,
            duration: pageWatch.elapsed,
            fields: {
              'page': _pageIndex,
              'items': page.items.length,
              'scanned': scannedCount,
              'has_more': page.nextCursor != null,
              'page_size': pageSize,
              'newest_first': timeOrder == GalleryTimeOrder.newestFirst,
            },
          ),
        ),
      );
    } catch (error, stack) {
      if (!_isCurrentRequest(requestGeneration)) return;
      _loadError = error;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.galleryPageFailed,
            status: error is TimeoutException
                ? DiagnosticStatus.timeout
                : DiagnosticStatus.error,
            level: DiagnosticLogLevel.error,
            context: _diagnostic,
            duration: pageWatch.elapsed,
            fields: {'page': _pageIndex + 1, 'scanned': scannedCount},
            error: DiagnosticError.from(
              error,
              stack,
              stage: 'gallery_first_page',
            ),
          ),
        ),
      );
    } finally {
      if (_isCurrentRequest(requestGeneration)) {
        _isLoading = false;
        notifyListeners();
        if (_isCurrentRequest(requestGeneration) && hasMore) {
          unawaited(loadMoreFiles());
        }
      }
    }
  }

  void _acceptPage(
    List<CameraFile> items,
    String? nextCursor, {
    bool stopped = false,
  }) {
    _invalidateView();
    _nextCursor = stopped ? null : nextCursor;
    if (!stopped && nextCursor != null) _seenCursors.add(nextCursor);
    for (final file in items) {
      _byId[file.id] = file;
      _identities[file.id] = photoIdentity(file, cameraId: cameraId);
    }
    selection.reconcile(items, complete: false);
    if (stopped) return;
    if (!_hasDate && items.any((file) => file.capturedAt != null)) {
      _hasDate = true;
      _recordTime('firstDate');
    }
    if (!hasMore) {
      _recordTime('complete');
      selection.reconcile(_byId.values, complete: true);
    }
  }

  Future<void> loadMoreFiles() async {
    if (_isDisposed || _isLoading || _isLoadingMore || !hasMore) return;
    final generation = _requestGeneration;
    _isLoadingMore = true;
    _loadMoreError = null;
    notifyListeners();
    Stopwatch? pageWatch;
    try {
      while (_isCurrentRequest(generation) && hasMore) {
        final cursor = _nextCursor;
        final watch = pageWatch = Stopwatch()..start();
        final page = await _adapter.listFiles(
          cursor: cursor,
          newestFirst: timeOrder == GalleryTimeOrder.newestFirst,
        );
        if (!_isCurrentRequest(generation)) return;
        final repeatedCursor =
            page.nextCursor != null && _seenCursors.contains(page.nextCursor);
        _acceptPage(page.items, page.nextCursor, stopped: repeatedCursor);
        _pageIndex++;
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.galleryPageLoaded,
              context: _diagnostic,
              duration: watch.elapsed,
              fields: {
                'page': _pageIndex,
                'items': page.items.length,
                'scanned': scannedCount,
                'has_more': hasMore,
                'page_size': pageSize,
                'newest_first': timeOrder == GalleryTimeOrder.newestFirst,
                'cursor': cursor ?? 'start',
              },
            ),
          ),
        );
        if (repeatedCursor) {
          throw StateError('相机分页游标重复，已停止继续扫描');
        }
        if (hasMore) notifyListeners();
      }
    } catch (error, stack) {
      if (_isCurrentRequest(generation)) {
        _loadMoreError = error;
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.galleryPageFailed,
              status: error is TimeoutException
                  ? DiagnosticStatus.timeout
                  : DiagnosticStatus.error,
              level: DiagnosticLogLevel.error,
              context: _diagnostic,
              duration: pageWatch?.elapsed,
              fields: {'page': _pageIndex + 1, 'scanned': scannedCount},
              error: DiagnosticError.from(
                error,
                stack,
                stage: 'gallery_next_page',
              ),
            ),
          ),
        );
      }
    } finally {
      if (_isCurrentRequest(generation)) {
        _isLoadingMore = false;
        notifyListeners();
      }
    }
  }

  void selectFormat(CameraFileFormat? format) {
    if (_activeFormat == format) return;
    _invalidateView();
    _activeFormat = format;
    notifyListeners();
  }

  void toggleSelection(CameraFile file) => selection.toggleFile(file);

  void clearSelection() => selection.clear();

  /// Replaces the in-memory set with a complete metadata snapshot.
  ///
  /// Returns ids that disappeared so the screen can show a non-blocking notice.
  /// Selection is reconciled immediately, but scroll position and an open
  /// preview are preserved because this does not rebuild the route.
  Set<String> replaceFiles(List<CameraFile> files, {bool complete = true}) {
    if (_isDisposed) return const {};
    _requestGeneration++;
    _isLoading = false;
    _isLoadingMore = false;
    _nextCursor = null;
    _seenCursors.clear();
    _loadMoreError = null;
    _loadError = null;
    final previous = _byId.keys.toSet();
    _replaceAll(files, complete: complete);
    notifyListeners();
    return previous.difference(_byId.keys.toSet());
  }

  /// Merges updated metadata without interrupting gallery pagination.
  ///
  /// Existing ids keep their position, new ids are appended, and old ids are
  /// removed only when [complete] is true. Returns the removed ids so the
  /// screen can show a non-blocking deletion notice.
  Set<String> mergeFiles(List<CameraFile> files, {bool complete = false}) {
    if (_isDisposed) return const {};
    _invalidateView();
    final incoming = {for (final file in files) file.id: file};
    final removed = <String>{};
    if (complete) {
      for (final id in _byId.keys.toList()) {
        if (incoming.containsKey(id)) continue;
        _byId.remove(id);
        _identities.remove(id);
        removed.add(id);
      }
    }
    for (final file in files) {
      _byId[file.id] = file;
      _identities[file.id] = photoIdentity(file, cameraId: cameraId);
    }
    selection.reconcile(_byId.values, complete: complete);
    notifyListeners();
    return removed;
  }

  void _replaceAll(List<CameraFile> files, {required bool complete}) {
    _invalidateView();
    _byId.clear();
    _identities.clear();
    for (final file in files) {
      _byId[file.id] = file;
      _identities[file.id] = photoIdentity(file, cameraId: cameraId);
    }
    selection.reconcile(_byId.values, complete: complete);
  }

  bool _isCurrentRequest(int generation) =>
      !_isDisposed && generation == _requestGeneration;

  @override
  void dispose() {
    preferences.removeListener(_preferencesChanged);
    selection.removeListener(_selectionChanged);
    if (_ownsSelection) selection.dispose();
    _isDisposed = true;
    _requestGeneration++;
    super.dispose();
  }
}
