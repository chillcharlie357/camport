import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/features/gallery/preview_import_result.dart';
import 'package:camport/features/gallery/photo_preview_layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'gallery_screen_test.dart' show openGallery;
import 'gallery_thumbnail_test.dart' show ThumbnailListingAdapter;
import 'orientation_fixtures.dart' show portraitJpeg, portraitPng;
import 'photo_preview_import_test.dart' show photo;

TransferJob _job({
  required CameraFile file,
  required TransferState state,
  String id = 'job',
  String cameraId = 'camera-1',
  String targetKind = 'appPrivate',
  PublishState publishState = PublishState.pending,
  PublicationStatus? verification,
  String? destinationPath,
  String? lastError,
}) => TransferJob(
  id: id,
  cameraFileId: file.id,
  cameraId: cameraId,
  fileName: file.name,
  destinationPath: destinationPath ?? '/tmp/${file.name}',
  targetKind: targetKind,
  targetId: '/tmp',
  publishState: publishState,
  state: state,
  bytesTransferred: state == TransferState.completed ? file.byteLength : 0,
  totalBytes: file.byteLength,
  attemptCount: 1,
  lastError: lastError,
  sourceName: file.name,
  sourceVersion: file.thumbnailKey,
  sourceCapturedAt: file.capturedAt,
  sourceDirectory: file.directory,
  verification: verification,
);

