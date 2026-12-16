import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:camport/app/app_theme.dart';
import 'package:camport/data/adapters/fixture_camera_adapter.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/data/local/shared_storage.dart';
import 'package:camport/domain/ports/camera_metadata_source.dart';
import 'package:camport/domain/ports/import_destination.dart';
import 'package:camport/features/gallery/camera_calendar_controller.dart';
import 'package:camport/features/gallery/gallery_screen.dart';
import 'package:camport/features/gallery/format_filter_row.dart';
import 'package:camport/features/gallery/preview_import_result.dart';
import 'package:camport/features/gallery/photo_preview_layout.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:image/image.dart' as img;

import 'gallery_paging_test.dart' show dated;
import 'calendar_fixtures.dart';

import 'gallery_test.dart' show MemoryStore, ListingAdapter;

Future<GalleryPreferences> openGallery(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1,
  ThemeData? theme,
  CameraAdapter? adapter,
  String? cameraName,
  String? cameraId,
  Future<void> Function(List<CameraFile>, ImportDestination)? onImport,
  VoidCallback? onOpenQueue,
  Future<PreviewImportResult> Function(List<CameraFile>)? onImportForView,
  Future<PreviewImportResult> Function(CameraFile file, TransferJob job)?
  onRetryDownload,
  Future<Uint8List> Function(String path)? onReadSavedPhoto,
  Iterable<TransferJob> Function()? importedJobs,
  Future<Uint8List> Function(TransferJob job)? readImportedPhoto,
  ImportDestination Function(String kind)? resolveDestination,
  bool hasSharedStorage = false,
  bool Function()? isConnected,
  Listenable? activity,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final prefs = GalleryPreferences(store: MemoryStore());
  addTearDown(prefs.dispose);
  await prefs.ready;
  prefs.setMergeRawJpeg(true);
  await tester.pumpWidget(
    MaterialApp(
      theme: theme ?? AppTheme.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: GalleryScreen(
        adapter: adapter ?? FixtureCameraAdapter(),
        preferences: prefs,
        cameraName: cameraName,
        cameraId: cameraId,
        onImport: onImport,
        onOpenQueue: onOpenQueue,
        onImportForView: onImportForView,
        onRetryDownload: onRetryDownload,
        onReadSavedPhoto: onReadSavedPhoto,
        importedJobs: importedJobs,
        readImportedPhoto: readImportedPhoto,
        isConnected: isConnected,
        activity: activity,
        resolveDestination:
            resolveDestination ??
            (_) => PrivateImportDestination(Directory.systemTemp),
        hasSharedStorage: hasSharedStorage,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return prefs;
}

Future<void> openFilters(WidgetTester tester) async {
  await tester.tap(find.byTooltip('更多'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('筛选与显示'));
  await tester.pumpAndSettle();
}

Finder gallerySetting(String label) => find.descendant(
  of: find.byType(GalleryDisplaySheet),
  matching: find.text(label),
);

void main() {
  testWidgets('partial calendar progress does not cancel the gallery scan', (
    tester,
  ) async {
    final date = DateTime.now();
    final first = calendarPhoto('calendar-first', date);
    final second = calendarPhoto('calendar-second', date);
    final firstGate = Completer<CameraMetadataRefresh>();
    final calendarAdapter = FakeCalendarAdapter(files: [first])
      ..metadataSignature = 'sig'
      ..sourceSignature = 'sig'
      ..progress = CameraMetadataRefresh(
        files: [first],
        complete: false,
        sourceSignature: 'sig',
      )
      ..gate = firstGate;
    final calendar = CameraCalendarController(
      adapter: calendarAdapter,
      cameraId: 'camera-1',
      store: MemoryMetadataStore(),
    );
    addTearDown(calendar.dispose);
    final calendarRun = calendar.ready;
    await tester.runAsync(() async {
      for (var index = 0; index < 8; index++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    firstGate.completeError(StateError('scan interrupted'));
    await tester.runAsync(() => calendarRun);
    expect(calendar.totalCount, 1);

    final adapter = ScreenDatedAdapter();
    final prefs = GalleryPreferences(store: MemoryStore());
    addTearDown(prefs.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: GalleryScreen(
          adapter: adapter,
          calendar: calendar,
          preferences: prefs,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(adapter.cursors, [null, 'page-2']);

    final nextGate = Completer<CameraMetadataRefresh>();
    calendarAdapter
      ..files = [first, second]
      ..progress = CameraMetadataRefresh(
        files: [first, second],
        complete: false,
        sourceSignature: 'sig',
      )
      ..gate = nextGate;
    final refresh = calendar.refresh();
    await tester.runAsync(() async {
      for (var index = 0; index < 8; index++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
    expect(calendar.totalCount, 2);

    adapter.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('4 项 · 4 个文件 ·'), findsOneWidget);

    nextGate.complete(
      CameraMetadataRefresh(files: [first, second], sourceSignature: 'sig'),
    );
    await tester.runAsync(() => refresh);
  });

  testWidgets('a new session restarts scanning even inside preview', (
    tester,
  ) async {
    final adapter = ScreenDatedAdapter();
    final epoch = ValueNotifier(1);
    final prefs = GalleryPreferences(store: MemoryStore());
    addTearDown(epoch.dispose);
    addTearDown(prefs.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: GalleryScreen(
          adapter: adapter,
          activity: epoch,
          isConnected: () => epoch.value != 2,
          connectionEpoch: () => epoch.value,
          preferences: prefs,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('preview-new')));
    await tester.pumpAndSettle();
    final old = adapter.page;
    epoch.value = 2;
    await tester.pumpAndSettle();
    old.complete(CameraPage(items: [dated('stale', 14)], nextCursor: 'old'));
    await tester.pumpAndSettle();
    expect(adapter.cursors, [null, 'page-2']);
    adapter.page = Completer();
    epoch.value = 3;
    await tester.pumpAndSettle();
    expect(adapter.cursors, [null, 'page-2', null, 'page-2']);
    adapter.complete();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('全库结果 · 共 4 个文件'), findsOneWidget);
    expect(find.byKey(const ValueKey('preview-stale')), findsNothing);
  });

  testWidgets(
    'leaving the gallery cancels the scan even if a page arrives late',
    (tester) async {
      final adapter = ScreenDatedAdapter();
      await openGallery(tester, adapter: adapter);
      expect(find.text('扫描中 · 已扫描 3 个文件，结果未完整'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      adapter.page.complete(
        CameraPage(items: [dated('late', 11)], nextCursor: 'page-3'),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(adapter.cursors, [null, 'page-2']);
    },
  );

  testWidgets('a failed page stays partial until a successful retry', (
    tester,
  ) async {
    final adapter = ScreenDatedAdapter();
    await openGallery(tester, adapter: adapter);
    await tester.tap(find.byKey(const ValueKey('select-new')));
    await tester.pumpAndSettle();
    adapter.page.completeError(StateError('connection lost'));
    await tester.pumpAndSettle();
    expect(find.text('扫描暂停 · 已扫描 3 个文件，结果未完整'), findsOneWidget);
    expect(find.byKey(const ValueKey('preview-new')), findsOneWidget);
    expect(find.text('已选 1 个文件'), findsOneWidget);
    expect(adapter.cursors, [null, 'page-2']);
    adapter.page = Completer();
    await tester.tap(find.text('重试'));
    await tester.pump();
    final retry = adapter.page;
    adapter.page = Completer();
    retry.complete(
      CameraPage(items: [dated('middle', 11)], nextCursor: 'page-3'),
    );
    await tester.pumpAndSettle();
    expect(adapter.cursors, [null, 'page-2', 'page-2', 'page-3']);
    adapter.complete();
    await tester.pumpAndSettle();
    expect(find.text('全库结果 · 共 5 个文件'), findsOneWidget);
    expect(find.text('已选 1 个文件'), findsOneWidget);
  });

  testWidgets(
    'scan advances beyond the viewport and stays visible while scrolling',
    (tester) async {
      final adapter = ScreenDatedAdapter(
        firstPage: List.generate(20, (i) => dated('photo-$i', 10)),
      );
      await openGallery(tester, adapter: adapter);
      expect(find.byKey(const ValueKey('preview-photo-0')), findsOneWidget);
      adapter.page.complete(
        CameraPage(items: List.generate(4, (i) => dated('last-$i', 12))),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('preview-last-0')), findsOneWidget);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -800));
      await tester.pumpAndSettle();
      expect(find.text('全库结果 · 共 24 个文件').hitTestable(), findsOneWidget);
      await openFilters(tester);
      expect(gallerySetting('MP4'), findsOneWidget);
      expect(gallerySetting('AVCHD'), findsNothing);
    },
  );

  testWidgets('a date selected for one camera does not hide a second camera', (
    tester,
  ) async {
    final prefs = GalleryPreferences(store: MemoryStore());
    addTearDown(prefs.dispose);
    await prefs.ready;
    Future<void> showCamera(String id, int day) async {
      await tester.pumpWidget(
        MaterialApp(
          home: GalleryScreen(
            adapter: ListingAdapter([dated(id, day)]),
            cameraId: id,
            preferences: prefs,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await showCamera('first', 12);
    await tester.tap(find.text('全部日期'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('12'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('查看 11 月 12 日 · 共 1 个文件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看 11 月 12 日 · 共 1 个文件'));
    await tester.pumpAndSettle();
    expect(find.text('2026-11-12'), findsOneWidget);
    await showCamera('second', 10);
    expect(find.byKey(const ValueKey('preview-second')), findsOneWidget);
  });

  testWidgets(
    'switching cameras discards a late page from the previous camera',
    (tester) async {
      final first = DelayedFirstPageAdapter();
      final next = ListingAdapter([dated('second', 10)]);
      final prefs = GalleryPreferences(store: MemoryStore());
      addTearDown(prefs.dispose);
      await prefs.ready;
      await tester.pumpWidget(
        MaterialApp(
          home: GalleryScreen(
            adapter: first,
            cameraId: 'camera-a',
            preferences: prefs,
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: GalleryScreen(
            adapter: next,
            cameraId: 'camera-b',
            preferences: prefs,
          ),
        ),
      );
      first.complete();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('preview-second')), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-first')), findsNothing);
    },
  );

  testWidgets(
    'gallery marks scanned results partial and lets users filter unknown dates',
    (tester) async {
      final adapter = ScreenDatedAdapter();
      await openGallery(tester, adapter: adapter);
      expect(find.text('扫描中 · 已扫描 3 个文件，结果未完整'), findsOneWidget);
      await tester.tap(find.text('最新优先'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(
          CheckedPopupMenuItem<GalleryTimeOrder>,
          '拍摄时间 · 最早优先',
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('最早优先'), findsOneWidget);
      await tester.tap(find.text('全部日期'));
      await tester.pumpAndSettle();
      expect(find.text('选择拍摄日期'), findsOneWidget);
      expect(find.text('2026年11月'), findsOneWidget);
      await tester.tap(find.text('10'));
      await tester.pumpAndSettle();
      expect(find.text('查看 11 月 10 日 · 已扫描 1 个文件'), findsOneWidget);
      await tester.tap(find.text('未知日期'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看 未知日期 · 已扫描 1 个文件'));
      await tester.pumpAndSettle();
      expect(find.textContaining('1 项 · 1 个文件 ·'), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-unknown')), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-new')), findsNothing);
      expect(find.text('扫描中 · 已扫描 3 个文件，结果未完整'), findsOneWidget);
      adapter.complete();
      await tester.pumpAndSettle();
      expect(find.text('全库结果 · 共 4 个文件'), findsOneWidget);
    },
  );

  testWidgets(
    'inline format chips and the sheet filter the same physical files',
    (tester) async {
      await openGallery(tester);
      expect(find.widgetWithText(TextButton, 'PNG'), findsOneWidget);
      expect(find.textContaining('18 项 · 24 个文件 ·'), findsOneWidget);
      await openFilters(tester);
      expect(find.text('合并显示同名文件'), findsOneWidget);
      expect(gallerySetting('PNG'), findsOneWidget);
      await tester.tap(gallerySetting('PNG'));
      await tester.tap(find.byTooltip('关闭筛选'));
      await tester.pumpAndSettle();
      expect(find.textContaining('1 项 · 1 个文件 ·'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('select-jpeg-6')));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 个文件'), findsOneWidget);
      final importButton = find.ancestor(
        of: find.text('导入'),
        matching: find.byType(FilledButton),
      );
      expect(find.byTooltip('相机未连接，恢复连接后才能导入'), findsOneWidget);
      expect(tester.widget<FilledButton>(importButton).onPressed, isNull);
    },
  );

  testWidgets(
    'day header selects every physical file and shares partial and clear state',
    (tester) async {
      await openGallery(tester);
      expect(find.text('全选'), findsOneWidget);
      expect(find.text('取消全选'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('select-raw-1')));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 个文件'), findsOneWidget);
      expect(find.text('全选'), findsOneWidget);

      await tester.tap(find.text('全选'));
      await tester.pumpAndSettle();
      expect(find.text('已选 24 个文件'), findsOneWidget);
      expect(find.text('取消全选'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('select-raw-1')));
      await tester.pumpAndSettle();
      expect(find.text('已选 22 个文件'), findsOneWidget);
      expect(find.text('全选'), findsOneWidget);

      await tester.tap(find.text('清除'));
      await tester.pumpAndSettle();
      expect(find.text('已选 0 个文件'), findsOneWidget);
      expect(find.text('全选'), findsOneWidget);
    },
  );

  testWidgets('calendar gallery exposes time order in the display sheet', (
    tester,
  ) async {
    final date = DateTime.now();
    final calendarAdapter = FakeCalendarAdapter(
      files: [
        calendarPhoto('older', DateTime(date.year, date.month, 10)),
        calendarPhoto('newer', DateTime(date.year, date.month, 12)),
      ],
    );
    final calendar = CameraCalendarController(
      adapter: calendarAdapter,
      cameraId: 'camera-1',
      store: MemoryMetadataStore(),
    );
    addTearDown(calendar.dispose);
    await tester.runAsync(() => calendar.ready);
    final prefs = GalleryPreferences(store: MemoryStore());
    addTearDown(prefs.dispose);
    await prefs.ready;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: GalleryScreen(
          adapter: calendarAdapter,
          calendar: calendar,
          preferences: prefs,
          initialFiles: calendar.files,
          initialDate:
              '${date.year}-${date.month.toString().padLeft(2, '0')}-12',
          autoLoad: false,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await openFilters(tester);
    expect(find.text('拍摄时间'), findsOneWidget);
    expect(find.text('最新优先'), findsOneWidget);
    expect(find.text('最早优先'), findsOneWidget);

    await tester.tap(gallerySetting('最早优先'));
    await tester.pumpAndSettle();
    expect(prefs.timeOrder, GalleryTimeOrder.oldestFirst);
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();

    await openFilters(tester);
    expect(
      find.ancestor(
        of: gallerySetting('最早优先'),
        matching: find.byWidgetPredicate(
          (widget) => widget is Semantics && widget.properties.selected == true,
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'tile tap previews members without selection or rating controls',
    (tester) async {
      await openGallery(tester);
      await tester.tap(find.byKey(const ValueKey('preview-raw-1')));
      await tester.pumpAndSettle();
      expect(find.text('照片评分'), findsNothing);
      expect(find.text('DSC_0001.JPG'), findsOneWidget);
      expect(find.byKey(photoPreviewFormatTabKey('raw-1')), findsOneWidget);
      expect(find.byKey(photoPreviewFormatTabKey('jpeg-1')), findsOneWidget);
      expect(find.byTooltip('评分 4 星'), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('已选 0 个文件'), findsOneWidget);
      await tester.longPress(find.byKey(const ValueKey('preview-raw-1')));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 个文件'), findsOneWidget);
    },
  );

  testWidgets('preview shares format settings with the gallery', (
    tester,
  ) async {
    await openGallery(tester);
    await tester.tap(find.byKey(const ValueKey('preview-raw-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('显示设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('筛选与显示'));
    await tester.pumpAndSettle();
    await tester.tap(gallerySetting('PNG'));
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.textContaining('1 项 · 1 个文件 ·'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh removing active format keeps header safe', (
    tester,
  ) async {
    final adapter = ListingAdapter(List.of(FixtureCameraAdapter.files));
    await openGallery(tester, adapter: adapter);
    await openFilters(tester);
    await tester.tap(gallerySetting('PNG'));
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    adapter.files.clear();
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新载入相机文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('0 项 · 0 个文件 ·'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('circular selection remains accessible and has a 48px target', (
    tester,
  ) async {
    await openGallery(tester);
    final handle = tester.ensureSemantics();
    final target = find.byKey(const ValueKey('select-raw-1'));
    expect(tester.getSize(target).width, greaterThanOrEqualTo(48));
    expect(tester.getSize(target).height, greaterThanOrEqualTo(48));
    expect(find.bySemanticsLabel(RegExp('选择.*DSC_0001')), findsOneWidget);
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个文件'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('narrow screen and large text have no layout exceptions', (
    tester,
  ) async {
    await openGallery(tester, size: const Size(320, 740), textScale: 1.8);
    expect(tester.takeException(), isNull);
    await openFilters(tester);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('preview-raw-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('preview-raw-1')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'import dialog offers Downloads when shared storage is available',
    (tester) async {
      final adapter = ListingAdapter([dated('photo', 12)]);
      final chosen = <String>[];
      final imported = <String>[];
      await openGallery(
        tester,
        adapter: adapter,
        cameraName: '相机',
        hasSharedStorage: true,
        resolveDestination: (kind) {
          chosen.add(kind);
          return PrivateImportDestination(Directory.systemTemp);
        },
        onImport: (files, _) async {
          imported.addAll(files.map((file) => file.id));
        },
      );
      await tester.tap(find.byKey(const ValueKey('select-photo')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导入'));
      await tester.pumpAndSettle();
      expect(find.text('保存位置'), findsOneWidget);
      await tester.tap(find.text('Downloads/CamPort'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加入导入队列'));
      await tester.pumpAndSettle();
      expect(chosen, ['downloads']);
      expect(imported, hasLength(1));
    },
  );

  testWidgets('successful import clears the files added to the queue', (
    tester,
  ) async {
    final adapter = ListingAdapter([dated('photo', 12)]);
    await openGallery(
      tester,
      adapter: adapter,
      cameraName: '相机',
      onImport: (_, _) async {},
    );
    await tester.tap(find.byKey(const ValueKey('select-photo')));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个文件'), findsOneWidget);

    await tester.tap(find.text('导入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入导入队列'));
    await tester.pumpAndSettle();

    expect(find.text('已选 0 个文件'), findsOneWidget);
  });

  testWidgets(
    'confirmation summarizes pending originals and reports skipped jobs',
    (tester) async {
      final pendingJpeg = CameraFile(
        id: 'pending-jpeg',
        name: 'DSC_1001.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 2 * 1024 * 1024,
        capturedAt: DateTime(2026, 11, 12),
        thumbnailKey: 'pending-jpeg-v1',
        directory: 'card/DCIM',
      );
      final pendingRaw = CameraFile(
        id: 'pending-raw',
        name: 'DSC_1002.ARW',
        extension: 'ARW',
        format: CameraFileFormat.raw,
        byteLength: 4 * 1024 * 1024,
        capturedAt: DateTime(2026, 11, 12),
        thumbnailKey: 'pending-raw-v1',
        directory: 'card/DCIM',
      );
      final savedPng = CameraFile(
        id: 'saved-png',
        name: 'DSC_1003.PNG',
        extension: 'PNG',
        format: CameraFileFormat.png,
        byteLength: 1024 * 1024,
        capturedAt: DateTime(2026, 11, 12),
        thumbnailKey: 'saved-png-v1',
        directory: 'card/DCIM',
      );
      final queuedMp4 = CameraFile(
        id: 'queued-mp4',
        name: 'CLIP_1004.MP4',
        extension: 'MP4',
        format: CameraFileFormat.mp4,
        byteLength: 3 * 1024 * 1024,
        capturedAt: DateTime(2026, 11, 12),
        thumbnailKey: 'queued-mp4-v1',
        directory: 'card/DCIM',
      );
      TransferJob jobFor(
        CameraFile source, {
        required String id,
        required TransferState state,
      }) => TransferJob(
        id: id,
        cameraId: 'body',
        cameraFileId: source.id,
        sourceVersion: source.thumbnailKey,
        sourceName: source.name,
        sourceDirectory: source.directory,
        sourceCapturedAt: source.capturedAt?.toUtc(),
        checksum: state == TransferState.completed ? 'a' * 64 : null,
        destinationPath: '${Directory.systemTemp.absolute.path}/${source.name}',
        targetKind: 'appPrivate',
        targetId: Directory.systemTemp.absolute.path,
        publishState: state == TransferState.completed
            ? PublishState.published
            : PublishState.pending,
        state: state,
        bytesTransferred: state == TransferState.completed
            ? source.byteLength
            : 0,
        totalBytes: source.byteLength,
        attemptCount: state == TransferState.completed ? 1 : 0,
      );
      final imported = <String>[];
      final adapter = ListingAdapter([
        pendingJpeg,
        pendingRaw,
        savedPng,
        queuedMp4,
      ]);
      await openGallery(
        tester,
        adapter: adapter,
        cameraName: '相机',
        cameraId: 'body',
        hasSharedStorage: true,
        importedJobs: () => [
          jobFor(savedPng, id: 'saved-job', state: TransferState.completed),
          jobFor(queuedMp4, id: 'queued-job', state: TransferState.queued),
        ],
        resolveDestination: (_) =>
            PrivateImportDestination(Directory.systemTemp),
        onImport: (files, _) async {
          imported.addAll(files.map((file) => file.id));
        },
      );
      for (final file in [pendingJpeg, pendingRaw, savedPng, queuedMp4]) {
        await tester.tap(find.byKey(ValueKey('select-${file.id}')));
        await tester.pump();
      }
      await tester.tap(find.text('导入'));
      await tester.pumpAndSettle();

      expect(find.text('导入 2 个原始文件？'), findsOneWidget);
      expect(find.text('6.0 MB'), findsOneWidget);
      expect(find.textContaining('JPEG × 1'), findsOneWidget);
      expect(find.textContaining('RAW × 1'), findsOneWidget);
      expect(find.text('跳过 2 个已保存或已在队列的文件。'), findsOneWidget);

      await tester.tap(find.text('加入导入队列'));
      await tester.pumpAndSettle();

      expect(imported, unorderedEquals(['pending-jpeg', 'pending-raw']));
      expect(find.text('已选 0 个文件'), findsOneWidget);
    },
  );

  testWidgets(
    'zero pending originals opens the queue without clearing selection',
    (tester) async {
      final saved = CameraFile(
        id: 'saved',
        name: 'DSC_2001.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 1000000,
        capturedAt: DateTime(2026, 11, 12),
        thumbnailKey: 'saved-v1',
        directory: 'card/DCIM',
      );
      final job = TransferJob(
        id: 'saved-job',
        cameraId: 'body',
        cameraFileId: saved.id,
        sourceVersion: saved.thumbnailKey,
        sourceName: saved.name,
        sourceDirectory: saved.directory,
        sourceCapturedAt: saved.capturedAt?.toUtc(),
        checksum: 'b' * 64,
        destinationPath: '${Directory.systemTemp.absolute.path}/${saved.name}',
        targetKind: 'appPrivate',
        targetId: Directory.systemTemp.absolute.path,
        publishState: PublishState.published,
        state: TransferState.completed,
        bytesTransferred: saved.byteLength,
        totalBytes: saved.byteLength,
        attemptCount: 1,
      );
      var imported = 0;
      var queueOpened = 0;
      await openGallery(
        tester,
        adapter: ListingAdapter([saved]),
        cameraName: '相机',
        cameraId: 'body',
        importedJobs: () => [job],
        onOpenQueue: () => queueOpened++,
        onImport: (_, _) async => imported++,
      );
      await tester.tap(find.byKey(const ValueKey('select-saved')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导入'));
      await tester.pumpAndSettle();

      expect(find.text('导入 0 个原始文件？'), findsOneWidget);
      expect(find.text('跳过 1 个已保存或已在队列的文件。'), findsOneWidget);
      expect(find.text('加入导入队列'), findsNothing);
      await tester.tap(find.text('查看导入队列'));
      await tester.pumpAndSettle();

      expect(imported, 0);
      expect(queueOpened, 1);
      expect(find.text('已选 1 个文件'), findsOneWidget);
    },
  );

  testWidgets(
    'confirmation keeps a file pending for a target without an existing job',
    (tester) async {
      final file = CameraFile(
        id: 'shared-target',
        name: 'DSC_3001.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 1024 * 1024,
        capturedAt: DateTime(2026, 11, 12),
        thumbnailKey: 'shared-target-v1',
        directory: 'card/DCIM',
      );
      final job = TransferJob(
        id: 'downloads-job',
        cameraId: 'body',
        cameraFileId: file.id,
        sourceVersion: file.thumbnailKey,
        sourceName: file.name,
        sourceDirectory: file.directory,
        sourceCapturedAt: file.capturedAt!.toUtc(),
        checksum: 'c' * 64,
        destinationPath: '/storage/Download/CamPort/${file.name}',
        targetKind: SharedStorageImportDestination.downloads,
        targetId: '/storage/Download/CamPort',
        publishState: PublishState.published,
        state: TransferState.completed,
        bytesTransferred: file.byteLength,
        totalBytes: file.byteLength,
        attemptCount: 1,
      );
      final imported = <List<String>>[];
      final targets = <String>[];
      await openGallery(
        tester,
        adapter: ListingAdapter([file]),
        cameraName: '相机',
        cameraId: 'body',
        hasSharedStorage: true,
        importedJobs: () => [job],
        resolveDestination: (kind) =>
            SharedStorageImportDestination(kind: kind, storageRoot: '/storage'),
        onImport: (files, target) async {
          imported.add(files.map((item) => item.id).toList());
          targets.add(target.kind);
        },
      );
      await tester.tap(find.byKey(const ValueKey('select-shared-target')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导入'));
      await tester.pumpAndSettle();

      expect(find.text('导入 1 个原始文件？'), findsOneWidget);
      expect(find.textContaining('跳过'), findsNothing);

      await tester.tap(find.text('Downloads/CamPort'));
      await tester.pumpAndSettle();
      expect(find.text('导入 0 个原始文件？'), findsOneWidget);
      expect(find.text('跳过 1 个已保存或已在队列的文件。'), findsOneWidget);

      await tester.tap(find.text('Pictures/CamPort'));
      await tester.pumpAndSettle();
      expect(find.text('导入 1 个原始文件？'), findsOneWidget);
      await tester.tap(find.text('加入导入队列'));
      await tester.pumpAndSettle();

      expect(imported, [
        [file.id],
      ]);
      expect(targets, [SharedStorageImportDestination.pictures]);
    },
  );

  testWidgets('failed import keeps the selection for retry', (tester) async {
    final adapter = ListingAdapter([dated('photo', 12)]);
    await openGallery(
      tester,
      adapter: adapter,
      cameraName: '相机',
      onImport: (_, _) async => throw StateError('camera busy'),
    );
    await tester.tap(find.byKey(const ValueKey('select-photo')));
    await tester.pumpAndSettle();

    await tester.tap(find.text('导入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入导入队列'));
    await tester.pumpAndSettle();

    expect(find.text('已选 1 个文件'), findsOneWidget);
    expect(find.textContaining('选择已保留'), findsOneWidget);
  });

  testWidgets('cancelling the confirmation keeps the selection intact', (
    tester,
  ) async {
    var imported = 0;
    await openGallery(
      tester,
      adapter: ListingAdapter([dated('photo', 12)]),
      cameraName: '相机',
      onImport: (_, _) async => imported++,
    );
    await tester.tap(find.byKey(const ValueKey('select-photo')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入'));
    await tester.pumpAndSettle();
    expect(find.text('导入 1 个原始文件？'), findsOneWidget);

    await tester.tap(find.byTooltip('取消'));
    await tester.pumpAndSettle();

    expect(imported, 0);
    expect(find.text('已选 1 个文件'), findsOneWidget);
  });

  testWidgets('import confirmation renders in dark theme', (tester) async {
    await openGallery(
      tester,
      adapter: ListingAdapter([dated('photo', 12)]),
      cameraName: '相机',
      theme: ThemeData.dark(useMaterial3: true),
      hasSharedStorage: true,
      onImport: (_, _) async {},
    );
    await tester.tap(find.byKey(const ValueKey('select-photo')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('导入'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('导入 1 个原始文件？'), findsOneWidget);
    expect(find.textContaining('JPEG × 1'), findsOneWidget);
    expect(find.text('保存位置'), findsOneWidget);
  });

  testWidgets('verified local imports feed the compressed preview path', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final bytes = img.encodeJpg(img.Image(width: 640, height: 360));
    final file = CameraFile(
      id: 'local',
      name: 'local.JPG',
      extension: 'JPG',
      format: CameraFileFormat.jpeg,
      byteLength: bytes.length,
      capturedAt: DateTime(2026, 12, 12),
      thumbnailKey: 'local-v1',
      directory: 'card/DCIM',
    );
    final job = TransferJob(
      id: 'job',
      cameraId: 'body',
      cameraFileId: file.id,
      sourceVersion: file.thumbnailKey,
      sourceName: file.name,
      sourceDirectory: file.directory,
      sourceCapturedAt: file.capturedAt!.toUtc(),
      checksum: sha256.convert(bytes).toString(),
      destinationPath: 'saved/local.JPG',
      state: TransferState.completed,
      publishState: PublishState.published,
      bytesTransferred: bytes.length,
      totalBytes: bytes.length,
      attemptCount: 1,
    );
    var reads = 0;
    await openGallery(
      tester,
      adapter: ListingAdapter([file]),
      cameraName: '相机',
      cameraId: 'body',
      importedJobs: () => [job],
      readImportedPhoto: (_) async {
        reads++;
        return bytes;
      },
    );

    await tester.tap(find.byKey(const ValueKey('preview-local')));
    await tester.pumpAndSettle();

    expect(reads, 1);
    final previewImage = find.byKey(const ValueKey('compressed-preview-image'));
    for (var i = 0; i < 200 && previewImage.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(previewImage, findsOneWidget);
    expect(find.bySemanticsLabel('local.JPG 压缩预览'), findsOneWidget);
    expect(find.text('本机原片'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets(
    'calendar deletion during scan shows one notice after completion',
    (tester) async {
      final date = DateTime.now();
      final first = calendarPhoto('scan-first', date);
      final second = calendarPhoto('scan-second', date);
      final calendarAdapter = FakeCalendarAdapter(files: [first, second]);
      final calendar = CameraCalendarController(
        adapter: calendarAdapter,
        cameraId: 'camera-1',
        store: MemoryMetadataStore(),
      );
      addTearDown(calendar.dispose);
      await tester.runAsync(() => calendar.ready);
      expect(calendar.hasSnapshot, isTrue);

      final gate = Completer<CameraMetadataRefresh>();
      calendarAdapter.gate = gate;
      final refresh = calendar.refresh(forceFull: true);
      expect(calendar.isScanning, isTrue);

      final prefs = GalleryPreferences(store: MemoryStore());
      addTearDown(prefs.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: GalleryScreen(
            adapter: ListingAdapter([first, second]),
            preferences: prefs,
            cameraId: 'camera-1',
            initialFiles: [first, second],
            autoLoad: false,
            calendar: calendar,
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('preview-scan-second')), findsOneWidget);

      await tester.runAsync(
        () =>
            calendar.removeFile(second.id, sourceVersion: second.thumbnailKey),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('preview-scan-second')), findsNothing);
      expect(find.textContaining('相机上已删除'), findsNothing);

      gate.complete(
        CameraMetadataRefresh(
          files: [first],
          sourceSignature: calendarAdapter.metadataSignature,
        ),
      );
      await tester.runAsync(() => refresh);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('相机上已删除 1 个文件，图库已更新'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('相机上已删除 1 个文件，图库已更新'), findsNothing);
    },
  );

  testWidgets(
    'same-session calendar refresh keeps pagination and scroll position',
    (tester) async {
      final date = DateTime.now();
      final first = calendarPhoto('calendar-first', date);
      final added = calendarPhoto('calendar-added', date);
      final calendarAdapter = FakeCalendarAdapter(files: [first]);
      final calendar = CameraCalendarController(
        adapter: calendarAdapter,
        cameraId: 'camera-1',
        store: MemoryMetadataStore(),
      );
      addTearDown(calendar.dispose);
      await tester.runAsync(() => calendar.ready);

      final firstPage = List.generate(20, (index) => dated('photo-$index', 10));
      final adapter = ScreenDatedAdapter(firstPage: firstPage);
      final prefs = GalleryPreferences(store: MemoryStore());
      addTearDown(prefs.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: GalleryScreen(
            adapter: adapter,
            preferences: prefs,
            cameraId: 'camera-1',
            calendar: calendar,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(adapter.cursors, [null, 'page-2']);

      final scrollable = find
          .descendant(
            of: find.byType(GalleryScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.drag(scrollable, const Offset(0, -400));
      await tester.pump();
      final position = tester.state<ScrollableState>(scrollable).position;
      expect(position.pixels, greaterThan(0));
      final offset = position.pixels;

      calendarAdapter.files = [first, added, ...firstPage];
      await tester.runAsync(calendar.refresh);
      await tester.pump();
      expect(adapter.cursors, [null, 'page-2']);
      expect(position.pixels, closeTo(offset, 0.1));
      expect(find.textContaining('22 项 · 22 个文件 ·'), findsOneWidget);

      adapter.page.complete(CameraPage(items: [dated('older', 9)]));
      await tester.pumpAndSettle();
      expect(find.textContaining('23 项 · 23 个文件 ·'), findsOneWidget);
    },
  );

  testWidgets(
    'calendar session change resets the feed and ignores its old page',
    (tester) async {
      final date = DateTime.now();
      final first = calendarPhoto('calendar-first', date);
      final next = calendarPhoto('session-new', date);
      final calendarAdapter = FakeCalendarAdapter(files: [first]);
      final calendar = CameraCalendarController(
        adapter: calendarAdapter,
        cameraId: 'camera-1',
        store: MemoryMetadataStore(),
      );
      addTearDown(calendar.dispose);
      await tester.runAsync(() => calendar.ready);

      final adapter = ScreenDatedAdapter(
        firstPage: List.generate(20, (index) => dated('photo-$index', 10)),
      );
      final prefs = GalleryPreferences(store: MemoryStore());
      addTearDown(prefs.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: GalleryScreen(
            adapter: adapter,
            preferences: prefs,
            cameraId: 'camera-1',
            calendar: calendar,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      final scrollable = find
          .descendant(
            of: find.byType(GalleryScreen),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.drag(scrollable, const Offset(0, -400));
      await tester.pump();
      final position = tester.state<ScrollableState>(scrollable).position;
      expect(position.pixels, greaterThan(0));
      final oldPage = adapter.page;

      calendarAdapter
        ..metadataSession = 'session-2'
        ..files = [next];
      await tester.runAsync(calendar.refresh);
      await tester.pump();
      await tester.pump();
      expect(position.pixels, 0);
      expect(find.byKey(const ValueKey('preview-session-new')), findsOneWidget);

      oldPage.complete(CameraPage(items: [dated('stale', 9)]));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('preview-stale')), findsNothing);
      expect(find.byKey(const ValueKey('preview-session-new')), findsOneWidget);
    },
  );
}

class ScreenDatedAdapter extends ListingAdapter {
  ScreenDatedAdapter({this.firstPage}) : super([]);
  final List<CameraFile>? firstPage;
  final cursors = <String?>[];
  var page = Completer<CameraPage<CameraFile>>();

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async {
    cursors.add(cursor);
    return cursor == null
        ? CameraPage(
            items:
                firstPage ??
                [dated('new', 12), dated('unknown', null), dated('old', 10)],
            nextCursor: 'page-2',
          )
        : page.future;
  }

  void complete() => page.complete(CameraPage(items: [dated('older', 9)]));
}

class DelayedFirstPageAdapter extends ListingAdapter {
  DelayedFirstPageAdapter() : super([]);
  final page = Completer<CameraPage<CameraFile>>();
  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) => page.future;
  void complete() => page.complete(CameraPage(items: [dated('first', 12)]));
}
