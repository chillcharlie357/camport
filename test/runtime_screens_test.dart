import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:camport/app/app_runtime.dart';
import 'package:camport/app/app_theme.dart';
import 'package:camport/app/camera_transfer_app.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_adapter.dart';
import 'package:camport/features/connection/connect_screen.dart';
import 'package:camport/features/import_queue/import_queue_screen.dart';
import 'package:camport/platform/transfer_background.dart';

import 'orientation_fixtures.dart';

class ScreenBackground extends TransferBackground {
  ScreenBackground()
    : super(channel: const MethodChannel('test/runtime-screens-background'));

  int preparations = 0;
  int settingsOpened = 0;
  int starts = 0;
  final routeChanges = <bool>[];
  final disposed = Completer<void>();
  Completer<Map<String, Object?>>? pendingNetwork;

  @override
  Future<Map<String, Object?>?> setCameraRouteActive(bool active) async {
    routeChanges.add(active);
    return null;
  }

  @override
  Future<Map<String, Object?>> prepareNetwork() async {
    preparations++;
    return pendingNetwork?.future ??
        {'connected': false, 'message': '本地网络权限未允许，请在系统设置中允许后重试'};
  }

  @override
  Future<void> openWifiSettings() async => settingsOpened++;
  @override
  Future<void> start({required int pendingFiles}) async => starts++;
  @override
  Future<void> stop() async {}
  @override
  Future<void> releaseNetwork() async {}
  @override
  Future<void> update({
    required String filename,
    required int bytes,
    int? total,
  }) async {}
  @override
  Future<void> dispose() async {
    await super.dispose();
    if (!disposed.isCompleted) disposed.complete();
  }
}

enum SourceMode { fail, hold, complete }

class ScreenSource implements CameraAdapter {
  SourceMode mode = SourceMode.hold;
  int downloads = 0;
  final payload = List.generate(64, (i) => i);

  @override
  Stream<TransferProgress> downloadOriginal(String id, String destination) {
    downloads++;
    if (mode == SourceMode.fail) return Stream.error(StateError('测试来源暂不可用'));
    final controller = StreamController<TransferProgress>();
    var cancelled = false;
    controller.onCancel = () {
      cancelled = true;
    };
    controller.onListen = () {
      unawaited(
        () async {
          await File(destination).writeAsBytes(
            mode == SourceMode.hold ? payload.sublist(0, 16) : payload,
            flush: true,
          );
          if (cancelled) return;
          controller.add(
            TransferProgress(
              bytesTransferred: mode == SourceMode.hold ? 16 : payload.length,
              totalBytes: payload.length,
            ),
          );
          if (mode != SourceMode.hold) await controller.close();
        }().catchError((Object error, StackTrace stack) {
          if (!cancelled) controller.addError(error, stack);
        }),
      );
    };
    return controller.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();
  late Directory root;
  late ScreenBackground background;
  late ScreenSource source;
  late AppRuntime runtime;
  const file = CameraFile(
    id: '1:2',
    name: 'DSC_0001.ARW',
    extension: 'ARW',
    format: CameraFileFormat.raw,
    byteLength: 64,
    thumbnailKey: 'source-v1',
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('runtime-screens-');
    background = ScreenBackground();
    source = ScreenSource();
    runtime = AppRuntime(
      supportDirectory: Directory('${root.path}/state'),
      cacheDirectory: Directory('${root.path}/cache'),
      importDirectory: Directory('${root.path}/imports'),
      background: background,
      resolveAdapter: (_) async => source,
    );
    await runtime.ready;
  });

  tearDown(() async {
    await runtime.close();
    await background.disposed.future;
    await root.delete(recursive: true);
  });

  Future<void> addJob(WidgetTester tester) async {
    await tester.runAsync(
      () => runtime.queue.add(
        cameraId: 'camera-1',
        files: [file],
        destination: runtime.importDirectory,
      ),
    );
  }

