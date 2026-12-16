import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data/local/camera_metadata_repository.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/ports/camera_adapter.dart';
import '../../domain/ports/camera_metadata_source.dart';
import 'gallery_controller.dart';
import 'gallery_selection.dart';

/// Cache-first camera calendar state.
///
/// A complete snapshot is shown before the camera is contacted. A background
/// refresh replaces it only after a complete success. Without a snapshot, scan
/// progress is shown in memory and never persisted as a complete result.
final class CameraCalendarController extends ChangeNotifier {
  CameraCalendarController({
    required this.adapter,
    required this.cameraId,
    required this.store,
    this.isConnected,
    this.cachedOnly = false,
    GallerySelection? selection,
    DateTime Function()? now,
  }) : selection = selection ?? GallerySelection(),
       _ownsSelection = selection == null,
       _now = now ?? DateTime.now;

  final CameraAdapter adapter;
  final String? cameraId;
  final CameraMetadataStore store;
  final bool Function()? isConnected;
  final bool cachedOnly;
  final GallerySelection selection;
  final bool _ownsSelection;
  final DateTime Function() _now;

  final _files = <String, CameraFile>{};
  CameraFileFormat? _format;
  DateTime? _lastSync;
  Object? _error;
  Object? _persistenceError;
  bool _cacheLoaded = false;
  bool _hasComplete = false;
  bool _pendingVerification = false;
  bool _scanning = false;
  bool _stale = false;
  bool _disposed = false;
  bool _forceRequested = false;
  Object? _activeSession;
  Object? _displaySession;
  final _removedDuringScan = <String, String?>{};
  String? _sourceSignature;
  int _generation = 0;
  int _snapshotRevision = 0;
  Future<void>? _activeRefresh;
  Future<void>? _ready;

  Future<void> get ready => _ready ??= _initialize();

  List<CameraFile> get files => List<CameraFile>.unmodifiable(_files.values);
  bool get hasSnapshot => _hasComplete;
  bool get isPendingVerification => _pendingVerification;
  bool get isScanning => _scanning;
  bool get isStale => _stale;
  bool get cacheLoaded => _cacheLoaded;
  DateTime? get lastSync => _lastSync;
  Object? get error => _error;
  Object? get persistenceError => _persistenceError;
  int get snapshotRevision => _snapshotRevision;
  CameraFileFormat? get activeFormat => _format;
  String? get sourceSignature => _sourceSignature;
  Object? get session => _displaySession;

  Map<String, int> get countsByDay {
    final counts = <String, int>{};
    for (final file in _files.values) {
      if (_format != null && file.format != _format) continue;
      final key = cameraDateKey(file) ?? 'unknown';
      counts.update(key, (count) => count + 1, ifAbsent: () => 1);
    }
    return Map.unmodifiable(counts);
  }

  int get totalCount {
    if (_format == null) return _files.length;
    return _files.values.where((file) => file.format == _format).length;
  }

  int get unknownCount => countsByDay['unknown'] ?? 0;

