import 'dart:async';
import 'dart:io';

import 'package:camport/data/local/camera_metadata_repository.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/ports/camera_metadata_source.dart';
import 'package:camport/domain/ports/import_destination.dart';
import 'package:camport/features/gallery/camera_calendar_controller.dart';
import 'package:camport/features/gallery/camera_calendar_screen.dart';
import 'package:camport/features/gallery/gallery_screen.dart';
import 'package:camport/features/gallery/photo_preview_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'calendar_fixtures.dart';

final class _MemoryPreferenceStore implements GalleryPreferenceStore {
  String? value;

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String next) async {
    value = next;
  }
}

String _dateKey(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

Finder _dayButton(DateTime date) =>
    find.byKey(ValueKey('calendar-day-${_dateKey(date)}'));

Finder _textIn<T extends Widget>(String text) =>
    find.descendant(of: find.byType(T), matching: find.text(text));

Future<void> _pumpUntil(WidgetTester tester, bool Function() condition) async {
  for (var index = 0; index < 300; index++) {
    if (condition()) {
      await tester.pump();
      return;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
    await tester.pump();
  }
  expect(condition(), isTrue, reason: 'Timed out waiting for calendar state');
}

Future<void> _pumpRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}

void main() {
  testWidgets(
    'returning from a date page keeps more than the first scan batch',
    (tester) async {
      final now = DateTime.now();
      final date = DateTime(now.year, now.month, 6);
      final files = [
        for (var index = 0; index < 12; index++)
          calendarPhoto('roundtrip-$index', date),
      ];
      final firstGate = Completer<CameraMetadataRefresh>();
      final adapter = FakeCalendarAdapter(files: files)
        ..metadataSignature = 'sig'
        ..sourceSignature = 'sig'
        ..progress = CameraMetadataRefresh(
          files: files,
          complete: false,
          sourceSignature: 'sig',
        )
        ..gate = firstGate;
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: MemoryMetadataStore(),
      );
      final preferences = GalleryPreferences(store: _MemoryPreferenceStore());
      addTearDown(preferences.dispose);
      await preferences.ready;
      await tester.pumpWidget(
        MaterialApp(
          home: CameraCalendarScreen(
            calendar: controller,
            adapter: adapter,
            preferences: preferences,
            cameraName: 'Sony ZV-E10',
            cameraId: 'camera-1',
            isConnected: () => true,
            disposeCalendar: true,
          ),
        ),
      );
      final initialRun = controller.ready;
      await _pumpUntil(
        tester,
        () => controller.cacheLoaded && adapter.refreshes == 1,
      );
      expect(controller.totalCount, 12);

      firstGate.completeError(StateError('scan interrupted'));
      await tester.runAsync(() => initialRun);
      await _pumpUntil(
        tester,
        () => !controller.isScanning && controller.error != null,
      );

      final nextGate = Completer<CameraMetadataRefresh>();
      adapter
        ..progress = CameraMetadataRefresh(
          files: files.take(8).toList(),
          complete: false,
          sourceSignature: 'sig',
        )
        ..gate = nextGate;
      await tester.tap(_dayButton(date));
      await _pumpRoute(tester);
      await _pumpUntil(
        tester,
        () => adapter.refreshes == 2 && controller.isScanning,
      );

      expect(controller.totalCount, 12);
      await tester.pageBack();
      await _pumpRoute(tester);
      expect(
        find.descendant(
          of: find.byType(CameraCalendarScreen),
          matching: find.text('12 个文件'),
        ),
        findsOneWidget,
      );

      nextGate.complete(
        CameraMetadataRefresh(files: files, sourceSignature: 'sig'),
      );
      await _pumpUntil(tester, () => !controller.isScanning);
    },
  );

  testWidgets(
    'calendar counts appear first, date pages load only their thumbnails, '
    'and selection survives across dates until a file is deleted',
    (tester) async {
      final now = DateTime.now();
      final firstDate = DateTime(now.year, now.month, 2);
      final secondDate = DateTime(now.year, now.month, 3);
      final first = calendarPhoto('first', firstDate);
      final second = calendarPhoto('second', firstDate);
      final third = calendarPhoto('third', secondDate);
      final store = MemoryMetadataStore(
        CameraMetadataSnapshot(
          cameraId: 'camera-1',
          files: [first, second, third],
          savedAt: DateTime.utc(2026, 1, 1),
          sourceSignature: 'cached-sig',
        ),
      );
      final gate = Completer<CameraMetadataRefresh>();
      final adapter = FakeCalendarAdapter(files: [first, second, third])
        ..sourceSignature = 'current-sig'
        ..gate = gate;
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      final preferences = GalleryPreferences(store: _MemoryPreferenceStore());
      addTearDown(preferences.dispose);
      await preferences.ready;
      await tester.pumpWidget(
        MaterialApp(
          home: CameraCalendarScreen(
            calendar: controller,
            adapter: adapter,
            preferences: preferences,
            cameraName: 'Sony ZV-E10',
            cameraId: 'camera-1',
            isConnected: () => true,
            disposeCalendar: true,
          ),
        ),
      );

      await _pumpUntil(
        tester,
        () => controller.cacheLoaded && adapter.refreshes == 1,
      );
      expect(_dayButton(firstDate), findsOneWidget);
      expect(adapter.thumbnailRequests, isEmpty);

      gate.complete(
        CameraMetadataRefresh(
          files: [first, second, third],
          sourceSignature: 'current-sig',
        ),
      );
      await _pumpUntil(tester, () => !controller.isScanning);
      final refreshesBeforeOpen = adapter.refreshes;

      await tester.tap(_dayButton(firstDate));
      await _pumpRoute(tester);
      expect(find.byType(GalleryScreen), findsOneWidget);
      expect(adapter.refreshes, refreshesBeforeOpen);
      await _pumpUntil(tester, () => adapter.thumbnailRequests.isNotEmpty);
      expect(
        adapter.thumbnailRequests.every({'first', 'second'}.contains),
        isTrue,
      );

      await tester.tap(find.byKey(const ValueKey('select-first')));
      await tester.pump();
      expect(_textIn<GalleryScreen>('已选 1 个文件'), findsOneWidget);
      expect(find.textContaining('来自'), findsNothing);

      await tester.pageBack();
      await _pumpRoute(tester);
      expect(_textIn<CameraCalendarScreen>('已选 1 个文件'), findsOneWidget);

      await tester.tap(_dayButton(secondDate));
      await _pumpRoute(tester);
      await tester.tap(find.byKey(const ValueKey('select-third')));
      await tester.pump();
      expect(_textIn<GalleryScreen>('已选 2 个文件'), findsOneWidget);
      expect(find.textContaining('来自'), findsNothing);

      adapter.files = [third];
      await tester.runAsync(controller.refresh);
      await tester.pump();

      expect(find.byType(GalleryScreen), findsOneWidget);
      expect(controller.selection.ids, unorderedEquals({'third'}));
      expect(_textIn<GalleryScreen>('已选 1 个文件'), findsOneWidget);
      expect(adapter.originalDownloads, 0);
    },
  );

  testWidgets(
    'a date page refreshes in place while preserving preview and scroll',
    (tester) async {
      final now = DateTime.now();
      final date = DateTime(now.year, now.month, 5);
      final files = [
        for (var index = 0; index < 24; index++)
          calendarPhoto('bulk-$index', date),
      ];
      final store = MemoryMetadataStore();
      final adapter = FakeCalendarAdapter(files: files);
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      final preferences = GalleryPreferences(store: _MemoryPreferenceStore());
      addTearDown(preferences.dispose);
      await preferences.ready;
      await tester.pumpWidget(
        MaterialApp(
          home: CameraCalendarScreen(
            calendar: controller,
            adapter: adapter,
            preferences: preferences,
            cameraName: 'Sony ZV-E10',
            cameraId: 'camera-1',
            isConnected: () => true,
            disposeCalendar: true,
          ),
        ),
      );
      await _pumpUntil(
        tester,
        () =>
            controller.cacheLoaded &&
            adapter.refreshes >= 1 &&
            !controller.isScanning,
      );
      await tester.pump();
      expect(controller.countsByDay[_dateKey(date)], 24);
      expect(tester.widget<TextButton>(_dayButton(date)).onPressed, isNotNull);

      await tester.tap(_dayButton(date));
      await _pumpRoute(tester);
      expect(find.byType(GalleryScreen), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('preview-bulk-0')));
      await _pumpRoute(tester);
      expect(find.byType(PhotoPreviewScreen), findsOneWidget);

      adapter.files = [...files, calendarPhoto('bulk-new', date)];
      await tester.runAsync(controller.refresh);
      await tester.pump();
      expect(find.byType(PhotoPreviewScreen), findsOneWidget);
      expect(controller.files, hasLength(25));

      await tester.pageBack();
      await _pumpRoute(tester);
      expect(find.byType(GalleryScreen), findsOneWidget);
      expect(find.text('全部格式 · 25 个文件'), findsOneWidget);

      final scrollable = find
          .descendant(
            of: find.byType(GalleryScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.drag(scrollable, const Offset(0, -500));
      await tester.pump();
      final position = tester.state<ScrollableState>(scrollable).position;
      expect(position.pixels, greaterThan(0));
      final offset = position.pixels;

      adapter.files = [...adapter.files, calendarPhoto('bulk-newer', date)];
      await tester.runAsync(controller.refresh);
      await tester.pump();

      expect(find.byType(GalleryScreen), findsOneWidget);
      expect(controller.files, hasLength(26));
      expect(position.pixels, closeTo(offset, 0.1));
      expect(adapter.originalDownloads, 0);
    },
  );

  testWidgets('calendar import clears selection gathered across dates', (
    tester,
  ) async {
    final now = DateTime.now();
    final firstDate = DateTime(now.year, now.month, 8);
    final secondDate = DateTime(now.year, now.month, 9);
    final first = calendarPhoto('first', firstDate);
    final second = calendarPhoto('second', secondDate);
    final adapter = FakeCalendarAdapter(files: [first, second]);
    final controller = CameraCalendarController(
      adapter: adapter,
      cameraId: 'camera-1',
      store: MemoryMetadataStore(),
    );
    final preferences = GalleryPreferences(store: _MemoryPreferenceStore());
    addTearDown(preferences.dispose);
    final imported = <String>[];
    var connected = true;
    var queueOpened = 0;
    await preferences.ready;
    await tester.pumpWidget(
      MaterialApp(
        home: CameraCalendarScreen(
          calendar: controller,
          adapter: adapter,
          preferences: preferences,
          cameraName: 'Sony ZV-E10',
          cameraId: 'camera-1',
          isConnected: () => connected,
          onOpenQueue: () => queueOpened++,
          onImport: (files, _) async {
            imported.addAll(files.map((file) => file.id));
          },
          resolveDestination: (_) =>
              PrivateImportDestination(Directory.systemTemp),
          disposeCalendar: true,
        ),
      ),
    );
    await _pumpUntil(
      tester,
      () => controller.hasSnapshot && !controller.isScanning,
    );

    final firstDayButton = _dayButton(firstDate);
    await tester.ensureVisible(firstDayButton);
    await tester.tap(firstDayButton);
    await _pumpRoute(tester);
    await tester.tap(find.byKey(const ValueKey('select-first')));
    await tester.pump();
    await tester.pageBack();
    await _pumpRoute(tester);

    await tester.tap(_dayButton(secondDate));
    await _pumpRoute(tester);
    await tester.tap(find.byKey(const ValueKey('preview-second')));
    await _pumpRoute(tester);
    expect(_textIn<PhotoPreviewScreen>('已选 1 个文件'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('preview-selection')));
    await tester.pump();
    expect(_textIn<PhotoPreviewScreen>('已选 2 个文件'), findsOneWidget);
    expect(find.textContaining('来自'), findsNothing);
    await tester.pageBack();
    await _pumpRoute(tester);
    expect(_textIn<GalleryScreen>('已选 2 个文件'), findsOneWidget);
    await tester.pageBack();
    await _pumpRoute(tester);
    expect(_textIn<CameraCalendarScreen>('已选 2 个文件'), findsOneWidget);

    await tester.tap(find.text('导入'));
    await tester.pumpAndSettle();
    connected = false;
    await tester.tap(find.text('加入导入队列'));
    await tester.pumpAndSettle();
    expect(imported, isEmpty);
    expect(queueOpened, 0);
    expect(controller.selection.ids, {'first', 'second'});
    connected = true;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入导入队列'));
    await tester.pumpAndSettle();

    expect(imported, unorderedEquals(['first', 'second']));
    expect(queueOpened, 1);
    expect(adapter.originalDownloads, 0);
    expect(_textIn<CameraCalendarScreen>('已选 0 个文件'), findsOneWidget);
  });
}
