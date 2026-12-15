import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/photo_exif_metadata.dart';
import 'package:camport/features/gallery/photo_details_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

CameraFile _file({
  String id = 'jpeg',
  String name = 'DSC_0042.JPG',
  CameraFileFormat? format,
  int byteLength = 5 * 1024 * 1024,
  DateTime? capturedAt,
  String? directory = 'DCIM/100MSDCF',
}) {
  final fileFormat = format ?? CameraFileFormat.fromFileName(name);
  return CameraFile(
    id: id,
    name: name,
    extension: name.split('.').last,
    format: fileFormat,
    byteLength: byteLength,
    capturedAt: capturedAt,
    thumbnailKey: '$id-v1',
    directory: directory,
  );
}

PhotoExifMetadata _fullMetadata() => const PhotoExifMetadata(
  cameraMake: 'SONY',
  cameraModel: 'ILCE-6400',
  lensModel: 'E 16-50mm F3.5-5.6 OSS',
  capturedAt: null,
  orientation: 1,
  focalLengthMm: 35,
  apertureNumber: 8,
  exposureTimeSeconds: 0.004,
  iso: 200,
  exposureMode: 3,
  exposureCompensationEv: -0.3,
  meteringMode: 5,
  whiteBalance: 0,
  flash: 0,
  pixelWidth: 6000,
  pixelHeight: 4000,
  latitude: 46.6943,
  longitude: 12.0854,
);

