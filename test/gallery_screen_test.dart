import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:camport/app/app_theme.dart';
import 'package:camport/data/adapters/fixture_camera_adapter.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/domain/ports/import_destination.dart';
import 'package:camport/features/gallery/gallery_screen.dart';
import 'package:camport/features/gallery/preview_import_result.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/camera_file.dart';

import 'gallery_paging_test.dart' show dated;

import 'gallery_test.dart' show MemoryStore, ListingAdapter;

Future<GalleryPreferences> openGallery(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  double textScale = 1,
  CameraAdapter? adapter,
  String? cameraName,
  Future<void> Function(List<CameraFile>, ImportDestination)? onImport,
  Future<PreviewImportResult> Function(List<CameraFile>)? onImportForView,
  Future<Uint8List> Function(String path)? onReadSavedPhoto,
  ImportDestination Function(String kind)? resolveDestination,
  bool hasSharedStorage = false,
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
      theme: AppTheme.light,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: GalleryScreen(
        adapter: adapter ?? FixtureCameraAdapter(),
        preferences: prefs,
        cameraName: cameraName,
        onImport: onImport,
        onImportForView: onImportForView,
        onReadSavedPhoto: onReadSavedPhoto,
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

void main() {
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
    await tester.pageBack();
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
      expect(find.text('MP4'), findsNothing);
      expect(find.text('AVCHD'), findsNothing);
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
      expect(find.text('1 项 · 已载入 1 个文件'), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-unknown')), findsOneWidget);
      expect(find.byKey(const ValueKey('preview-new')), findsNothing);
      expect(find.text('扫描中 · 已扫描 3 个文件，结果未完整'), findsOneWidget);
      adapter.complete();
      await tester.pumpAndSettle();
      expect(find.text('全库结果 · 共 4 个文件'), findsOneWidget);
    },
  );

  testWidgets(
    'formats live under more menu; PNG filter shows only one physical file',
    (tester) async {
      await openGallery(tester);
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text('18 项 · 24 个文件'), findsOneWidget);
      await openFilters(tester);
      expect(find.text('合并显示同名文件'), findsOneWidget);
      expect(find.text('PNG'), findsOneWidget);
      await tester.tap(find.text('PNG'));
      await tester.tap(find.byTooltip('关闭筛选'));
      await tester.pumpAndSettle();
      expect(find.text('1 项 · 1 个文件'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('select-jpeg-6')));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 个文件'), findsOneWidget);
      await tester.tap(find.text('导入'));
      await tester.pumpAndSettle();
      expect(find.textContaining('无法导入'), findsOneWidget);
    },
  );

  testWidgets(
    'tile tap previews members without selection or rating controls',
    (tester) async {
      await openGallery(tester);
      await tester.tap(find.byKey(const ValueKey('preview-raw-1')));
      await tester.pumpAndSettle();
      expect(find.text('照片评分'), findsNothing);
      expect(find.text('DSC_0001.ARW'), findsWidgets);
      expect(find.text('DSC_0001.JPG'), findsWidgets);
      expect(find.byTooltip('评分 4 星'), findsNothing);
      await tester.pageBack();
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
    await openFilters(tester);
    await tester.tap(find.text('PNG'));
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('1 项 · 1 个文件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('refresh removing active format keeps header safe', (
    tester,
  ) async {
    final adapter = ListingAdapter(List.of(FixtureCameraAdapter.files));
    await openGallery(tester, adapter: adapter);
    await openFilters(tester);
    await tester.tap(find.text('PNG'));
    await tester.tap(find.byTooltip('关闭筛选'));
    await tester.pumpAndSettle();
    adapter.files.clear();
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新载入相机文件'));
    await tester.pumpAndSettle();
    expect(find.text('0 项 · 0 个文件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('separate checkbox remains accessible and has 48px target', (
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
      await tester.tap(find.text('Downloads'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('加入导入队列'));
      await tester.pumpAndSettle();
      expect(chosen, ['downloads']);
      expect(imported, hasLength(1));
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
