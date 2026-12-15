import 'dart:math' as math;

import '../../domain/models/gallery_entry.dart';
import 'gallery_controller.dart';

typedef GalleryRow = ({
  int start,
  int end,
  double top,
  String date,
  int dayCount,
});

final class GalleryFeed {
  GalleryFeed({
    required this.entries,
    required this.columns,
    required this.tileHeight,
    required this.headerHeight,
    required this.pageSize,
    String? date,
    String? fileId,
  }) {
    var top = 0.0;
    var start = 0;
    while (start < entries.length) {
      final key = _date(start);
      var end = start;
      var count = 0;
      while (end < entries.length && _date(end) == key) {
        count += entries[end++].members.length;
      }
      if (date == key) center = rows.length;
      for (var index = start; index < end; index += columns) {
        final limit = math.min(index + columns, end);
        for (var item = index; item < limit; item++) {
          for (final file in entries[item].members) {
            _rowById[file.id] = rows.length;
          }
        }
        rows.add((
          start: index,
          end: limit,
          date: key,
          top: top,
          dayCount: index == start ? count : 0,
        ));
        top += tileHeight + gap + (index == start ? headerHeight : 0);
      }
      start = end;
    }
    center = _rowById[fileId] ?? center;
    first = center;
    limit = center;
    expand(before: true);
    expand(before: false);
  }

  static const gap = 8.0;
  final List<GalleryEntry> entries;
  final int columns;
  final int pageSize;
  final double tileHeight;
  final double headerHeight;
  final rows = <GalleryRow>[];
  final _rowById = <String, int>{};
  int center = 0;
  bool get isEmpty => entries.isEmpty;
  late int first;
  late int limit;

  String _date(int index) =>
      cameraDateKey(entries[index].members.first) ?? 'unknown';

  int? rowFor(String id) => _rowById[id];
  String idAt(int row) => entries[rows[row].start].members.first.id;
  double top(int row) => rows[row].top - rows[center].top;
  double imageTop(int row) =>
      top(row) + (rows[row].dayCount == 0 ? 0 : headerHeight);

  int rowAt(double offset) {
    var left = first;
    var right = limit;
    while (left + 1 < right) {
      final middle = (left + right) ~/ 2;
      if (top(middle) <= offset) {
        left = middle;
      } else {
        right = middle;
      }
    }
    return left;
  }

  bool expand({required bool before}) {
    var remaining = pageSize;
    while (remaining > 0 && (before ? first > 0 : limit < rows.length)) {
      final row = rows[before ? --first : limit++];
      remaining -= row.end - row.start;
    }
    return remaining != pageSize;
  }

  Iterable<int> adjacent(
    int firstRow,
    int limitRow, {
    required bool forward,
  }) sync* {
    final before = firstRow > 0
        ? [
            for (
              var index = rows[firstRow - 1].start;
              index < rows[firstRow - 1].end;
              index++
            )
              index,
          ]
        : const <int>[];
    final after = limitRow < rows.length
        ? [
            for (
              var index = rows[limitRow].start;
              index < rows[limitRow].end;
              index++
            )
              index,
          ]
        : const <int>[];
    yield* forward ? after : before;
    yield* forward ? before : after;
  }
}
