import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:camport/data/local/camera_metadata_repository.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/ports/camera_metadata_source.dart';
import 'package:camport/domain/ports/import_destination.dart';
import 'package:camport/features/gallery/camera_file_tile.dart';
import 'package:camport/features/gallery/camera_calendar_controller.dart';
import 'package:camport/features/gallery/camera_calendar_screen.dart';
import 'package:camport/features/gallery/camera_thumbnail.dart';
import 'package:camport/features/gallery/format_filter_row.dart';
import 'package:camport/features/gallery/gallery_screen.dart';
import 'package:camport/features/gallery/gallery_selection_bar.dart';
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

Future<void> _mountCalendar(
  WidgetTester tester, {
  required CameraCalendarController calendar,
  required FakeCalendarAdapter adapter,
  required GalleryPreferences preferences,
  bool Function()? isConnected,
  Listenable? activity,
  Future<void> Function(List<CameraFile>, ImportDestination)? onImport,
  ThemeData? theme,
  bool disposeCalendar = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      home: CameraCalendarScreen(
        calendar: calendar,
        adapter: adapter,
        preferences: preferences,
        cameraName: 'Sony ZV-E10',
        cameraId: 'camera-1',
        isConnected: isConnected ?? () => true,
        activity: activity,
        onImport: onImport,
        resolveDestination: (_) =>
            PrivateImportDestination(Directory.systemTemp),
        disposeCalendar: disposeCalendar,
      ),
    ),
  );
}

Future<GalleryPreferences> _calendarPreferences() async {
  final preferences = GalleryPreferences(store: _MemoryPreferenceStore());
  addTearDown(preferences.dispose);
  await preferences.ready;
  return preferences;
}

void _usePhoneViewport(
  WidgetTester tester, {
  Size size = const Size(390, 844),
}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _scrollCalendar(WidgetTester tester, double dy) async {
  await tester.drag(find.byType(SingleChildScrollView), Offset(0, dy));
  await tester.pumpAndSettle();
}

Future<void> _chooseFormat(WidgetTester tester, String label) async {
  final shortcut = find.text('筛选与显示');
  await tester.ensureVisible(shortcut);
  await tester.tap(shortcut);
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(
      of: find.byType(GalleryDisplaySheet),
      matching: find.text(label),
    ),
  );
  await tester.tap(find.byTooltip('关闭筛选'));
  await tester.pumpAndSettle();
}

Future<void> _expectSyncDisabled(WidgetTester tester) async {
  await tester.tap(find.byTooltip('更多'));
  await _pumpRoute(tester);
  expect(
    tester
        .widget<PopupMenuItem<String>>(
          find.widgetWithText(PopupMenuItem<String>, '立即同步'),
        )
        .enabled,
    isFalse,
  );
  await tester.binding.handlePopRoute();
  await _pumpRoute(tester);
}

String _syncTimeLabel(DateTime value) {
  final local = value.toLocal();
  final now = DateTime.now();
  final time =
      '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  if (local.year == now.year &&
      local.month == now.month &&
      local.day == now.day) {
    return time;
  }
  return '${local.month}月${local.day}日 $time';
}

ThemeData _schemeTheme(Brightness brightness) {
  final scheme = brightness == Brightness.dark
      ? const ColorScheme.dark(
          primary: Color(0xFF9CC3E8),
          onPrimary: Color(0xFF102A3E),
          secondary: Color(0xFFB4C4D4),
          onSecondary: Color(0xFF1F2D39),
          surface: Color(0xFF15181C),
          onSurface: Color(0xFFE7E9EC),
          onSurfaceVariant: Color(0xFFC0C8D0),
          outline: Color(0xFF8B949D),
          outlineVariant: Color(0xFF474F57),
          error: Color(0xFFFFB4AB),
          onError: Color(0xFF690005),
          tertiaryContainer: Color(0xFF4F3E00),
          onTertiaryContainer: Color(0xFFFFE08A),
        )
      : const ColorScheme.light(
          primary: Color(0xFF2F638A),
          onPrimary: Color(0xFFFFFFFF),
          secondary: Color(0xFF506070),
          onSecondary: Color(0xFFFFFFFF),
          surface: Color(0xFFFDFDFD),
          onSurface: Color(0xFF1C2024),
          onSurfaceVariant: Color(0xFF5A646E),
          outline: Color(0xFFC5CCD3),
          outlineVariant: Color(0xFFD6DCE1),
          error: Color(0xFFB3261E),
          onError: Color(0xFFFFFFFF),
          tertiaryContainer: Color(0xFFFFEDC2),
          onTertiaryContainer: Color(0xFF4C3A00),
        );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: brightness == Brightness.dark
        ? const Color(0xFF0E1013)
        : const Color(0xFFF2F4F6),
  );
}