void main() {
  test('builds populated groups with familiar units and hides other files', () {
    final groups = buildPhotoDetailsGroups(
      PhotoDetailsData(
        file: _file(capturedAt: DateTime(2026, 11, 12, 16, 32)),
        metadata: _fullMetadata(),
      ),
    );

    expect(groups.map((group) => group.title), [
      '相机与镜头',
      '曝光与色彩',
      '原片信息',
      '拍摄位置',
    ]);
    Map<String, String> rowsOf(String title) => {
      for (final row in groups.firstWhere((group) => group.title == title).rows)
        row.label: row.value,
    };
    expect(rowsOf('相机与镜头'), {
      '拍摄时间': '2026-11-12 16:32',
      '相机型号': 'SONY ILCE-6400',
      '镜头': 'E 16-50mm F3.5-5.6 OSS',
    });
    expect(rowsOf('曝光与色彩'), {
      '曝光模式': '光圈优先',
      '曝光补偿': '−0.3 EV',
      '测光模式': '多重测光',
      '白平衡': '自动',
      '闪光灯': '未闪光',
    });
    expect(rowsOf('原片信息'), {
      '文件格式': 'JPEG',
      '文件大小': '5.0 MB',
      '原片分辨率': '6000 × 4000',
      '像素数': '2400 万像素',
      '宽高比': '3 : 2',
      '存储卡目录': 'DCIM/100MSDCF',
      '原片状态': '未下载',
    });
    expect(rowsOf('拍摄位置'), {'GPS 坐标': '46.6943° N, 12.0854° E'});
  });

  test('hides missing fields and completely empty groups', () {
    final groups = buildPhotoDetailsGroups(
      PhotoDetailsData(
        file: _file(
          name: 'RAW.ARW',
          format: CameraFileFormat.raw,
          directory: null,
        ),
        metadata: const PhotoExifMetadata(focalLengthMm: 35, iso: 200),
      ),
    );

    expect(groups.map((group) => group.title), ['原片信息']);
    final rows = {for (final row in groups.single.rows) row.label: row.value};
    expect(rows, {'文件格式': 'RAW（ARW）', '文件大小': '5.0 MB', '原片状态': '未下载'});
    expect(
      const PhotoExifMetadata(
        focalLengthMm: 35,
        iso: 200,
      ).exposureSummaryLabels,
      ['35 mm', 'ISO 200'],
    );
    expect(const PhotoExifMetadata().exposureSummaryLabels, isEmpty);
  });

  test('uses EXIF capture time before the camera listing fallback', () {
    final listingTime = DateTime(2026, 1, 1, 9);
    final withExif = buildPhotoDetailsGroups(
      PhotoDetailsData(
        file: _file(capturedAt: listingTime),
        metadata: PhotoExifMetadata(capturedAt: DateTime(2026, 11, 12, 16, 32)),
      ),
    );
    final withFallback = buildPhotoDetailsGroups(
      PhotoDetailsData(
        file: _file(capturedAt: listingTime),
        metadata: const PhotoExifMetadata(focalLengthMm: 35),
      ),
    );
    expect(
      withExif.firstWhere((group) => group.title == '相机与镜头').rows.single.value,
      '2026-11-12 16:32',
    );
    expect(
      withFallback
          .firstWhere((group) => group.title == '相机与镜头')
          .rows
          .single
          .value,
      '2026-01-01 09:00',
    );
    final noCapturedTime = buildPhotoDetailsGroups(
      PhotoDetailsData(
        file: _file(),
        metadata: const PhotoExifMetadata(cameraMake: 'SONY'),
      ),
    );
    final cameraGroup = noCapturedTime.firstWhere(
      (group) => group.title == '相机与镜头',
    );
    expect(cameraGroup.rows.where((row) => row.label == '拍摄时间'), isEmpty);
  });

  test('shows the saved path only after a verified save', () {
    const path = '/storage/Download/CamPort/DSC_0042.JPG';
    List<PhotoDetailRow> originalRows(
      PhotoDetailsSaveState state, {
      String? savedPath = path,
      String? error,
    }) => buildPhotoDetailsGroups(
      PhotoDetailsData(
        file: _file(),
        metadata: const PhotoExifMetadata(),
        saveState: state,
        saveError: error,
        savedPath: savedPath,
      ),
    ).firstWhere((group) => group.title == '原片信息').rows;

    Map<String, String> rows(PhotoDetailsSaveState state, {String? error}) => {
      for (final row in originalRows(state, error: error)) row.label: row.value,
    };

    expect(rows(PhotoDetailsSaveState.idle)['原片状态'], '未下载');
    expect(rows(PhotoDetailsSaveState.idle).containsKey('保存位置'), isFalse);
    expect(rows(PhotoDetailsSaveState.saving).containsKey('保存位置'), isFalse);
    expect(rows(PhotoDetailsSaveState.queued).containsKey('保存位置'), isFalse);
    expect(rows(PhotoDetailsSaveState.saved)['原片状态'], '已保存原片');
    expect(rows(PhotoDetailsSaveState.saved)['保存位置'], path);
    expect(
      rows(PhotoDetailsSaveState.failed, error: '校验失败')['原片状态'],
      '导入失败：校验失败',
    );
    expect(
      rows(PhotoDetailsSaveState.failed, error: '校验失败').containsKey('保存位置'),
      isFalse,
    );
    expect(
      originalRows(
        PhotoDetailsSaveState.saved,
        savedPath: '  ',
      ).any((row) => row.label == '保存位置'),
      isFalse,
    );
  });

  test('hides opaque internal camera scopes as card directories', () {
    expect(
      photoDetailsCardDirectory(_file(directory: 'DCIM/100MSDCF')),
      'DCIM/100MSDCF',
    );
    expect(
      photoDetailsCardDirectory(_file(directory: '/DCIM/100MSDCF/')),
      'DCIM/100MSDCF',
    );
    expect(
      photoDetailsCardDirectory(_file(directory: 'card/DCIM')),
      'card/DCIM',
    );
    expect(
      photoDetailsCardDirectory(
        _file(directory: 'profile-1234/00000001/00010002'),
      ),
      isNull,
    );
    expect(photoDetailsCardDirectory(_file(directory: '  ')), isNull);
    expect(photoDetailsCardDirectory(_file(directory: null)), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'details panel uses theme colors, semantics and close callback in ${brightness.name} theme',
      (tester) async {
        final theme = brightness == Brightness.dark
            ? ThemeData.dark()
            : ThemeData.light();
        var closed = 0;
        final data = PhotoDetailsData(
          file: _file(capturedAt: DateTime(2026, 11, 12, 16, 32)),
          metadata: _fullMetadata(),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: PhotoDetailsPanel(data: data, onClose: () => closed++),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final panel = tester.widget<Material>(find.byKey(photoDetailsPanelKey));
        expect(panel.color, theme.colorScheme.surface);
        expect(find.text('拍摄详情'), findsOneWidget);
        expect(find.text('DSC_0042.JPG'), findsOneWidget);
        expect(find.byKey(photoDetailsScrollKey), findsOneWidget);
        expect(find.bySemanticsLabel('曝光模式：光圈优先'), findsOneWidget);
        expect(
          find.bySemanticsLabel('GPS 坐标：46.6943° N, 12.0854° E'),
          findsOneWidget,
        );
        expect(find.text('35 mm'), findsOneWidget);
        expect(find.text('ƒ/8'), findsOneWidget);
        expect(find.text('1/250 s'), findsOneWidget);
        expect(find.text('ISO 200'), findsOneWidget);
        expect(find.byTooltip('关闭拍摄详情'), findsOneWidget);

        await tester.tap(find.byKey(photoDetailsCloseKey));
        await tester.pump();
        expect(closed, 1);
      },
    );
  }

  testWidgets('details content scrolls inside a constrained bottom sheet', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final data = PhotoDetailsData(
      file: _file(capturedAt: DateTime(2026, 11, 12, 16, 32)),
      metadata: _fullMetadata(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: PhotoDetailsPanel(data: data, onClose: () {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
    expect(scrollable.position.maxScrollExtent, greaterThan(0));
    expect(scrollable.position.pixels, 0);
    await tester.drag(find.byKey(photoDetailsScrollKey), const Offset(0, -240));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
  });

  testWidgets('exposure summary hides missing values and reports semantics', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const PhotoExposureSummary(
                key: ValueKey('empty-summary'),
                metadata: PhotoExifMetadata(),
              ),
              PhotoExposureSummary(
                key: photoExposureSummaryKey,
                metadata: _fullMetadata(),
                onTap: () => taps++,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('35 mm'), findsOneWidget);
    expect(find.text('ƒ/8'), findsOneWidget);
    expect(find.bySemanticsLabel('查看拍摄详情'), findsOneWidget);
    expect(
      tester.getSemantics(find.byKey(photoExposureSummaryKey)),
      matchesSemantics(
        label: '查看拍摄详情',
        value: '35 mm，ƒ/8，1/250 s，ISO 200',
        isButton: true,
        isFocusable: true,
        hasTapAction: true,
        hasFocusAction: true,
      ),
    );
    await tester.tap(find.byKey(photoExposureSummaryKey));
    await tester.pump();
    expect(taps, 1);
  });
}
