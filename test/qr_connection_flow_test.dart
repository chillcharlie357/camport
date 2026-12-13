import 'dart:async';
import 'dart:io';

import 'package:camport/app/app_runtime.dart';
import 'package:camport/data/adapters/camera_session_factory.dart';
import 'package:camport/data/sony/sony_qr.dart';
import 'package:camport/domain/models/camera_profile.dart';
import 'package:camport/domain/models/camera_capabilities.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/ports/camera_session.dart';
import 'package:camport/features/connection/connect_screen.dart';
import 'package:camport/features/gallery/gallery_screen.dart';
import 'package:camport/platform/transfer_background.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

final camera = CameraProfile(
  id: 'camera-1',
  displayName: 'Camera',
  model: 'Discovery placeholder',
  connectionKind: ConnectionKind.cameraAccessPoint,
  connectionConfiguration: const {
    'adapter': 'fake',
    'host': '192.168.122.1',
    'port': '15740',
  },
);
const credential = CameraWifiCredential(
  ssid: 'DIRECT-camera',
  password: 'password',
  security: 'WPA',
);

class FlowBackground extends TransferBackground {
  FlowBackground() : super(channel: const MethodChannel('test/qr-flow'));
  Completer<Map<String, Object?>>? joining;
  Completer<Map<String, Object?>>? preparing;
  int releases = 0;
  final interruptions = StreamController<BackgroundTransferEvent>.broadcast();

  @override
  Stream<BackgroundTransferEvent> get events => interruptions.stream;

  @override
  Future<Map<String, Object?>> joinCameraWifi({
    required String ssid,
    required String password,
    required String security,
    bool hidden = false,
  }) =>
      joining?.future ??
      Future.value({
        'connected': true,
        'message': '已连接相机 Wi-Fi',
        'host': '192.168.122.1',
      });

  @override
  Future<Map<String, Object?>> prepareNetwork() async =>
      preparing?.future ??
      {'connected': true, 'message': '已绑定相机 Wi-Fi', 'host': '192.168.122.1'};

  @override
  Future<void> releaseNetwork() async => releases++;
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {
    await interruptions.close();
    await super.dispose();
  }
}

class FlowFactory implements CameraSessionFactory {
  bool transportLost = false;
  int searches = 0;
  int failuresBeforeFound = 0;
  int failuresBeforeHandshake = 0;
  Completer<void>? handshake;
  @override
  String get id => 'fake';
  @override
  void validateSavedProfile(CameraProfile profile) {}
  @override
  Future<List<CameraProfile>> discover() async {
    searches++;
    if (searches <= failuresBeforeFound) return [];
    return [camera];
  }

  @override
  CameraSession create({required Uint8List guid}) => FlowSession(this);
}

class FlowSession implements CameraSession {
  FlowSession(this.factory);
  final FlowFactory factory;
  CameraProfile? _profile;
  @override
  bool get connected => _profile != null && !factory.transportLost;
  @override
  CameraProfile? get profile => _profile;
  @override
  String? get cacheNamespace => null;
  @override
  Future<CameraProfile> connect(CameraProfile target) async {
    await factory.handshake?.future;
    if (factory.failuresBeforeHandshake-- > 0) {
      throw const SocketException('temporary handshake failure');
    }
    factory.transportLost = false;
    _profile = CameraProfile(
      id: target.id,
      displayName: 'Sony ZV-E10',
      model: 'ZV-E10',
      connectionKind: target.connectionKind,
      connectionConfiguration: target.connectionConfiguration,
    );
    return _profile!;
  }

