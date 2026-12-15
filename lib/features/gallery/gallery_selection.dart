import 'package:flutter/foundation.dart';

import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';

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

/// Cross-route selection over physical camera files.
///
/// It is deliberately independent of one gallery controller so moving between
/// dates does not clear the footer. Importing or switching cameras clears it;
/// a completed metadata refresh removes files that no longer exist.
final class GallerySelection extends ChangeNotifier {
  final Set<String> _ids = {};
  final Map<String, CameraFile> _snapshots = {};

  Set<String> get ids => Set<String>.unmodifiable(_ids);
  int get count => _ids.length;
  bool get isEmpty => _ids.isEmpty;
  Iterable<CameraFile> get snapshots => _snapshots.values;
  bool contains(String id) => _ids.contains(id);
  bool isSelected(CameraFile file) => _ids.contains(file.id);
  CameraFile? snapshotFor(String id) => _snapshots[id];

  bool? selectionFor(GalleryEntry entry) {
    final count = entry.members.where(isSelected).length;
    return count == 0
        ? false
        : count == entry.members.length
        ? true
        : null;
  }

  void toggleEntry(GalleryEntry entry) {
    if (selectionFor(entry) == true) {
      _removeAll(entry.members.map((file) => file.id));
    } else {
      for (final file in entry.members) {
        _ids.add(file.id);
        _snapshots[file.id] = file;
      }
      notifyListeners();
    }
  }

  void toggleFile(CameraFile file) {
    if (!_ids.add(file.id)) {
      _ids.remove(file.id);
      _snapshots.remove(file.id);
    } else {
      _snapshots[file.id] = file;
    }
    notifyListeners();
  }

  void setSelected(Iterable<CameraFile> files, {required bool selected}) {
    var changed = false;
    for (final file in files) {
      if (selected) {
        changed = _ids.add(file.id) || changed;
        if (!identical(_snapshots[file.id], file)) {
          _snapshots[file.id] = file;
          changed = true;
        }
      } else {
        changed = _ids.remove(file.id) || changed;
        changed = _snapshots.remove(file.id) != null || changed;
      }
    }
    if (changed) notifyListeners();
  }

  void remove(String id) => _removeAll([id]);

  void removeIds(Iterable<String> ids) => _removeAll(ids);

  bool stillSelected(CameraFile file) {
    final current = _snapshots[file.id];
    return current != null && !_identityChanged(file, current);
  }

  void removeImported(Iterable<CameraFile> files) =>
      _removeAll(files.where(stillSelected).map((file) => file.id));

  @override
  void dispose() {
    _ids.clear();
    _snapshots.clear();
    super.dispose();
  }

  void _removeAll(Iterable<String> ids) {
    var changed = false;
    for (final id in ids) {
      changed = _ids.remove(id) || changed;
      changed = _snapshots.remove(id) != null || changed;
    }
    if (changed) notifyListeners();
  }

  /// Refreshes selected snapshots and drops files whose identity changed.
  ///
  /// Thumbnail, byte length and other non-identity revisions keep the selection
  /// and update the snapshot. A complete refresh removes files that no longer
  /// exist, while a partial refresh preserves selections outside the batch.
  void reconcile(Iterable<CameraFile> files, {required bool complete}) {
    final current = {for (final file in files) file.id: file};
    var changed = false;
    for (final file in current.values) {
      if (!_ids.contains(file.id)) continue;
      final previous = _snapshots[file.id];
      if (previous != null && _identityChanged(previous, file)) {
        _ids.remove(file.id);
        _snapshots.remove(file.id);
        changed = true;
      } else if (!identical(previous, file)) {
        _snapshots[file.id] = file;
        changed = true;
      }
    }
    if (complete) {
      final missing = _ids.where((id) => !current.containsKey(id)).toList();
      if (missing.isNotEmpty) {
        changed = true;
        for (final id in missing) {
          _ids.remove(id);
          _snapshots.remove(id);
        }
      }
    }
    if (changed) notifyListeners();
  }

  bool _identityChanged(CameraFile previous, CameraFile next) =>
      previous.name != next.name ||
      previous.extension != next.extension ||
      previous.format != next.format ||
      previous.directory != next.directory ||
      _cameraClock(previous.capturedAt) != _cameraClock(next.capturedAt) ||
      previous.duration != next.duration;

  void clear() {
    if (_ids.isEmpty && _snapshots.isEmpty) return;
    _ids.clear();
    _snapshots.clear();
    notifyListeners();
  }
}