  List<GalleryFormatFilter> get filters {
    final counts = <CameraFileFormat, int>{};
    for (final file in _files.values) {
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
    return List.unmodifiable([
      GalleryFormatFilter(format: null, count: _files.length),
      for (final format in order)
        if (counts.containsKey(format))
          GalleryFormatFilter(format: format, count: counts[format]!),
    ]);
  }

  void selectFormat(CameraFileFormat? format) {
    if (_disposed || _format == format) return;
    _format = format;
    notifyListeners();
  }

  CameraMetadataIdentity? get _identity => adapter is CameraMetadataIdentity
      ? adapter as CameraMetadataIdentity
      : null;

  bool _connected() =>
      !cachedOnly &&
      (isConnected?.call() ?? true) &&
      (_identity == null || _identity!.metadataSession != null);

  bool _matchesSource(String? signature) =>
      signature != null &&
      signature.isNotEmpty &&
      signature == _identity?.metadataSignature;

  bool get _mayPersist =>
      cameraId != null &&
      cameraId!.trim().isNotEmpty &&
      _identity?.metadataSignature?.trim().isNotEmpty == true;

  Future<void> _initialize() async {
    final id = cameraId;
    if (id != null && (cachedOnly || _mayPersist)) {
      final session = _identity?.metadataSession;
      try {
        final snapshot = await store.read(id);
        if (!_disposed &&
            session == _identity?.metadataSession &&
            snapshot != null &&
            snapshot.cameraId == id &&
            (cachedOnly
                ? snapshot.sourceSignature?.trim().isNotEmpty == true
                : _matchesSource(snapshot.sourceSignature))) {
          _files
            ..clear()
            ..addEntries(snapshot.files.map((file) => MapEntry(file.id, file)));
          _hasComplete = true;
          _pendingVerification = true;
          _displaySession = session;
          _lastSync = snapshot.savedAt;
          _sourceSignature = snapshot.sourceSignature;
          _snapshotRevision++;
        }
      } catch (error) {
        _error = error;
      }
    }
    if (_disposed) return;
    _cacheLoaded = true;
    _stale = !_connected();
    if (_connected()) {
      await refresh();
    } else {
      notifyListeners();
    }
  }

  Future<void> refresh({bool forceFull = false}) {
    if (_disposed) return Future<void>.value();
    if (!_cacheLoaded) {
      _forceRequested |= forceFull;
      return ready;
    }
    if (!_connected()) {
      markDisconnected();
      return Future<void>.value();
    }
    final session = _identity?.metadataSession;
    final active = _activeRefresh;
    if (active != null && session == _activeSession) return active;
    final completer = Completer<void>();
    _activeSession = session;
    _activeRefresh = completer.future;
    final full = forceFull || _forceRequested;
    _forceRequested = false;
    completer.complete(_refresh(forceFull: full));
    return completer.future;
  }

  Future<void> _refresh({required bool forceFull}) async {
    final generation = ++_generation;
    final session = _identity?.metadataSession;
    final changedSession =
        _displaySession != null && _displaySession != session;
    _removedDuringScan.clear();
    if (changedSession) {
      _files.clear();
      _hasComplete = false;
      _pendingVerification = false;
      _lastSync = null;
      _sourceSignature = null;
      _snapshotRevision++;
    } else if (_identity != null &&
        _hasComplete &&
        _sourceSignature != _identity!.metadataSignature) {
      _pendingVerification = true;
    }
    _displaySession = session;
    _scanning = true;
    _error = null;
    _stale = false;
    notifyListeners();
    final baseline = _hasComplete
        ? Map<String, CameraFile>.from(_files)
        : <String, CameraFile>{};
    try {
      final CameraMetadataRefresh result;
      if (adapter is CameraMetadataSource) {
        result = await (adapter as CameraMetadataSource).refreshMetadata(
          cached: baseline,
          cachedSignature: _sourceSignature,
          forceFull: forceFull,
          onProgress: (progress) {
            if (_disposed ||
                generation != _generation ||
                !_connected() ||
                session != _identity?.metadataSession ||
                _hasComplete ||
                progress.complete) {
              return;
            }
            _showProgress(
              progress.files,
              sourceSignature: progress.sourceSignature,
            );
          },
        );
      } else {
        result = await _scanPages(generation, session);
      }
      if (_disposed || generation != _generation) return;
      if (!_connected() || session != _identity?.metadataSession) {
        markDisconnected();
        return;
      }
      if (!result.complete) {
        throw StateError('相机内容扫描未完整，保留上次完整结果');
      }
      if (_identity != null &&
          result.sourceSignature != _identity!.metadataSignature) {
        throw StateError('相机存储已变化，请重新同步');
      }
      final files = _visibleFiles(result.files);
      final changed = !_matches(files);
      final wasComplete = _hasComplete;
      _replaceFiles(files);
      selection.reconcile(files, complete: true);
      _hasComplete = true;
      _pendingVerification = false;
      _lastSync = _now();
      _stale = false;
      _sourceSignature = result.sourceSignature;
      if (changed || !wasComplete) _snapshotRevision++;
      notifyListeners();
      await _saveSnapshot(generation);
    } catch (error) {
      if (!_disposed && generation == _generation) {
        _error = error;
        _stale = !_connected() || session != _identity?.metadataSession;
        _pendingVerification = _hasComplete;
      }
    } finally {
      if (!_disposed && generation == _generation) {
        _activeRefresh = null;
        _scanning = false;
        notifyListeners();
      }
    }
  }

  List<CameraFile> _visibleFiles(List<CameraFile> files) {
    final unique = <String, CameraFile>{};
    for (final file in files) {
      if (_removedDuringScan.containsKey(file.id) &&
          _removedDuringScan[file.id] == file.thumbnailKey) {
        continue;
      }
      final previous = unique[file.id];
      if (previous != null && previous.thumbnailKey != file.thumbnailKey) {
        throw StateError('同一文件出现冲突版本，请重新同步');
      }
      unique[file.id] = file;
    }
    return unique.values.toList(growable: false);
  }

  void _showProgress(List<CameraFile> progress, {String? sourceSignature}) {
    if (_hasComplete) return;
    final files = _visibleFiles(progress);
    // A failed or interrupted scan can leave a larger provisional result in
    // memory. Retrying starts again at the newest handful of files, so do not
    // let that first batch erase dates the user was already browsing.
    if (files.length < _files.length) return;
    if (_matches(files)) return;
    _sourceSignature = sourceSignature ?? _sourceSignature;
    _replaceFiles(files);
    selection.reconcile(files, complete: false);
    _snapshotRevision++;
    notifyListeners();
  }

  Future<CameraMetadataRefresh> _scanPages(
    int generation,
    Object? session,
  ) async {
    final files = <CameraFile>[];
    final cursors = <String>{};
    String? cursor;
    do {
      final page = await adapter.listFiles(cursor: cursor, newestFirst: true);
      if (_disposed ||
          generation != _generation ||
          !_connected() ||
          session != _identity?.metadataSession) {
        return CameraMetadataRefresh(files: const [], complete: false);
      }
      files.addAll(page.items);
      cursor = page.nextCursor;
      if (cursor != null) {
        if (!cursors.add(cursor)) throw StateError('相机返回了重复的分页位置');
        if (!_hasComplete) {
          _showProgress(files, sourceSignature: _identity?.metadataSignature);
        }
      }
    } while (cursor != null);
    return CameraMetadataRefresh(
      files: files,
      sourceSignature: _identity?.metadataSignature,
    );
  }

  void _replaceFiles(List<CameraFile> files) {
    _files
      ..clear()
      ..addEntries(files.map((file) => MapEntry(file.id, file)));
  }

  bool _matches(List<CameraFile> files) {
    if (files.length != _files.length) return false;
    for (final file in files) {
      final previous = _files[file.id];
      if (previous == null ||
          previous.name != file.name ||
          previous.extension != file.extension ||
          previous.format != file.format ||
          previous.byteLength != file.byteLength ||
          previous.capturedAt != file.capturedAt ||
          previous.duration != file.duration ||
          previous.thumbnailKey != file.thumbnailKey ||
          previous.directory != file.directory) {
        return false;
      }
    }
    return true;
  }

  /// Removes a file that the camera confirmed it no longer has.
  ///
  /// This keeps counts, the date gallery and cross-date selection coherent
  /// without waiting for a slower full metadata refresh.
  Future<void> removeFile(String id, {String? sourceVersion}) async {
    final file = _files[id];
    if (_disposed ||
        !_connected() ||
        file == null ||
        (sourceVersion != null && sourceVersion != file.thumbnailKey)) {
      return;
    }
    if (_scanning) _removedDuringScan[id] = file.thumbnailKey;
    _files.remove(id);
    _snapshotRevision++;
    selection.remove(id);
    notifyListeners();
    await _saveSnapshot(_generation);
  }

  Future<void> _saveSnapshot(int generation) async {
    final camera = cameraId;
    final revision = _snapshotRevision;
    if (!_disposed &&
        generation == _generation &&
        _hasComplete &&
        !_pendingVerification &&
        camera != null &&
        _mayPersist &&
        _matchesSource(_sourceSignature)) {
      try {
        await store.write(
          CameraMetadataSnapshot(
            cameraId: camera,
            files: _files.values.toList(),
            savedAt: _lastSync!,
            sourceSignature: _sourceSignature,
          ),
        );
        if (!_disposed &&
            generation == _generation &&
            revision == _snapshotRevision) {
          _persistenceError = null;
        }
      } catch (error) {
        if (!_disposed &&
            generation == _generation &&
            revision == _snapshotRevision) {
          _persistenceError = error;
          notifyListeners();
        }
      }
    }
  }

  void markDisconnected() {
    if (_disposed) return;
    final hadWork = _activeRefresh != null || _scanning;
    if (hadWork) _generation++;
    _activeRefresh = null;
    _scanning = false;
    if (_stale && !hadWork) return;
    _stale = true;
    _pendingVerification = _hasComplete;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    if (_ownsSelection) selection.dispose();
    super.dispose();
  }
}