double _contrastRatio(Color first, Color second) {
  final a = first.computeLuminance();
  final b = second.computeLuminance();
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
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
      await tester.binding.handlePopRoute();
      await _pumpRoute(tester);
      expect(
        find.descendant(
          of: find.byType(CameraCalendarScreen),
          matching: find.text('共 12 个文件 · 全部格式'),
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

      await tester.binding.handlePopRoute();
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

      await tester.binding.handlePopRoute();
      await _pumpRoute(tester);
      expect(find.byType(GalleryScreen), findsOneWidget);
      expect(find.textContaining('25 项 · 25 个文件 ·'), findsOneWidget);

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
    await tester.binding.handlePopRoute();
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
    await tester.binding.handlePopRoute();
    await _pumpRoute(tester);
    expect(_textIn<GalleryScreen>('已选 2 个文件'), findsOneWidget);
    await tester.binding.handlePopRoute();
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

  testWidgets(
    'offline browsing keeps cached dates, disables transfers, and reconnects',
    (tester) async {
      _usePhoneViewport(tester);
      final now = DateTime.now();
      final firstDate = DateTime(now.year, now.month, 5);
      final secondDate = DateTime(now.year, now.month, 6);
      final thirdDate = DateTime(now.year, now.month, 7);
      final first = calendarPhoto('first', firstDate);
      final second = calendarPhoto('second', secondDate);
      final third = calendarPhoto('third', thirdDate);
      final store = MemoryMetadataStore(
        CameraMetadataSnapshot(
          cameraId: 'camera-1',
          files: [first, second],
          savedAt: DateTime.utc(2026, 12, 15, 9, 41),
          sourceSignature: 'cached-sig',
        ),
      );
      final adapter = FakeCalendarAdapter(files: [second, third])
        ..metadataSignature = 'cached-sig'
        ..sourceSignature = 'cached-sig';
      var connected = false;
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
        isConnected: () => connected,
      );
      final preferences = GalleryPreferences(store: _MemoryPreferenceStore());
      addTearDown(preferences.dispose);
      await preferences.ready;
      final activity = ValueNotifier(0);
      addTearDown(activity.dispose);
      final imported = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: CameraCalendarScreen(
            calendar: controller,
            adapter: adapter,
            preferences: preferences,
            cameraName: 'Sony ZV-E10',
            cameraId: 'camera-1',
            isConnected: () => connected,
            activity: activity,
            onImport: (files, _) async {
              imported.addAll(files.map((file) => file.id));
            },
            resolveDestination: (_) =>
                PrivateImportDestination(Directory.systemTemp),
            disposeCalendar: true,
          ),
        ),
      );
      await _pumpUntil(tester, () => controller.cacheLoaded);
      controller.selection.toggleFile(second);
      await tester.pump();

      final importButton = find.ancestor(
        of: find.text('导入'),
        matching: find.byType(FilledButton),
      );
      expect(controller.hasSnapshot, isTrue);
      expect(controller.isStale, isTrue);
      expect(adapter.refreshes, 0);
      expect(
        tester.widget<TextButton>(_dayButton(firstDate)).onPressed,
        isNotNull,
      );
      expect(
        tester.widget<TextButton>(_dayButton(secondDate)).onPressed,
        isNotNull,
      );
      expect(find.textContaining('缓存可能已过期'), findsOneWidget);
      expect(find.text('离线缓存'), findsOneWidget);
      await _expectSyncDisabled(tester);
      expect(tester.widget<FilledButton>(importButton).onPressed, isNull);

      await tester.tap(_dayButton(secondDate));
      await _pumpRoute(tester);
      expect(find.byType(GalleryScreen), findsOneWidget);
      expect(find.textContaining('· 离线缓存'), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-second')), findsOneWidget);
      expect(tester.widget<FilledButton>(importButton).onPressed, isNull);

      await tester.tap(find.byKey(const ValueKey('preview-second')));
      await _pumpRoute(tester);
      expect(find.byType(PhotoPreviewScreen), findsOneWidget);
      expect(find.text('查看并保存原图'), findsNothing);
      await tester.binding.handlePopRoute();
      await _pumpRoute(tester);
      expect(find.byType(GalleryScreen), findsOneWidget);

      await tester.binding.handlePopRoute();
      await _pumpRoute(tester);

      connected = true;
      activity.value++;
      await _pumpUntil(
        tester,
        () => adapter.refreshes == 1 && !controller.isScanning,
      );
      await tester.pump();

      expect(adapter.refreshRequests.single.cached.keys, {'first', 'second'});
      expect(controller.countsByDay, {
        _dateKey(secondDate): 1,
        _dateKey(thirdDate): 1,
      });
      expect(
        tester.widget<TextButton>(_dayButton(firstDate)).onPressed,
        isNull,
      );
      expect(find.textContaining('缓存可能已过期'), findsNothing);
      expect(controller.selection.ids, {'second'});
      await tester.pump();
      expect(tester.widget<FilledButton>(importButton).onPressed, isNotNull);
      expect(imported, isEmpty);
    },
  );

  testWidgets(
    'month counts physical files, format filters update counts, and unknown/all files open',
    (tester) async {
      _usePhoneViewport(tester);
      final now = DateTime.now();
      final shotDate = DateTime(now.year, now.month, 12);
      final singleDate = DateTime(now.year, now.month, 10);
      final raw = calendarPhoto('raw', shotDate, name: 'DSC0001.ARW');
      final jpeg = calendarPhoto('jpeg', shotDate, name: 'DSC0001.JPG');
      final single = calendarPhoto('single', singleDate);
      final unknown = calendarPhoto('unknown', null, name: 'NO_DATE.ARW');
      final adapter = FakeCalendarAdapter(files: [raw, jpeg, single, unknown]);
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: MemoryMetadataStore(),
      );
      final preferences = await _calendarPreferences();
      await _mountCalendar(
        tester,
        calendar: controller,
        adapter: adapter,
        preferences: preferences,
      );
      await _pumpUntil(
        tester,
        () => controller.hasSnapshot && !controller.isScanning,
      );
      await tester.pump();

      expect(controller.countsByDay, {
        _dateKey(shotDate): 2,
        _dateKey(singleDate): 1,
        'unknown': 1,
      });
      expect(controller.filters.first.count, 4);
      expect(
        controller.filters
            .singleWhere((filter) => filter.format == CameraFileFormat.raw)
            .count,
        2,
      );
      expect(
        controller.filters
            .singleWhere((filter) => filter.format == CameraFileFormat.jpeg)
            .count,
        2,
      );
      expect(find.textContaining('共 4 个文件 ·'), findsOneWidget);
      expect(find.text('未知日期'), findsOneWidget);
      expect(
        find.descendant(of: _dayButton(shotDate), matching: find.text('2 个')),
        findsOneWidget,
      );

      await _chooseFormat(tester, 'JPEG');
      expect(controller.totalCount, 2);
      expect(controller.countsByDay, {
        _dateKey(shotDate): 1,
        _dateKey(singleDate): 1,
      });
      expect(find.textContaining('共 2 个文件 ·'), findsOneWidget);
      expect(find.text('未知日期'), findsNothing);
      expect(
        find.descendant(of: _dayButton(shotDate), matching: find.text('1 个')),
        findsOneWidget,
      );

      await _chooseFormat(tester, 'RAW');
      expect(controller.totalCount, 2);
      expect(controller.countsByDay, {_dateKey(shotDate): 1, 'unknown': 1});
      expect(find.text('未知日期'), findsOneWidget);
      expect(find.textContaining('共 2 个文件 ·'), findsOneWidget);

      await _scrollCalendar(tester, -220);
      await tester.tap(find.text('未知日期'));
      await _pumpRoute(tester);
      expect(find.byType(GalleryScreen), findsOneWidget);
      expect(find.textContaining('未知日期', findRichText: true), findsOneWidget);
      expect(
        find.byKey(const ValueKey('preview-unknown')).hitTestable(),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('preview-jpeg')), findsNothing);
      expect(find.textContaining('2 项 · 2 个文件 ·'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await _pumpRoute(tester);

      await _scrollCalendar(tester, 400);
      await _chooseFormat(tester, '全部');
      await _scrollCalendar(tester, -220);
      await tester.tap(find.text('全部文件'));
      await _pumpRoute(tester);
      expect(find.byType(GalleryScreen), findsOneWidget);
      expect(find.textContaining('4 项 · 4 个文件 ·'), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-raw')), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-jpeg')), findsOneWidget);
    },
  );

  testWidgets(
    'opening a date anchors the full gallery and returning keeps month and results',
    (tester) async {
      _usePhoneViewport(tester);
      final now = DateTime.now();
      final previousMonth = DateTime(now.year, now.month - 1, 15);
      final earlier = DateTime(now.year, now.month, 5);
      final later = DateTime(now.year, now.month, 20);
      final previous = [
        calendarPhoto('prev-0', previousMonth),
        calendarPhoto('prev-1', previousMonth),
      ];
      final adapter = FakeCalendarAdapter(
        files: [
          ...previous,
          calendarPhoto('earlier', earlier),
          calendarPhoto('later', later),
        ],
      );
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: MemoryMetadataStore(),
      );
      final preferences = await _calendarPreferences();
      await _mountCalendar(
        tester,
        calendar: controller,
        adapter: adapter,
        preferences: preferences,
      );
      await _pumpUntil(
        tester,
        () => controller.hasSnapshot && !controller.isScanning,
      );
      await tester.pump();
      expect(find.text('${now.year} 年 ${now.month} 月'), findsOneWidget);

      await tester.tap(find.byTooltip('上个月'));
      await tester.pumpAndSettle();
      expect(
        find.text('${previousMonth.year} 年 ${previousMonth.month} 月'),
        findsOneWidget,
      );
      expect(
        tester.widget<TextButton>(_dayButton(previousMonth)).onPressed,
        isNotNull,
      );
      expect(
        find.descendant(
          of: _dayButton(previousMonth),
          matching: find.text('2 个'),
        ),
        findsOneWidget,
      );

      await tester.tap(_dayButton(previousMonth));
      await _pumpRoute(tester);
      expect(find.byType(GalleryScreen), findsOneWidget);
      final anchoredHeader = find.textContaining(
        '${previousMonth.month} 月 15 日',
        findRichText: true,
      );
      expect(anchoredHeader, findsOneWidget);
      expect(anchoredHeader.hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(anchoredHeader).dy, lessThan(250));
      expect(
        find
            .textContaining('${later.month} 月 20 日', findRichText: true)
            .hitTestable(),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('preview-prev-0')).hitTestable(),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('preview-prev-1')).hitTestable(),
        findsOneWidget,
      );

      await tester.binding.handlePopRoute();
      await _pumpRoute(tester);
      expect(
        find.text('${previousMonth.year} 年 ${previousMonth.month} 月'),
        findsOneWidget,
      );
      expect(
        tester.widget<TextButton>(_dayButton(previousMonth)).onPressed,
        isNotNull,
      );
      expect(
        find.descendant(
          of: _dayButton(previousMonth),
          matching: find.text('2 个'),
        ),
        findsOneWidget,
      );
      expect(controller.countsByDay, {
        _dateKey(previousMonth): 2,
        _dateKey(earlier): 1,
        _dateKey(later): 1,
      });
    },
  );

  testWidgets('month paging, year selection, and empty months stay usable', (
    tester,
  ) async {
    _usePhoneViewport(tester);
    final now = DateTime.now();
    final date = DateTime(now.year, now.month, 10);
    final adapter = FakeCalendarAdapter(files: [calendarPhoto('only', date)]);
    final controller = CameraCalendarController(
      adapter: adapter,
      cameraId: 'camera-1',
      store: MemoryMetadataStore(),
    );
    final preferences = await _calendarPreferences();
    await _mountCalendar(
      tester,
      calendar: controller,
      adapter: adapter,
      preferences: preferences,
    );
    await _pumpUntil(
      tester,
      () => controller.hasSnapshot && !controller.isScanning,
    );
    await tester.pump();
    expect(find.text('${now.year} 年 ${now.month} 月'), findsOneWidget);
    expect(tester.widget<TextButton>(_dayButton(date)).onPressed, isNotNull);

    final nextMonth = DateTime(now.year, now.month + 1);
    await tester.tap(find.byTooltip('下个月'));
    await tester.pumpAndSettle();
    expect(
      find.text('${nextMonth.year} 年 ${nextMonth.month} 月'),
      findsOneWidget,
    );
    final dayButtons = find.byWidgetPredicate(
      (widget) =>
          widget is TextButton &&
          widget.key is ValueKey<String> &&
          (widget.key! as ValueKey<String>).value.startsWith('calendar-day-'),
    );
    expect(dayButtons, findsWidgets);
    expect(
      dayButtons.evaluate().where(
        (element) => (element.widget as TextButton).onPressed != null,
      ),
      isEmpty,
    );
    expect(find.textContaining('共 1 个文件 ·'), findsOneWidget);

    await tester.tap(find.byTooltip('上个月'));
    await tester.pumpAndSettle();
    expect(find.text('${now.year} 年 ${now.month} 月'), findsOneWidget);
    expect(tester.widget<TextButton>(_dayButton(date)).onPressed, isNotNull);

    await tester.tap(find.text('${now.year} 年 ${now.month} 月'));
    await tester.pumpAndSettle();
    expect(find.text('选择年份'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey<int>(now.year - 1)));
    await tester.pumpAndSettle();
    expect(find.text('选择年份'), findsNothing);
    expect(find.text('${now.year - 1} 年 ${now.month} 月'), findsOneWidget);

    final afterYear = DateTime(now.year - 1, now.month + 1);
    await tester.tap(find.byTooltip('下个月'));
    await tester.pumpAndSettle();
    expect(
      find.text('${afterYear.year} 年 ${afterYear.month} 月'),
      findsOneWidget,
    );
  });

  testWidgets(
    'complete cache shows last sync, keeps snapshot on failed calibration, then retries',
    (tester) async {
      _usePhoneViewport(tester);
      final now = DateTime.now();
      final first = calendarPhoto('first', DateTime(now.year, now.month, 5));
      final second = calendarPhoto('second', DateTime(now.year, now.month, 6));
      final third = calendarPhoto('third', DateTime(now.year, now.month, 7));
      final savedAt = now.subtract(const Duration(minutes: 2));
      final store = MemoryMetadataStore(
        CameraMetadataSnapshot(
          cameraId: 'camera-1',
          files: [first, second],
          savedAt: savedAt,
          sourceSignature: 'cached-sig',
        ),
      );
      final gate = Completer<CameraMetadataRefresh>();
      final adapter = FakeCalendarAdapter(files: [first, third])
        ..metadataSignature = 'cached-sig'
        ..sourceSignature = 'cached-sig'
        ..gate = gate;
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      final preferences = await _calendarPreferences();
      await _mountCalendar(
        tester,
        calendar: controller,
        adapter: adapter,
        preferences: preferences,
      );
      await _pumpUntil(
        tester,
        () =>
            controller.cacheLoaded &&
            adapter.refreshes == 1 &&
            controller.isScanning,
      );
      await tester.pump();

      expect(controller.hasSnapshot, isTrue);
      expect(controller.countsByDay, {
        _dateKey(first.capturedAt!): 1,
        _dateKey(second.capturedAt!): 1,
      });
      expect(
        find.textContaining('上次同步 ${_syncTimeLabel(savedAt)}'),
        findsOneWidget,
      );
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await _expectSyncDisabled(tester);

      gate.completeError(StateError('incremental calibration failed'));
      await _pumpUntil(
        tester,
        () => !controller.isScanning && controller.error != null,
      );
      await tester.pump();

      expect(controller.hasSnapshot, isTrue);
      expect(controller.files.map((file) => file.id), {'first', 'second'});
      expect(controller.countsByDay, {
        _dateKey(first.capturedAt!): 1,
        _dateKey(second.capturedAt!): 1,
      });
      expect(controller.lastSync, savedAt);
      expect(store.writes, isEmpty);
      expect(find.text('同步失败，仍显示上次完整结果'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      adapter.files = [second, third];
      await tester.tap(find.text('重试'));
      await _pumpUntil(
        tester,
        () => adapter.refreshes == 2 && !controller.isScanning,
      );
      await tester.pump();

      expect(controller.error, isNull);
      expect(controller.hasSnapshot, isTrue);
      expect(controller.countsByDay, {
        _dateKey(second.capturedAt!): 1,
        _dateKey(third.capturedAt!): 1,
      });
      expect(adapter.refreshRequests.last.forceFull, isFalse);
      expect(store.writes, hasLength(1));
      expect(store.writes.single.files.map((file) => file.id), {
        'second',
        'third',
      });
      expect(find.text('同步失败，仍显示上次完整结果'), findsNothing);
      expect(find.text('重试'), findsNothing);
      expect(find.textContaining('上次同步'), findsOneWidget);

      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('立即同步'));
      await _pumpUntil(
        tester,
        () => adapter.refreshes == 3 && !controller.isScanning,
      );
      await tester.pump();
      expect(adapter.refreshRequests.last.forceFull, isFalse);
      expect(controller.error, isNull);
    },
  );

  testWidgets(
    'partial scan shows progress, keeps partial results when interrupted, and retries',
    (tester) async {
      _usePhoneViewport(tester);
      final now = DateTime.now();
      final first = calendarPhoto('first', DateTime(now.year, now.month, 5));
      final second = calendarPhoto('second', DateTime(now.year, now.month, 6));
      final store = MemoryMetadataStore();
      final gate = Completer<CameraMetadataRefresh>();
      final adapter = FakeCalendarAdapter(files: [first, second])
        ..metadataSignature = 'sig'
        ..sourceSignature = 'sig'
        ..progress = CameraMetadataRefresh(
          files: [first],
          complete: false,
          sourceSignature: 'sig',
        )
        ..gate = gate;
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      final preferences = await _calendarPreferences();
      await _mountCalendar(
        tester,
        calendar: controller,
        adapter: adapter,
        preferences: preferences,
      );
      await _pumpUntil(
        tester,
        () => controller.cacheLoaded && adapter.refreshes == 1,
      );
      await tester.pump();

      expect(controller.hasSnapshot, isFalse);
      expect(controller.isScanning, isTrue);
      expect(controller.countsByDay, {_dateKey(first.capturedAt!): 1});
      expect(store.writes, isEmpty);
      expect(find.text('扫描中 · 已发现 1 个文件'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      expect(find.textContaining('共 1 个文件 ·'), findsOneWidget);
      expect(
        tester.widget<TextButton>(_dayButton(first.capturedAt!)).onPressed,
        isNotNull,
      );
      expect(
        tester.widget<TextButton>(_dayButton(second.capturedAt!)).onPressed,
        isNull,
      );

      gate.completeError(StateError('scan interrupted'));
      await _pumpUntil(
        tester,
        () => !controller.isScanning && controller.error != null,
      );
      await tester.pump();

      expect(controller.hasSnapshot, isFalse);
      expect(controller.countsByDay, {_dateKey(first.capturedAt!): 1});
      expect(store.writes, isEmpty);
      expect(find.textContaining('尚未同步'), findsOneWidget);
      expect(find.text('扫描中断，结果未完整'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.textContaining('共 1 个文件 ·'), findsOneWidget);

      adapter
        ..files = [first, second]
        ..progress = null;
      await tester.tap(find.text('重试'));
      await _pumpUntil(
        tester,
        () =>
            adapter.refreshes == 2 &&
            controller.hasSnapshot &&
            !controller.isScanning,
      );
      await tester.pump();

      expect(controller.error, isNull);
      expect(controller.countsByDay, {
        _dateKey(first.capturedAt!): 1,
        _dateKey(second.capturedAt!): 1,
      });
      expect(store.writes, hasLength(1));
      expect(find.text('扫描中断，结果未完整'), findsNothing);
      expect(find.text('重试'), findsNothing);
      expect(find.textContaining('上次同步'), findsOneWidget);
      expect(find.textContaining('共 2 个文件 ·'), findsOneWidget);
      expect(
        tester.widget<TextButton>(_dayButton(second.capturedAt!)).onPressed,
        isNotNull,
      );
    },
  );

  testWidgets('full rebuild requires confirmation before forcing a full scan', (
    tester,
  ) async {
    _usePhoneViewport(tester);
    final now = DateTime.now();
    final adapter = FakeCalendarAdapter(
      files: [
        calendarPhoto('first', DateTime(now.year, now.month, 5)),
        calendarPhoto('second', DateTime(now.year, now.month, 6)),
      ],
    );
    final controller = CameraCalendarController(
      adapter: adapter,
      cameraId: 'camera-1',
      store: MemoryMetadataStore(),
    );
    final preferences = await _calendarPreferences();
    await _mountCalendar(
      tester,
      calendar: controller,
      adapter: adapter,
      preferences: preferences,
    );
    await _pumpUntil(
      tester,
      () => controller.hasSnapshot && !controller.isScanning,
    );
    await tester.pump();
    final initialRefreshes = adapter.refreshes;

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完整重建元信息'));
    await tester.pumpAndSettle();
    expect(find.text('完整重建元信息？'), findsOneWidget);
    expect(adapter.refreshes, initialRefreshes);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('完整重建元信息？'), findsNothing);
    expect(adapter.refreshes, initialRefreshes);

    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完整重建元信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始重建'));
    await _pumpUntil(
      tester,
      () => adapter.refreshes == initialRefreshes + 1 && !controller.isScanning,
    );
    await tester.pump();
    expect(adapter.refreshRequests.last.forceFull, isTrue);
    expect(controller.hasSnapshot, isTrue);
    expect(controller.error, isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      '${brightness.name} theme keeps calendar and gallery surfaces readable',
      (tester) async {
        _usePhoneViewport(tester);
        final now = DateTime.now();
        final date = DateTime(now.year, now.month, 12);
        final files = [
          calendarPhoto('first', date),
          calendarPhoto('second', date),
        ];
        final store = MemoryMetadataStore(
          CameraMetadataSnapshot(
            cameraId: 'camera-1',
            files: files,
            savedAt: DateTime.now().subtract(const Duration(minutes: 3)),
            sourceSignature: 'cached-sig',
          ),
        );
        final adapter = FakeCalendarAdapter(files: files)
          ..metadataSignature = 'cached-sig'
          ..sourceSignature = 'cached-sig';
        final controller = CameraCalendarController(
          adapter: adapter,
          cameraId: 'camera-1',
          store: store,
          isConnected: () => false,
        );
        final preferences = await _calendarPreferences();
        await _mountCalendar(
          tester,
          calendar: controller,
          adapter: adapter,
          preferences: preferences,
          isConnected: () => false,
          onImport: (files, _) async {},
          theme: _schemeTheme(brightness),
        );
        await _pumpUntil(tester, () => controller.cacheLoaded);
        await tester.pump();

        final warningText = find.textContaining('缓存可能已过期');
        expect(warningText, findsOneWidget);
        final warningBox = tester.widget<Material>(
          find.ancestor(of: warningText, matching: find.byType(Material)).first,
        );
        final warningBg = warningBox.color!;
        final warningFg = tester.widget<Text>(warningText).style!.color!;
        expect(
          warningBg.computeLuminance(),
          brightness == Brightness.dark ? lessThan(0.25) : greaterThan(0.5),
        );
        expect(_contrastRatio(warningFg, warningBg), greaterThanOrEqualTo(4.5));

        final dayButton = tester.widget<TextButton>(_dayButton(date));
        final dayBg = dayButton.style!.backgroundColor!.resolve({})!;
        expect(dayBg.computeLuminance(), lessThan(0.25));
        final dayNumber = find.descendant(
          of: _dayButton(date),
          matching: find.text('12'),
        );
        final dayFg = tester.widget<Text>(dayNumber).style!.color!;
        expect(_contrastRatio(dayFg, dayBg), greaterThanOrEqualTo(4.5));
        final dayCount = find.descendant(
          of: _dayButton(date),
          matching: find.text('2 个'),
        );
        final countFg = tester.widget<Text>(dayCount).style!.color!;
        expect(_contrastRatio(countFg, dayBg), greaterThanOrEqualTo(4.5));

        final barBox = tester.widget<Container>(
          find
              .descendant(
                of: find.byType(GallerySelectionBar),
                matching: find.byType(Container),
              )
              .first,
        );
        final barBg = (barBox.decoration! as BoxDecoration).color!;
        expect(
          barBg.computeLuminance(),
          brightness == Brightness.dark ? lessThan(0.25) : greaterThan(0.6),
        );

        await tester.tap(_dayButton(date));
        await _pumpRoute(tester);
        expect(find.byType(GalleryScreen), findsOneWidget);
        final notice = find.textContaining('· 离线缓存');
        expect(notice, findsOneWidget);
        final noticeColor = tester.widget<Text>(notice).style!.color!;
        final scaffoldBg = _schemeTheme(brightness).scaffoldBackgroundColor;
        expect(
          _contrastRatio(noticeColor, scaffoldBg),
          greaterThanOrEqualTo(4.5),
        );

        final tile = find.byType(CameraFileTile).first;
        final tileMaterial = tester.widget<Material>(
          find.descendant(of: tile, matching: find.byType(Material)).first,
        );
        final tileBg = tileMaterial.color!;
        expect(
          tileBg.computeLuminance(),
          brightness == Brightness.dark ? lessThan(0.25) : greaterThan(0.6),
        );
        expect(
          find.descendant(of: tile, matching: find.text('first.JPG')),
          findsNothing,
        );
        expect(find.bySemanticsLabel(RegExp(r'预览 first\.JPG')), findsOneWidget);
        final label = tester.widget<Text>(
          find.descendant(of: tile, matching: find.text('JPEG')),
        );
        final overlay = find.descendant(
          of: tile,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.decoration is BoxDecoration &&
                (widget.decoration as BoxDecoration).gradient != null,
          ),
        );
        final gradient =
            (tester.widget<DecoratedBox>(overlay).decoration as BoxDecoration)
                .gradient!;
        expect(
          _contrastRatio(
            label.style!.color!,
            Color.alphaBlend(gradient.colors.last, tileBg),
          ),
          greaterThanOrEqualTo(4.5),
        );
        final thumbnailBox = tester.widget<ColoredBox>(
          find
              .descendant(
                of: find.byType(CameraThumbnail).first,
                matching: find.byType(ColoredBox),
              )
              .first,
        );
        expect(
          thumbnailBox.color.computeLuminance(),
          brightness == Brightness.dark ? lessThan(0.25) : greaterThan(0.5),
        );
      },
    );
  }

  for (final brightness in Brightness.values) {
    for (final size in const [
      Size(390, 844),
      Size(844, 390),
      Size(668, 1069),
      Size(1069, 668),
      Size(1280, 800),
    ]) {
      final orientation = size.width > size.height ? 'landscape' : 'portrait';
      testWidgets(
        '$orientation ${brightness.name} $size layout stays usable without overflow',
        (tester) async {
          _usePhoneViewport(tester, size: size);
          final now = DateTime.now();
          final date = DateTime(now.year, now.month, 12);
          final files = [
            calendarPhoto('first', date),
            calendarPhoto('second', date),
          ];
          final store = MemoryMetadataStore(
            CameraMetadataSnapshot(
              cameraId: 'camera-1',
              files: files,
              savedAt: DateTime.now().subtract(const Duration(minutes: 4)),
              sourceSignature: 'cached-sig',
            ),
          );
          final adapter = FakeCalendarAdapter(files: files)
            ..metadataSignature = 'cached-sig'
            ..sourceSignature = 'cached-sig';
          final controller = CameraCalendarController(
            adapter: adapter,
            cameraId: 'camera-1',
            store: store,
            isConnected: () => false,
          );
          final preferences = await _calendarPreferences();
          await _mountCalendar(
            tester,
            calendar: controller,
            adapter: adapter,
            preferences: preferences,
            isConnected: () => false,
            onImport: (files, _) async {},
            theme: _schemeTheme(brightness),
          );
          await _pumpUntil(tester, () => controller.cacheLoaded);
          await tester.pump();
          expect(tester.takeException(), isNull);
          final tabletWide =
              size.shortestSide >= 600 && size.width > size.height;
          if (tabletWide) {
            final month = tester.getRect(find.byType(PageView));
            expect(month.width, greaterThan(size.width * .9));
            expect(month.bottom, greaterThan(size.height - 115));
            expect(
              tester.getCenter(find.text('筛选与显示')).dx,
              greaterThan(size.width / 2),
            );
          }

          await tester.tap(_dayButton(date));
          await _pumpRoute(tester);
          expect(find.byType(GalleryScreen), findsOneWidget);
          expect(find.byType(CameraFileTile), findsWidgets);
          expect(tester.takeException(), isNull);
          await tester.binding.handlePopRoute();
          await _pumpRoute(tester);

          if (!tabletWide) await _scrollCalendar(tester, 500);
          final monthLabel = find.text('${now.year} 年 ${now.month} 月');
          await tester.tap(monthLabel);
          await tester.pumpAndSettle();
          expect(find.text('选择年份'), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
        },
      );
    }
  }
}