  @override
  Future<void> close() async => _profile = null;
  @override
  Future<CameraCapabilities> discoverCapabilities() async =>
      const CameraCapabilities(
        canListFiles: true,
        hasThumbnails: true,
        canDownloadOriginals: true,
        canRemoteControl: false,
        hasLiveView: false,
      );
  @override
  Future<CameraPage<CameraFile>> listFiles({String? cursor, bool newestFirst = false}) async =>
      CameraPage(
        items: const [
          CameraFile(
            id: 'jpeg-1',
            name: 'DSC_0001.JPG',
            extension: 'JPG',
            format: CameraFileFormat.jpeg,
            byteLength: 4096,
            thumbnailKey: 'version-1',
          ),
        ],
      );

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();
  late Directory root;
  late FlowBackground background;
  late FlowFactory factory;
  late AppRuntime runtime;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('qr-flow-');
    background = FlowBackground();
    factory = FlowFactory();
    runtime = AppRuntime(
      supportDirectory: Directory('${root.path}/state'),
      cacheDirectory: Directory('${root.path}/cache'),
      importDirectory: Directory('${root.path}/imports'),
      background: background,
      sessionRegistry: CameraSessionRegistry([factory]),
      connectionRetryDelay: Duration.zero,
    );
    await runtime.ready;
  });
  tearDown(() async {
    await runtime.close();
    await root.delete(recursive: true);
  });

  test(
    'QR join recovers from transient discovery and handshake failures',
    () async {
      factory.failuresBeforeFound = 1;
      factory.failuresBeforeHandshake = 1;
      final stages = <CameraConnectionStage>[];
      runtime.addListener(() {
        if (runtime.connectionStage case final stage?) stages.add(stage);
      });
      final result = await runtime.connectFromQr(credential);
      expect(result.displayName, 'Sony ZV-E10');
      expect(runtime.connected, isTrue);
      expect(
        stages,
        containsAllInOrder([
          CameraConnectionStage.joiningWifi,
          CameraConnectionStage.searching,
          CameraConnectionStage.connecting,
          CameraConnectionStage.ready,
        ]),
      );
    },
  );

  test(
    'cancelled QR join cannot advance when its result arrives late',
    () async {
      background.joining = Completer<Map<String, Object?>>();
      final attempt = runtime.connectFromQr(credential);
      await Future<void>.delayed(Duration.zero);
      await runtime.cancelConnection();
      final cancelled = expectLater(attempt, throwsStateError);
      final oldJoin = background.joining!;
      background.joining = null;
      await runtime.connectFromQr(credential);
      oldJoin.complete({
        'connected': true,
        'message': 'late network',
        'host': '192.168.122.1',
      });
      await cancelled;
      expect(runtime.profile?.displayName, 'Sony ZV-E10');
      expect(factory.searches, 1);
      expect(runtime.connectionStage, isNull);
    },
  );

  test('discovery retry stops after three unsuccessful searches', () async {
    factory.failuresBeforeFound = 3;
    await expectLater(runtime.connectFromQr(credential), throwsStateError);
    expect(factory.searches, 3);
    expect(runtime.failedConnectionStage, CameraConnectionStage.searching);
    expect(runtime.connected, isFalse);
  });

  testWidgets(
    'scanning opens the usable gallery with camera-reported identity',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ConnectScreen(
            runtime: runtime,
            scanQr: (_) async => credential,
          ),
        ),
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('scan-connect')));
        for (var i = 0; i < 100 && !runtime.connected; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(runtime.connected, isTrue);
      });
      await tester.pumpAndSettle();
      expect(find.byType(GalleryScreen), findsOneWidget);
      expect(find.textContaining('Sony ZV-E10'), findsWidgets);
      expect(runtime.connected, isTrue);
      await tester.tap(find.byKey(const ValueKey('select-jpeg-1')));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 个文件'), findsOneWidget);
      expect(runtime.queue.jobs, isEmpty);

      runtime.didChangeAppLifecycleState(AppLifecycleState.paused);
      factory.failuresBeforeHandshake = 5;
      background.interruptions.add(BackgroundTransferEvent.networkLost);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(runtime.error, isA<CameraWifiUnavailableException>());
      expect(find.textContaining('连接中断'), findsOneWidget);
    },
  );

  test(
    'late discovery network failure cannot release a newer QR route',
    () async {
      final old = background.preparing = Completer<Map<String, Object?>>();
      final cancelled = expectLater(
        runtime.connectFromQr(credential),
        throwsStateError,
      );
      await Future<void>.delayed(Duration.zero);
      expect(runtime.discovering, isTrue);
      await runtime.cancelConnection();
      background.preparing = null;
      await runtime.connectFromQr(credential);
      final releases = background.releases;
      old.complete({'connected': false, 'message': 'old network'});
      await cancelled;
      expect(background.releases, releases);
      expect(runtime.networkMessage, '已绑定相机 Wi-Fi');
      expect(runtime.error, isNull);
    },
  );

  testWidgets('cancel allows immediate rescan and ignores old Wi-Fi failure', (
    tester,
  ) async {
    final old = background.joining = Completer<Map<String, Object?>>();
    await tester.pumpWidget(
      MaterialApp(
        home: ConnectScreen(
          runtime: runtime,
          scanOnOpen: true,
          scanQr: (_) async => credential,
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('取消连接'));
    await tester.pumpAndSettle();
    final next = background.joining = Completer<Map<String, Object?>>();
    await tester.tap(find.byKey(const Key('scan-connect')));
    await tester.pump();
    old.complete({'connected': false, 'message': '上次已取消'});
    await tester.pump();
    expect(find.text('正在连接相机 Wi-Fi'), findsOneWidget);
    next.complete({'connected': false, 'message': '用户未授权'});
    await tester.pumpAndSettle();
    expect(find.text('用户未授权'), findsOneWidget);
    expect(find.text('重新扫码'), findsWidgets);
  });

  testWidgets(
    'back immediately cancels the QR operation before the route fades',
    (tester) async {
      final old = background.joining = Completer<Map<String, Object?>>();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => ConnectScreen(
                    runtime: runtime,
                    scanOnOpen: true,
                    scanQr: (_) async => credential,
                  ),
                ),
              ),
              child: const Text('扫码连接'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('扫码连接'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(runtime.joiningWifi, isTrue);
      await tester.pageBack();
      old.complete({'connected': true, 'host': '192.168.122.1'});
      await tester.pump();
      expect(factory.searches, 0);
      await tester.pumpAndSettle();
      expect(find.text('扫码连接'), findsOneWidget);
    },
  );

  test(
    'cancelling a stalled handshake frees the next scan immediately',
    () async {
      final old = factory.handshake = Completer<void>();
      final cancelled = expectLater(
        runtime.connectFromQr(credential),
        throwsStateError,
      );
      await Future<void>.delayed(Duration.zero);
      expect(runtime.connecting, isTrue);
      try {
        await runtime.cancelConnection().timeout(const Duration(seconds: 1));
        factory.handshake = null;
        await runtime.connectFromQr(credential);
      } finally {
        old.complete();
        await cancelled;
      }
      expect(runtime.connected, isTrue);
      expect(runtime.error, isNull);
      expect(runtime.connectionEpoch, 1);
    },
  );

  test(
    'resume restores a dropped protocol session without a Wi-Fi event',
    () async {
      await runtime.connectFromQr(credential);
      runtime.didChangeAppLifecycleState(AppLifecycleState.paused);
      factory.transportLost = true;
      factory.failuresBeforeHandshake = 1;
      expect(runtime.connected, isFalse);
      runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
      for (var i = 0; i < 100 && !runtime.connected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(runtime.connected, isTrue);
      expect(factory.searches, 1);
    },
  );

  testWidgets(
    'failed idle reconnect shows the reason and stops until user retry',
    (tester) async {
      await tester.runAsync(() => runtime.connectFromQr(credential));
      await tester.pumpWidget(
        MaterialApp(home: ConnectScreen(runtime: runtime)),
      );
      factory.failuresBeforeHandshake = 2;
      await tester.runAsync(() async {
        background.interruptions.add(BackgroundTransferEvent.networkLost);
        await Future<void>.delayed(Duration.zero);
        runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
        for (var i = 0; i < 100 && runtime.connectionStage != null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
      });
      await tester.pumpAndSettle();
      expect(
        find.textContaining('temporary handshake failure'),
        findsOneWidget,
      );
      expect(find.text('重试连接'), findsOneWidget);
      expect(runtime.connected, isFalse);
      expect(factory.failuresBeforeHandshake, 0);
      expect(factory.searches, 1);
    },
  );

  test('a second scan cannot interrupt an automatic reconnect', () async {
    await runtime.connectFromQr(credential);
    background.interruptions.add(BackgroundTransferEvent.networkLost);
    await Future<void>.delayed(Duration.zero);
    final pending = factory.handshake = Completer<void>();
    runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await Future<void>.delayed(Duration.zero);
    try {
      await expectLater(runtime.connectFromQr(credential), throwsStateError);
      expect(runtime.connectionStage, CameraConnectionStage.connecting);
    } finally {
      pending.complete();
      for (var i = 0; i < 100 && runtime.connecting; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
    }
    expect(runtime.connected, isTrue);
  });

  test(
    'returning to the app retries an idle camera after Wi-Fi loss',
    () async {
      await runtime.connectFromQr(credential);
      background.interruptions.add(BackgroundTransferEvent.networkLost);
      for (var i = 0; i < 100 && runtime.connected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(runtime.connected, isFalse);
      runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
      for (var i = 0; i < 100 && !runtime.connected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(runtime.profile?.displayName, 'Sony ZV-E10');
    },
  );
}