  Future<void> waitFor(WidgetTester tester, bool Function() predicate) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 500 && !predicate(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(predicate(), isTrue);
    });
    await tester.pump();
  }

  Future<void> waitForWidget(
    WidgetTester tester,
    bool Function() predicate,
  ) async {
    for (var i = 0; i < 200 && !predicate(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump();
    }
    expect(predicate(), isTrue);
  }

  // Queue writes initiated from widget callbacks chain futures in the test's
  // fake-async zone. Close and drain within that zone before tearDown awaits
  // the runtime from the real async zone.
  Future<void> closeRuntime(WidgetTester tester) async {
    var closed = false;
    unawaited(runtime.close().whenComplete(() => closed = true));
    await waitForWidget(tester, () => closed);
    await tester.pumpWidget(const SizedBox());
  }

  testWidgets(
    'startup failure can retry and the app owns only its opened runtime',
    (tester) async {
      var attempts = 0;
      await tester.pumpWidget(
        CameraTransferApp(
          runtimeFactory: () async {
            if (++attempts == 1) throw const FileSystemException('测试初始化失败');
            return runtime;
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('初始化失败'), findsWidgets);
      await tester.tap(find.text('重试初始化'));
      await tester.pumpAndSettle();
      expect(find.text('连接你的相机'), findsOneWidget);
      expect(find.text('扫描相机二维码'), findsOneWidget);
      expect(attempts, 2);
      expect(background.disposed.isCompleted, isFalse);
      await tester.runAsync(() => runtime.close());
      await tester.pumpWidget(const SizedBox());
      await waitFor(tester, () => background.disposed.isCompleted);
    },
  );

  test('calendar controller is reused until the camera session changes', () {
    final first = runtime.calendarController('camera-1');
    expect(runtime.calendarController('camera-1'), same(first));

    runtime.connectionEpoch++;
    final next = runtime.calendarController('camera-1');
    expect(next, isNot(same(first)));
    expect(runtime.calendarController('camera-1'), same(next));
  });

  testWidgets(
    'manual form rejects public IP and invalid port before network work',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(home: ConnectScreen(runtime: runtime)),
      );
      await tester.tap(find.text('其他连接方式'));
      await tester.pumpAndSettle();
      final submit = find.byKey(const Key('manual-connect'));
      await tester.ensureVisible(submit);
      await tester.enterText(find.byKey(const Key('camera-host')), '8.8.8.8');
      await tester.enterText(find.byKey(const Key('camera-port')), '70000');
      await tester.tap(submit);
      await tester.pump();
      expect(find.textContaining('局域网 IPv4'), findsWidgets);
      expect(find.textContaining('1–65535'), findsOneWidget);
      expect(background.preparations, 0);
      await tester.enterText(
        find.byKey(const Key('camera-host')),
        '192.168.122.1',
      );
      await tester.enterText(find.byKey(const Key('camera-port')), '15740');
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(background.preparations, 1);
      expect(find.textContaining('本地网络权限未允许'), findsOneWidget);
      expect(source.downloads, 0);
    },
  );

  testWidgets(
    'Wi-Fi settings use injected service and duplicate connection taps are disabled',
    (tester) async {
      background.pendingNetwork = Completer<Map<String, Object?>>();
      await tester.pumpWidget(
        MaterialApp(home: ConnectScreen(runtime: runtime)),
      );
      await tester.tap(find.text('其他连接方式'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('打开 Wi-Fi 设置'));
      await tester.tap(find.text('打开 Wi-Fi 设置'));
      await tester.pumpAndSettle();
      expect(background.settingsOpened, 1);
      await tester.enterText(
        find.byKey(const Key('camera-host')),
        '192.168.122.1',
      );
      final submit = find.byKey(const Key('manual-connect'));
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pump();
      await tester.ensureVisible(submit);
      expect(tester.widget<FilledButton>(submit).onPressed, isNull);
      await tester.tap(submit);
      await tester.pump();
      expect(background.preparations, 1);
      background.pendingNetwork!.complete({
        'connected': false,
        'message': '请先加入 DIRECT 相机 Wi-Fi',
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('请先加入 DIRECT'), findsOneWidget);
    },
  );

  testWidgets('queue continue, pause, and cancel mutate the durable queue', (
    tester,
  ) async {
    await addJob(tester);
    await tester.pumpWidget(
      MaterialApp(home: ImportQueueScreen(runtime: runtime)),
    );
    expect(find.text('待导入'), findsOneWidget);
    await tester.runAsync(() => runtime.resumeTransfers());
    await tester.pump();
    await waitFor(
      tester,
      () => runtime.queue.jobs.first.bytesTransferred == 16,
    );
    expect(runtime.queue.isRunning, isTrue);
    await tester.runAsync(() => runtime.pauseTransfers());
    await tester.pump();
    await waitFor(tester, () => !runtime.queue.isRunning);
    expect(runtime.autoResume, isFalse);
    expect(runtime.queue.jobs.first.state, TransferState.interrupted);
    await tester.runAsync(
      () => runtime.queue.cancel(runtime.queue.jobs.first.id),
    );
    await tester.pump();
    await waitFor(
      tester,
      () => runtime.queue.jobs.first.state == TransferState.cancelled,
    );
    expect(find.text('已取消'), findsOneWidget);
    expect(
      await tester.runAsync(
        () => File(runtime.queue.jobs.first.temporaryPath!).exists(),
      ),
      isTrue,
    );
    expect(background.starts, 1);
  });

  testWidgets(
    'queue summarizes temporary files and confirms cleanup before deleting',
    (tester) async {
      await addJob(tester);
      await tester.runAsync(() => runtime.resumeTransfers());
      await tester.pump();
      await waitFor(
        tester,
        () => runtime.queue.jobs.single.bytesTransferred == 16,
      );
      final job = runtime.queue.jobs.single;
      await tester.runAsync(() => runtime.queue.cancel(job.id));
      await waitFor(
        tester,
        () => runtime.queue.jobs.single.state == TransferState.cancelled,
      );
      final partial = File(job.temporaryPath!);
      expect(await tester.runAsync(partial.exists), isTrue);

      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      await waitForWidget(
        tester,
        () => find
            .byKey(const Key('temporary-summary-total'))
            .evaluate()
            .isNotEmpty,
      );
      expect(find.byKey(const Key('temporary-files-card')), findsOneWidget);
      expect(
        tester
            .widget<Text>(find.byKey(const Key('temporary-summary-total')))
            .data,
        '共占用 16 B',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const Key('temporary-summary-cleanable')))
            .data,
        '可清理 16 B',
      );

      await tester.tap(find.byKey(const Key('cleanup-temporary-files')));
      await tester.pumpAndSettle();
      expect(find.text('清理临时文件？'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('需要重新开始传输'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('cancel-cleanup-temporary-files')));
      await tester.pumpAndSettle();
      expect(await tester.runAsync(partial.exists), isTrue);
      expect(runtime.queue.jobs.single.temporaryPath, job.temporaryPath);

      await tester.tap(find.byKey(const Key('cleanup-temporary-files')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('confirm-cleanup-temporary-files')),
      );
      await tester.pump();
      await waitForWidget(
        tester,
        () =>
            runtime.queue.jobs.single.temporaryPath == null &&
            find.byKey(const Key('temporary-files-card')).evaluate().isEmpty,
      );
      await tester.pumpAndSettle();

      expect(find.text('已清理 1 个临时文件，释放 16 B'), findsOneWidget);
      expect(find.byKey(const Key('temporary-files-card')), findsNothing);
      final cleaned = runtime.queue.jobs.single;
      expect(cleaned.state, TransferState.cancelled);
      expect(cleaned.temporaryPath, isNull);
      expect(cleaned.bytesTransferred, 0);
      expect(cleaned.lastError, contains('临时文件已清理'));
      await closeRuntime(tester);
    },
  );

  testWidgets(
    'queue cleanup surfaces deletion failure and can retry successfully',
    (tester) async {
      if (Platform.isWindows) return;
      await addJob(tester);
      await tester.runAsync(() => runtime.resumeTransfers());
      await tester.pump();
      await waitFor(
        tester,
        () => runtime.queue.jobs.single.bytesTransferred == 16,
      );
      final job = runtime.queue.jobs.single;
      await tester.runAsync(() => runtime.queue.cancel(job.id));
      await waitFor(
        tester,
        () => runtime.queue.jobs.single.state == TransferState.cancelled,
      );
      final partial = File(job.temporaryPath!);
      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      await waitForWidget(
        tester,
        () => find
            .byKey(const Key('cleanup-temporary-files'))
            .evaluate()
            .isNotEmpty,
      );
      final directory = partial.parent.path;
      Process.runSync('chmod', ['555', directory]);
      addTearDown(() => Process.runSync('chmod', ['755', directory]));

      await tester.tap(find.byKey(const Key('cleanup-temporary-files')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('confirm-cleanup-temporary-files')),
      );
      await tester.pump();
      await waitForWidget(
        tester,
        () =>
            runtime.queue.temporaryCleanupWarning != null &&
            find
                .byKey(const Key('temporary-cleanup-warning'))
                .evaluate()
                .isNotEmpty &&
            find.text('清理临时文件').evaluate().isNotEmpty,
      );
      await tester.pump();
      expect(find.textContaining('无法清理'), findsWidgets);
      expect(await tester.runAsync(partial.exists), isTrue);
      expect(runtime.queue.jobs.single.temporaryPath, job.temporaryPath);

      Process.runSync('chmod', ['755', directory]);
      final cleanupButton = find.byKey(const Key('cleanup-temporary-files'));
      await tester.ensureVisible(cleanupButton);
      await tester.pumpAndSettle();
      await tester.tap(cleanupButton);
      await tester.pumpAndSettle();
      expect(find.text('清理临时文件？'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('confirm-cleanup-temporary-files')),
      );
      await tester.pump();
      await waitForWidget(
        tester,
        () =>
            runtime.queue.jobs.single.temporaryPath == null &&
            runtime.queue.temporaryCleanupWarning == null,
      );
      await tester.pump();
      expect(runtime.queue.temporaryCleanupWarning, isNull);
      expect(runtime.queue.jobs.single.temporaryPath, isNull);
      await closeRuntime(tester);
    },
  );

  testWidgets(
    'cleanup confirmation never widens to partials made cleanable afterwards',
    (tester) async {
      await addJob(tester);
      await tester.runAsync(() => runtime.resumeTransfers());
      await tester.pump();
      await waitFor(
        tester,
        () => runtime.queue.jobs.single.bytesTransferred == 16,
      );
      final first = runtime.queue.jobs.single;
      await tester.runAsync(() => runtime.queue.cancel(first.id));
      await waitFor(
        tester,
        () => runtime.queue.jobs.single.state == TransferState.cancelled,
      );
      final firstPartial = File(first.temporaryPath!);
      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      await waitForWidget(
        tester,
        () => find
            .byKey(const Key('cleanup-temporary-files'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(find.byKey(const Key('cleanup-temporary-files')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('1 个'),
        ),
        findsOneWidget,
      );

      const secondFile = CameraFile(
        id: '1:3',
        name: 'DSC_0002.ARW',
        extension: 'ARW',
        format: CameraFileFormat.raw,
        byteLength: 64,
        thumbnailKey: 'source-v2',
      );
      await tester.runAsync(
        () => runtime.queue.add(
          cameraId: 'camera-1',
          files: [secondFile],
          destination: runtime.importDirectory,
        ),
      );
      await tester.runAsync(() => runtime.resumeTransfers());
      await tester.pump();
      await waitFor(
        tester,
        () => runtime.queue.jobs.last.bytesTransferred == 16,
      );
      final second = runtime.queue.jobs.last;
      await tester.runAsync(() => runtime.queue.cancel(second.id));
      await waitFor(
        tester,
        () => runtime.queue.jobs.last.state == TransferState.cancelled,
      );
      final secondPartial = File(second.temporaryPath!);
      expect(await tester.runAsync(secondPartial.exists), isTrue);

      await tester.tap(
        find.byKey(const Key('confirm-cleanup-temporary-files')),
      );
      await tester.pump();
      await waitForWidget(
        tester,
        () => runtime.queue.jobs.first.temporaryPath == null,
      );
      expect(await tester.runAsync(firstPartial.exists), isFalse);
      expect(await tester.runAsync(secondPartial.exists), isTrue);
      expect(runtime.queue.jobs.last.temporaryPath, second.temporaryPath);
      final remaining = await tester.runAsync(
        () => runtime.queue.temporarySummary(),
      );
      expect(remaining!.cleanableJobCount, 1);
      expect(remaining.cleanableBytes, 16);
      await closeRuntime(tester);
    },
  );

  testWidgets(
    'failed job retry performs a real local copy and exposes local checksum',
    (tester) async {
      source.mode = SourceMode.fail;
      await addJob(tester);
      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      await tester.runAsync(() => runtime.resumeTransfers());
      await tester.pump();
      await waitFor(
        tester,
        () =>
            runtime.queue.jobs.first.state == TransferState.failed &&
            !runtime.queue.isRunning,
      );
      expect(find.textContaining('测试来源暂不可用'), findsOneWidget);
      await tester.tap(find.text('DSC_0001.ARW'));
      await tester.pumpAndSettle();
      expect(find.text('应用私有目录'), findsOneWidget);
      expect(find.text('未发布'), findsOneWidget);
      expect(find.text('最近错误'), findsOneWidget);
      expect(find.textContaining('测试来源暂不可用'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      source.mode = SourceMode.complete;
      await tester.runAsync(
        () => runtime.queue.retry(runtime.queue.jobs.first.id),
      );
      await tester.runAsync(() => runtime.resumeTransfers());
      await tester.pump();
      await waitFor(
        tester,
        () =>
            runtime.queue.jobs.first.state == TransferState.completed &&
            !runtime.queue.isRunning,
      );
      expect(source.downloads, 2);
      final job = runtime.queue.jobs.first;
      await tester.tap(find.text('DSC_0001.ARW'));
      await tester.pumpAndSettle();
      expect(find.text('本机 SHA-256'), findsOneWidget);
      expect(find.text(job.checksum!), findsOneWidget);
      expect(find.text('已发布'), findsOneWidget);
      expect(find.text(job.destinationPath), findsOneWidget);
      expect(
        await tester.runAsync(() => File(job.destinationPath).readAsBytes()),
        source.payload,
      );
    },
  );

  for (final format in [CameraFileFormat.jpeg, CameraFileFormat.png]) {
    testWidgets('queue shows upright $format without changing original bytes', (
      tester,
    ) async {
      final jpeg = format == CameraFileFormat.jpeg;
      final bytes = jpeg ? portraitJpeg() : portraitPng();
      final digest = sha256.convert(bytes).toString();
      source.payload
        ..clear()
        ..addAll(bytes);
      source.mode = SourceMode.complete;
      final photo = CameraFile(
        id: '1:3',
        name: jpeg ? 'portrait.JPG' : 'portrait.PNG',
        extension: jpeg ? 'JPG' : 'PNG',
        format: format,
        byteLength: bytes.length,
      );
      await tester.runAsync(() async {
        await runtime.queue.add(
          cameraId: 'camera-1',
          files: [photo],
          destination: runtime.importDirectory,
        );
        await runtime.resumeTransfers();
      });
      await waitFor(
        tester,
        () => runtime.queue.jobs.single.state == TransferState.completed,
      );
      final job = runtime.queue.jobs.single;
      expect(job.checksum, digest);
      await tester.pumpWidget(
        MaterialApp(home: ImportQueueScreen(runtime: runtime)),
      );
      await tester.tap(find.text(photo.name));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看本机照片'));
      await tester.pump();
      await expectPortrait(
        tester,
        within: find.byKey(const Key('photo-viewer')),
      );
      final saved = await tester.runAsync(
        () => File(job.destinationPath).readAsBytes(),
      );
      expect(saved, bytes);
      expect(sha256.convert(saved!).toString(), digest);
      expect(source.downloads, 1);
    });
  }

  testWidgets('disconnected home has no samples, brand, or default model', (
    tester,
  ) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      CameraTransferApp(runtimeFactory: () async => runtime),
    );
    await tester.pumpAndSettle();
    for (final width in [390.0, 800.0, 1200.0]) {
      await tester.binding.setSurfaceSize(Size(width, 1000));
      await tester.pumpAndSettle();
      expect(find.text('连接你的相机'), findsOneWidget);
      expect(find.text('在相机上选择「发送到智能手机」'), findsOneWidget);
      expect(
        find.textContaining(RegExp(r'示例|Sony|ZV-E10|一代', caseSensitive: false)),
        findsNothing,
      );
      expect(find.text('扫描相机二维码').hitTestable(), findsOneWidget);
      expect(find.text('其他连接方式').hitTestable(), findsOneWidget);
      expect(find.text('已保存的相机'), findsNothing);
      expect(tester.takeException(), isNull);
    }
    expect(runtime.connected, isFalse);
    expect(runtime.profile, isNull);
    expect(runtime.queue.jobs, isEmpty);
    expect(source.downloads, 0);
    expect(background.preparations, 0);
    expect(background.disposed.isCompleted, isFalse);
    expect(find.byTooltip('导入队列'), findsNothing);
    await tester.runAsync(() => runtime.close());
    await tester.pumpWidget(const SizedBox());
    await waitFor(tester, () => background.disposed.isCompleted);
  });

  testWidgets('debug builds show a non-interactive corner marker', (
    tester,
  ) async {
    await tester.pumpWidget(
      CameraTransferApp(runtimeFactory: () async => runtime),
    );
    await tester.pumpAndSettle();
    final badge = find.byKey(const ValueKey('debug-corner-badge'));
    expect(badge, findsOneWidget);
    expect(find.text('DEBUG'), findsOneWidget);
    expect(
      tester
          .widget<IgnorePointer>(
            find.ancestor(of: badge, matching: find.byType(IgnorePointer)),
          )
          .ignoring,
      isTrue,
    );
    expect(
      find.ancestor(of: badge, matching: find.byType(ExcludeSemantics)),
      findsOneWidget,
    );
    await tester.runAsync(() => runtime.close());
    await tester.pumpWidget(const SizedBox());
    await waitFor(tester, () => background.disposed.isCompleted);
  });

  testWidgets('app follows system brightness with neutral dark surfaces', (
    tester,
  ) async {
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpWidget(
      CameraTransferApp(runtimeFactory: () async => runtime),
    );
    await tester.pumpAndSettle();
    final darkContext = tester.element(find.text('连接你的相机'));
    final darkTheme = Theme.of(darkContext);
    expect(darkTheme.brightness, Brightness.dark);
    expect(
      darkTheme.scaffoldBackgroundColor.computeLuminance(),
      lessThan(0.05),
    );
    expect(darkTheme.colorScheme.surface.computeLuminance(), lessThan(0.1));
    expect(
      darkTheme.colorScheme.onSurface.computeLuminance(),
      greaterThan(0.6),
    );
    expect(darkTheme.colorScheme.primary.computeLuminance(), greaterThan(0.2));
    expect(AppTheme.dark.scaffoldBackgroundColor, isNot(AppTheme.canvas));
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.system,
    );

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    final lightContext = tester.element(find.text('连接你的相机'));
    expect(Theme.of(lightContext).brightness, Brightness.light);
    expect(tester.takeException(), isNull);
    await tester.runAsync(() => runtime.close());
    await tester.pumpWidget(const SizedBox());
    await waitFor(tester, () => background.disposed.isCompleted);
  });

  testWidgets(
    'home and connection screens adapt to light, dark, portrait, and landscape',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpWidget(
        CameraTransferApp(runtimeFactory: () async => runtime),
      );
      await tester.pumpAndSettle();
      final darkHomeTitle = tester.widget<Text>(find.text('连接你的相机'));
      expect(darkHomeTitle.style?.color, Colors.white);
      expect(darkHomeTitle.style?.fontSize, 26);
      expect(
        tester.getRect(find.byType(Image)),
        const Rect.fromLTWH(16, 59, 358, 236),
      );
      expect(
        tester.getSize(find.widgetWithText(TextButton, '扫描相机二维码')),
        const Size(358, 46),
      );
      expect(tester.takeException(), isNull);

      for (final size in const [
        Size(668, 1069),
        Size(1069, 668),
        Size(1280, 800),
      ]) {
        tester.view.physicalSize = size;
        await tester.pumpAndSettle();
        final cover = tester.getRect(find.byType(Image));
        if (size.width > size.height) {
          expect(cover.left, 26);
          expect(cover.bottom, greaterThan(size.height - 175));
          expect(
            tester.getCenter(find.text('浏览本机缓存')).dy,
            greaterThan(size.height * .65),
          );
        } else {
          expect(cover.width, size.width - 48);
        }
        expect(tester.takeException(), isNull);
      }
      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byType(Image)),
        const Rect.fromLTWH(18, 50, 394, 178),
      );
      expect(find.text('已连接相机 Wi-Fi？搜索相机'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('其他连接方式'));
      await tester.pumpAndSettle();
      expect(find.text('手动连接'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('camera-host')),
        '192.168.122.1',
      );
      await tester.enterText(find.byKey(const Key('camera-port')), '15741');
      await tester.pump();
      expect(tester.takeException(), isNull);

      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('camera-host')))
            .controller
            ?.text,
        '192.168.122.1',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('camera-port')))
            .controller
            ?.text,
        '15741',
      );
      expect(tester.takeException(), isNull);

      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(find.text('手动连接'))).brightness,
        Brightness.light,
      );
      expect(tester.takeException(), isNull);

      await tester.runAsync(() => runtime.close());
      await tester.pumpWidget(const SizedBox());
      await waitFor(tester, () => background.disposed.isCompleted);
    },
  );

  testWidgets(
    'an in-progress connection stage and manual inputs survive rotation',
    (tester) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(390, 844));
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: ConnectScreen(runtime: runtime, manualOnOpen: true),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('camera-host')),
        '192.168.122.1',
      );
      await tester.enterText(find.byKey(const Key('camera-port')), '15741');
      final pending = background.pendingNetwork =
          Completer<Map<String, Object?>>();
      final submit = find.byKey(const Key('manual-connect'));
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pump();
      expect(background.preparations, 1);
      expect(find.text('正在连接相机 Wi-Fi'), findsOneWidget);
      expect(find.text('等待相机网络'), findsOneWidget);

      await tester.binding.setSurfaceSize(const Size(844, 390));
      await tester.pump();
      await tester.pump();
      expect(find.text('正在连接相机 Wi-Fi'), findsOneWidget);
      expect(find.text('等待相机网络'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('camera-host')))
            .controller
            ?.text,
        '192.168.122.1',
      );
      expect(tester.takeException(), isNull);

      background.pendingNetwork = null;
      pending.complete({'connected': false, 'message': '相机 Wi-Fi 尚未就绪'});
      for (
        var i = 0;
        i < 300 && find.textContaining('相机 Wi-Fi 尚未就绪').evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 2)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.textContaining('相机 Wi-Fi 尚未就绪'), findsOneWidget);
      expect(find.text('重试连接'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('camera-port')))
            .controller
            ?.text,
        '15741',
      );
      expect(tester.takeException(), isNull);

      await tester.runAsync(() => runtime.close());
      await tester.pumpWidget(const SizedBox());
      await waitFor(tester, () => background.disposed.isCompleted);
    },
  );
}