Future<void> _openPair(
  WidgetTester tester, {
  required ThumbnailListingAdapter camera,
  Future<PreviewImportResult> Function(List<CameraFile>)? onImportForView,
  Future<PreviewImportResult> Function(CameraFile, TransferJob)?
  onRetryDownload,
  Future<Uint8List> Function(String)? onReadSavedPhoto,
  Iterable<TransferJob> Function()? importedJobs,
  bool Function()? isConnected,
  Listenable? activity,
  ThemeData? theme,
  Size size = const Size(390, 844),
  String previewId = 'raw',
}) async {
  await openGallery(
    tester,
    adapter: camera,
    cameraName: '相机',
    cameraId: 'camera-1',
    onImportForView: onImportForView,
    onRetryDownload: onRetryDownload,
    onReadSavedPhoto: onReadSavedPhoto,
    importedJobs: importedJobs,
    isConnected: isConnected,
    activity: activity,
    theme: theme,
    size: size,
  );
  final tile = find.byKey(ValueKey('preview-$previewId'));
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
  await tester.tapAt(tester.getTopLeft(tile) + const Offset(24, 24));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'download icon submits only the shown format and keeps batch selection',
    (tester) async {
      final camera = ThumbnailListingAdapter();
      camera.files
        ..clear()
        ..addAll([
          photo('raw', 'PAIR.ARW', megabytes: 24),
          photo('jpeg', 'PAIR.JPG', megabytes: 5),
        ]);
      final requested = <List<String>>[];
      await openGallery(
        tester,
        adapter: camera,
        cameraName: '相机',
        onImportForView: (files) async {
          requested.add(files.map((file) => file.id).toList());
          return PreviewImportResult.empty;
        },
      );
      await tester.tap(find.byKey(const ValueKey('select-raw')));
      await tester.pumpAndSettle();
      expect(find.text('已选 2 个文件'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('preview-raw')));
      await tester.pumpAndSettle();

      expect(find.text('PAIR.JPG'), findsOneWidget);
      expect(find.byTooltip('下载当前格式'), findsOneWidget);
      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pumpAndSettle();
      expect(requested, [
        ['jpeg'],
      ]);
      expect(find.text('已选 2 个文件'), findsOneWidget);
      expect(
        tester
            .widget<Checkbox>(find.byKey(const ValueKey('preview-selection')))
            .value,
        isTrue,
      );

      await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
      await tester.pumpAndSettle();
      expect(find.text('PAIR.ARW'), findsOneWidget);
      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pumpAndSettle();
      expect(requested, [
        ['jpeg'],
        ['raw'],
      ]);
      expect(find.text('已选 2 个文件'), findsOneWidget);
      expect(camera.originalRequests, 0);
    },
  );

  testWidgets(
    'duplicate taps enqueue one transfer and queued state is locked',
    (tester) async {
      final camera = ThumbnailListingAdapter();
      camera.files
        ..clear()
        ..addAll([
          photo('raw', 'PAIR.ARW', megabytes: 24),
          photo('jpeg', 'PAIR.JPG', megabytes: 5),
        ]);
      final requested = <List<String>>[];
      final gate = Completer<PreviewImportResult>();
      await _openPair(
        tester,
        camera: camera,
        onImportForView: (files) {
          requested.add(files.map((file) => file.id).toList());
          return gate.future;
        },
      );

      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pump();
      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pump();
      expect(requested, [
        ['jpeg'],
      ]);

      gate.complete(
        const PreviewImportResult(completed: {}, queued: ['jpeg'], failed: {}),
      );
      await tester.pumpAndSettle();
      expect(find.text('排队中'), findsOneWidget);
      final button = tester.widget<IconButton>(
        find.byKey(photoPreviewDownloadKey),
      );
      expect(button.onPressed, isNull);
      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pumpAndSettle();
      expect(requested, hasLength(1));
      expect(camera.originalRequests, 0);
    },
  );

  testWidgets('offline blocks new transfers until the connection resumes', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    camera.files
      ..clear()
      ..addAll([
        photo('raw', 'PAIR.ARW', megabytes: 24),
        photo('jpeg', 'PAIR.JPG', megabytes: 5),
      ]);
    var connected = false;
    final activity = ValueNotifier(0);
    addTearDown(activity.dispose);
    final requested = <List<String>>[];
    await _openPair(
      tester,
      camera: camera,
      isConnected: () => connected,
      activity: activity,
      onImportForView: (files) async {
        requested.add(files.map((file) => file.id).toList());
        return PreviewImportResult.empty;
      },
    );

    expect(find.text('待下载 · 未连接相机'), findsOneWidget);
    expect(find.byTooltip('未连接相机，无法开始下载'), findsOneWidget);
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pumpAndSettle();
    expect(requested, isEmpty);
    expect(
      tester.widget<IconButton>(find.byKey(photoPreviewDownloadKey)).onPressed,
      isNull,
    );

    connected = true;
    activity.value++;
    await tester.pumpAndSettle();
    expect(find.byTooltip('下载当前格式'), findsOneWidget);
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pumpAndSettle();
    expect(requested, [
      ['jpeg'],
    ]);
  });

  testWidgets('tracked jobs show queued, transferring, failed and retry states', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    final raw = photo('raw', 'PAIR.ARW', megabytes: 24);
    final jpeg = photo('jpeg', 'PAIR.JPG', megabytes: 5);
    camera.files
      ..clear()
      ..addAll([raw, jpeg]);
    final saved = File(
      '${Directory.systemTemp.path}/camport-preview-${DateTime.now().microsecondsSinceEpoch}.jpg',
    )..writeAsBytesSync(portraitJpeg());
    addTearDown(() => saved.deleteSync());
    final activity = ValueNotifier(0);
    addTearDown(activity.dispose);
    var jobs = [_job(file: jpeg, state: TransferState.queued, id: 'jpeg-job')];
    TransferJob? retriedJob;
    await _openPair(
      tester,
      camera: camera,
      activity: activity,
      importedJobs: () => jobs,
      onRetryDownload: (file, job) async {
        retriedJob = job;
        jobs = [
          _job(
            file: file,
            state: TransferState.completed,
            id: job.id,
            publishState: PublishState.published,
            destinationPath: saved.path,
          ),
        ];
        activity.value++;
        return PreviewImportResult(
          completed: {file.id: saved.path},
          queued: const [],
          failed: const {},
        );
      },
    );
    expect(find.text('排队中'), findsOneWidget);

    jobs = [_job(file: jpeg, state: TransferState.copying, id: 'jpeg-job')];
    activity.value++;
    await tester.pumpAndSettle();
    expect(find.text('正在传输当前原片…'), findsOneWidget);

    jobs = [
      _job(
        file: jpeg,
        state: TransferState.failed,
        id: 'jpeg-job',
        lastError: '存储空间不足',
      ),
    ];
    activity.value++;
    await tester.pumpAndSettle();
    expect(find.text('下载失败：存储空间不足'), findsOneWidget);
    expect(find.byKey(photoPreviewRetryKey), findsOneWidget);
    await tester.tap(find.byKey(photoPreviewRetryKey));
    await tester.pumpAndSettle();

    expect(retriedJob?.id, 'jpeg-job');
    expect(find.text('已保存原片'), findsOneWidget);
    expect(find.text('保存位置：${saved.path}'), findsOneWidget);
    expect(find.byKey(const ValueKey('saved-original-image')), findsOneWidget);
    expect(find.byKey(photoPreviewRetryKey), findsNothing);
  });

  testWidgets(
    'unverified shared publication is not saved until reverify matches',
    (tester) async {
      final camera = ThumbnailListingAdapter();
      final jpeg = photo('jpeg', 'PAIR.JPG', megabytes: 5);
      camera.files
        ..clear()
        ..add(jpeg);
      final activity = ValueNotifier(0);
      addTearDown(activity.dispose);
      final reads = <String>[];
      var jobs = [
        _job(
          file: jpeg,
          state: TransferState.completed,
          id: 'shared-job',
          targetKind: 'downloads',
          publishState: PublishState.published,
          verification: PublicationStatus.unknown,
          destinationPath: '/storage/emulated/0/Download/CamPort/PAIR.JPG',
        ),
      ];
      await _openPair(
        tester,
        camera: camera,
        previewId: 'jpeg',
        activity: activity,
        importedJobs: () => jobs,
        onReadSavedPhoto: (path) async {
          reads.add(path);
          return portraitJpeg();
        },
        onRetryDownload: (file, job) async {
          expect(job.verification, PublicationStatus.unknown);
          jobs = [
            _job(
              file: file,
              state: TransferState.completed,
              id: job.id,
              targetKind: 'downloads',
              publishState: PublishState.published,
              verification: PublicationStatus.matched,
              destinationPath: job.destinationPath,
            ),
          ];
          activity.value++;
          return PreviewImportResult(
            completed: {file.id: job.destinationPath},
            queued: const [],
            failed: const {},
          );
        },
      );

      expect(find.text('待核实：暂时无法核实共享存储中的原片'), findsOneWidget);
      expect(find.byKey(const ValueKey('saved-original-image')), findsNothing);
      expect(find.textContaining('保存位置：'), findsNothing);
      expect(reads, isEmpty);

      await tester.tap(find.byKey(photoPreviewRetryKey));
      await tester.pumpAndSettle();
      expect(find.text('已保存原片'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('saved-original-image')),
        findsOneWidget,
      );
      expect(reads, ['/storage/emulated/0/Download/CamPort/PAIR.JPG']);
    },
  );

  testWidgets('saved PNG opens from the local copy', (tester) async {
    final pngCamera = ThumbnailListingAdapter();
    final png = photo('png', 'SHOT.PNG', megabytes: 3);
    pngCamera.files
      ..clear()
      ..add(png);
    final savedPng = File(
      '${Directory.systemTemp.path}/camport-preview-${DateTime.now().microsecondsSinceEpoch}.png',
    )..writeAsBytesSync(portraitPng());
    addTearDown(() => savedPng.deleteSync());
    await _openPair(
      tester,
      camera: pngCamera,
      previewId: 'png',
      onImportForView: (files) async => PreviewImportResult(
        completed: {files.single.id: savedPng.path},
        queued: const [],
        failed: const {},
      ),
    );
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pumpAndSettle();
    expect(find.text('已保存原片'), findsOneWidget);
    expect(find.text('保存位置：${savedPng.path}'), findsOneWidget);
    expect(find.byKey(const ValueKey('saved-original-image')), findsOneWidget);
  });

  testWidgets('saved RAW keeps its original preview instead of a local copy', (
    tester,
  ) async {
    final rawCamera = ThumbnailListingAdapter();
    final raw = photo('raw', 'PAIR.ARW', megabytes: 24);
    rawCamera.files
      ..clear()
      ..add(raw);
    final reads = <String>[];
    await _openPair(
      tester,
      camera: rawCamera,
      previewId: 'raw',
      importedJobs: () => [
        _job(
          file: raw,
          state: TransferState.completed,
          publishState: PublishState.published,
          destinationPath: '/tmp/PAIR.ARW',
        ),
      ],
      onReadSavedPhoto: (path) async {
        reads.add(path);
        return portraitJpeg();
      },
    );
    expect(find.text('已保存原片'), findsOneWidget);
    expect(find.text('保存位置：/tmp/PAIR.ARW'), findsOneWidget);
    expect(find.byKey(const ValueKey('saved-original-image')), findsNothing);
    expect(find.byKey(const ValueKey('raw-preview-image')), findsNothing);
    expect(find.bySemanticsLabel('PAIR.ARW 缩略图'), findsOneWidget);
    expect(reads, isEmpty);
  });

  testWidgets(
    'in-flight format switch applies the result only to the requested member',
    (tester) async {
      final camera = ThumbnailListingAdapter();
      final raw = photo('raw', 'PAIR.ARW', megabytes: 24);
      final jpeg = photo('jpeg', 'PAIR.JPG', megabytes: 5);
      camera.files
        ..clear()
        ..addAll([raw, jpeg]);
      final saved = File(
        '${Directory.systemTemp.path}/camport-preview-${DateTime.now().microsecondsSinceEpoch}.jpg',
      )..writeAsBytesSync(portraitJpeg());
      addTearDown(() => saved.deleteSync());
      final gate = Completer<PreviewImportResult>();
      final requested = <List<String>>[];
      await _openPair(
        tester,
        camera: camera,
        onImportForView: (files) {
          requested.add(files.map((file) => file.id).toList());
          return gate.future;
        },
      );
      await tester.tap(find.byKey(photoPreviewDownloadKey));
      await tester.pump();
      expect(requested, [
        ['jpeg'],
      ]);

      await tester.tap(find.byKey(photoPreviewFormatTabKey('raw')));
      await tester.pumpAndSettle();
      expect(find.text('PAIR.ARW'), findsOneWidget);
      expect(find.byTooltip('下载当前格式'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(find.byKey(photoPreviewDownloadKey))
            .onPressed,
        isNotNull,
      );

      gate.complete(
        PreviewImportResult(
          completed: {'jpeg': saved.path},
          queued: const [],
          failed: const {},
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byTooltip('下载当前格式'), findsOneWidget);
      expect(find.byKey(const ValueKey('saved-original-image')), findsNothing);
      expect(find.textContaining('保存位置：'), findsNothing);

      await tester.tap(find.byKey(photoPreviewFormatTabKey('jpeg')));
      await tester.pumpAndSettle();
      expect(find.text('已保存原片'), findsOneWidget);
      expect(find.text('保存位置：${saved.path}'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('saved-original-image')),
        findsOneWidget,
      );
      expect(requested, [
        ['jpeg'],
      ]);
    },
  );

  testWidgets('saved status survives rotation and reopening preview', (
    tester,
  ) async {
    final camera = ThumbnailListingAdapter();
    final jpeg = photo('jpeg', 'PAIR.JPG', megabytes: 5);
    camera.files
      ..clear()
      ..add(jpeg);
    final saved = File(
      '${Directory.systemTemp.path}/camport-preview-${DateTime.now().microsecondsSinceEpoch}.jpg',
    )..writeAsBytesSync(portraitJpeg());
    addTearDown(() => saved.deleteSync());
    TransferJob? completedJob;
    await _openPair(
      tester,
      camera: camera,
      previewId: 'jpeg',
      onImportForView: (files) async {
        completedJob = _job(
          file: jpeg,
          state: TransferState.completed,
          publishState: PublishState.published,
          destinationPath: saved.path,
        );
        return PreviewImportResult(
          completed: {files.single.id: saved.path},
          queued: const [],
          failed: const {},
        );
      },
      importedJobs: () => [if (completedJob != null) completedJob!],
    );
    await tester.tap(find.byKey(photoPreviewDownloadKey));
    await tester.pumpAndSettle();
    expect(find.text('已保存原片'), findsOneWidget);

    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    expect(find.text('已保存原片'), findsOneWidget);
    expect(find.text('保存位置：${saved.path}'), findsOneWidget);
    expect(find.byKey(const ValueKey('saved-original-image')), findsOneWidget);

    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('preview-jpeg')));
    await tester.pumpAndSettle();
    expect(find.text('已保存原片'), findsOneWidget);
    expect(find.text('保存位置：${saved.path}'), findsOneWidget);
    expect(find.byKey(const ValueKey('saved-original-image')), findsOneWidget);
  });

  for (final theme in [ThemeData.light(), ThemeData.dark()]) {
    for (final size in [const Size(390, 844), const Size(844, 390)]) {
      final mode = theme.brightness == Brightness.dark ? 'dark' : 'bright';
      final orientation = size.width > size.height ? 'landscape' : 'portrait';
      testWidgets('download controls stay usable in $mode $orientation', (
        tester,
      ) async {
        final camera = ThumbnailListingAdapter();
        final jpeg = photo('jpeg', 'PAIR.JPG', megabytes: 5);
        camera.files
          ..clear()
          ..add(jpeg);
        await _openPair(
          tester,
          camera: camera,
          previewId: 'jpeg',
          theme: theme,
          size: size,
          importedJobs: () => [
            _job(
              file: jpeg,
              state: TransferState.failed,
              lastError: '目标目录不可写：请检查共享存储权限后重试，原文件保持不变',
            ),
          ],
        );
        expect(tester.takeException(), isNull);
        expect(find.byKey(photoPreviewDownloadKey), findsOneWidget);
        expect(find.byKey(photoPreviewDownloadStatusKey), findsOneWidget);
        expect(find.byKey(photoPreviewRetryKey), findsOneWidget);
        expect(find.textContaining('下载失败：'), findsOneWidget);
      });
    }
  }
}
