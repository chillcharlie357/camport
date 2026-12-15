import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/features/gallery/gallery_selection.dart';
import 'package:flutter_test/flutter_test.dart';

CameraFile _file({
  String id = 'photo',
  String name = 'DSC_0001.JPG',
  String? extension,
  CameraFileFormat? format,
  int byteLength = 100,
  DateTime? capturedAt,
  Duration? duration,
  String? thumbnailKey = 'v1',
  String? directory = 'card/DCIM',
}) {
  return CameraFile(
    id: id,
    name: name,
    extension: extension ?? name.split('.').last,
    format: format ?? CameraFileFormat.fromFileName(name),
    byteLength: byteLength,
    capturedAt: capturedAt ?? DateTime.utc(2026, 5, 1, 12),
    duration: duration,
    thumbnailKey: thumbnailKey,
    directory: directory,
  );
}

void main() {
  test('non-identity revisions refresh snapshots and keep selection', () {
    final original = _file();
    final selection = GallerySelection()..toggleFile(original);
    addTearDown(selection.dispose);
    final updated = _file(byteLength: 200, thumbnailKey: 'v2');

    selection.reconcile([updated], complete: true);

    expect(selection.ids, {'photo'});
    expect(selection.snapshotFor('photo'), same(updated));
    expect(selection.snapshotFor('photo')?.byteLength, 200);
  });

  test('identity changes cancel selection', () {
    final original = _file();
    final selection = GallerySelection();
    addTearDown(selection.dispose);
    final changed = [
      _file(name: 'DSC_0002.JPG'),
      _file(extension: 'ARW'),
      _file(format: CameraFileFormat.raw),
      _file(directory: 'other/DCIM'),
      _file(capturedAt: DateTime.utc(2026, 5, 2, 12)),
      _file(name: 'DSC_0001.MP4', duration: const Duration(seconds: 5)),
    ];

    for (final next in changed) {
      selection.toggleFile(original);
      expect(selection.contains(original.id), isTrue);
      selection.reconcile([next], complete: true);
      expect(selection.isEmpty, isTrue);
    }
  });

  test('partial refresh preserves selections outside the batch', () {
    final first = _file(id: 'first', name: 'DSC_0001.JPG');
    final second = _file(id: 'second', name: 'DSC_0002.JPG');
    final selection = GallerySelection()
      ..toggleFile(first)
      ..toggleFile(second);
    addTearDown(selection.dispose);

    final updatedFirst = _file(
      id: 'first',
      name: 'DSC_0001.JPG',
      byteLength: 250,
      thumbnailKey: 'v2',
    );
    selection.reconcile([updatedFirst], complete: false);
    expect(selection.ids, {'first', 'second'});
    expect(selection.snapshotFor('first'), same(updatedFirst));
    expect(selection.snapshotFor('second'), same(second));

    selection.reconcile([updatedFirst], complete: true);
    expect(selection.ids, {'first'});
    expect(selection.snapshotFor('second'), isNull);
  });
}
