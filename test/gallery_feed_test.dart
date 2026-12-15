import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/gallery_entry.dart';
import 'package:camport/features/gallery/camera_calendar_controller.dart';
import 'package:camport/features/gallery/camera_file_tile.dart';
import 'package:camport/features/gallery/gallery_feed.dart';
import 'package:camport/features/gallery/gallery_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'calendar_fixtures.dart';
import 'gallery_test.dart' show MemoryStore;

List<CameraFile> _photos() => [
  for (var index = 0; index < 27; index++)
    calendarPhoto('new-$index', DateTime(2026, 12, 1)),
  for (var index = 0; index < 67; index++)
    calendarPhoto('middle-$index', DateTime(2026, 11, 30, 12)),
  calendarPhoto('older', DateTime(2026, 10, 31)),
  calendarPhoto('unknown', null),
];

GalleryFeed _feed(List<GalleryEntry> entries) => GalleryFeed(
  entries: entries,
  columns: 3,
  tileHeight: 100,
  headerHeight: 40,
  pageSize: 8,
  date: '2026-11-30',
);

List<GalleryEntry> _entries(List<CameraFile> files) => galleryEntries(
  files: files,
  identities: photoIdentities(files),
  merge: true,
);

void main() {
  test('paging from a middle date covers ties and short days exactly once', () {
    final files = _photos();
    final feed = _feed(_entries(files));
    expect(feed.rows[feed.center].dayCount, 67);
    expect(feed.rowFor('middle-0'), feed.center);
    expect(feed.first, greaterThan(0));
    expect(feed.limit, lessThan(feed.rows.length));
    final loaded = feed.rows.sublist(feed.first, feed.limit);
    for (final before in [true, false]) {
      while (true) {
        final first = feed.first;
        final limit = feed.limit;
        if (!feed.expand(before: before)) break;
        if (before) {
          loaded.insertAll(0, feed.rows.sublist(feed.first, first));
        } else {
          loaded.addAll(feed.rows.sublist(limit, feed.limit));
        }
        expect(feed.top(feed.center), 0);
      }
      expect(feed.expand(before: before), isFalse);
    }
    expect(loaded.last.date, 'unknown');
    expect([
      for (final row in loaded)
        for (final entry in feed.entries.sublist(row.start, row.end))
          entry.representative.id,
    ], files.map((file) => file.id));
    for (var index = 0; index < loaded.length; index++) {
      expect(feed.rowAt(feed.imageTop(index)), index);
    }
  });

  test('deep scroll survives insertion and loss of a merged member', () {
    final files = _photos();
    final entries = _entries(files);
    final raw = calendarPhoto('raw', files[72].capturedAt, name: 'PAIR.ARW');
    entriesForPair(List<CameraFile> members) =>
        GalleryEntry(identity: 'pair', members: members);
    final previous = _feed([
      ...entries.take(72),
      entriesForPair([files[72], raw]),
      ...entries.skip(73),
    ]);
    while (previous.limit <= previous.rowFor('raw')!) {
      previous.expand(before: false);
    }
    final offset = previous.imageTop(previous.rowFor('raw')!) + 17;
    final next = _feed([
      ..._entries([calendarPhoto('newest', DateTime(2026, 12, 2))]),
      ...entries.take(72),
      entriesForPair([raw]),
      ...entries.skip(73),
    ]);
    final restored = next.restorePosition(previous, offset);
    expect(next.rowAt(restored), next.rowFor('raw'));
    expect(next.imageTop(next.rowFor('raw')!) - restored, -17);
    final removed = _feed([...entries.take(72), ...entries.skip(75)]);
    final fallback = removed.restorePosition(previous, offset);
    expect(removed.rowAt(fallback), removed.rowFor('middle-48'));
    expect(_feed([]).restorePosition(previous, offset), 0);
  });

  testWidgets(
    'middle date loads only visible thumbnails and reaches both ends',
    (tester) async {
      final files = _photos();
      final adapter = FakeCalendarAdapter(files: files);
      final calendar = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera',
        store: MemoryMetadataStore(),
      );
      final preferences = GalleryPreferences(store: MemoryStore());
      addTearDown(preferences.dispose);
      addTearDown(calendar.dispose);
      await preferences.ready;
      await tester.runAsync(() => calendar.ready);
      await tester.pumpWidget(
        MaterialApp(
          home: GalleryScreen(
            adapter: adapter,
            calendar: calendar,
            preferences: preferences,
            initialFiles: calendar.files,
            initialDate: '2026-11-30',
            autoLoad: false,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final grid = find.byType(CustomScrollView);
      final viewport = tester.getRect(grid);
      final visible = [
        for (final tile in tester.widgetList<CameraFileTile>(
          find.byType(CameraFileTile),
        ))
          if (tester.getRect(find.byWidget(tile)).overlaps(viewport))
            tile.entry.representative.id,
      ];
      expect(visible.first, 'middle-0');
      expect(adapter.thumbnailRequests, unorderedEquals(visible));
      final position = tester
          .widget<CustomScrollView>(grid)
          .controller!
          .position;
      final anchor = find.byKey(const ValueKey('preview-middle-0'));
      final originalTop = tester.getTopLeft(anchor).dy;
      adapter.files = [calendarPhoto('added', DateTime(2026, 12, 3)), ...files];
      await tester.runAsync(calendar.refresh);
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(anchor).dy, closeTo(originalTop, .1));
      for (final before in [true, false]) {
        for (var page = 0; page < 10; page++) {
          final edge = before
              ? position.minScrollExtent
              : position.maxScrollExtent;
          position.jumpTo(edge);
          await tester.pumpAndSettle();
          if (edge ==
              (before ? position.minScrollExtent : position.maxScrollExtent)) {
            break;
          }
        }
        expect(
          find.text(before ? '已到顶部' : '已到底部').hitTestable(),
          findsOneWidget,
        );
      }
      expect(adapter.refreshes, 2);
      expect(adapter.originalDownloads, 0);
    },
  );
}
