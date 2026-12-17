import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:camport/app/app_runtime.dart';
import 'package:camport/app/camera_transfer_app.dart';
import 'package:camport/data/adapters/camera_session_factory.dart';
import 'package:camport/data/dev_log.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/data/sony/sony_discovery.dart';
import 'package:camport/data/sony/sony_qr.dart';
import 'package:camport/domain/models/camera_profile.dart';
import 'package:camport/domain/models/camera_capabilities.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/models/transfer_progress.dart';
import 'package:camport/domain/ports/camera_credential_store.dart';
import 'package:camport/domain/ports/camera_metadata_source.dart';
import 'package:camport/domain/ports/camera_session.dart';
import 'package:camport/features/connection/connect_screen.dart';
import 'package:camport/features/gallery/camera_calendar_screen.dart';
import 'package:camport/features/gallery/gallery_screen.dart';
import 'package:camport/platform/transfer_background.dart';
import 'package:flutter/foundation.dart';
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
const updated = CameraWifiCredential(
  ssid: 'DIRECT-camera-new',
  password: 'next-password',
  security: 'WPA',
);

class FlowCredentials implements CameraCredentialStore {
  final _secrets = <String, String>{};
  Object? saveFailure;
  Object? deleteFailure;
  Completer<void>? saving;
  Completer<void>? resumeSave;

  @override
  Future<void> saveSecret(String profileId, String secret) async {
    if (saveFailure case final failure?) throw failure;
    final started = saving;
    if (started != null) {
      saving = null;
      started.complete();
      await resumeSave!.future;
    }
    _secrets[profileId] = secret;
  }

  @override
  Future<String?> readSecret(String profileId) async => _secrets[profileId];

  @override
  Future<void> deleteSecret(String profileId) async {
    if (deleteFailure case final failure?) throw failure;
    _secrets.remove(profileId);
  }
}

class FlowBackground extends TransferBackground {
  FlowBackground() : super(channel: const MethodChannel('test/qr-flow'));
  Completer<Map<String, Object?>>? joining;
  Completer<Map<String, Object?>>? preparing;
  Map<String, Object?>? routeResponse;
  String? expectedHost;
  String? expectedSsid;
  bool? expectedHidden;
  final routeCalls = <bool>[];
  int joins = 0;
  int preparations = 0;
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
  }) {
    joins++;
    return joining?.future ??
        Future.value({
          'connected': true,
          'message': '已连接相机 Wi-Fi',
          'host': '192.168.122.1',
        });
  }

  @override
  Future<Map<String, Object?>> prepareNetwork() {
    preparations++;
    return preparing?.future ??
        Future.value({
          'connected': true,
          'message': '已绑定相机 Wi-Fi',
          'host': '192.168.122.1',
        });
  }

  @override
  void configureCameraNetwork({
    String? expectedHost,
    String? expectedSsid,
    bool expectedHidden = false,
  }) {
    this.expectedHost = expectedHost;
    this.expectedSsid = expectedSsid;
    this.expectedHidden = expectedHidden;
  }

  @override
  Future<Map<String, Object?>?> setCameraRouteActive(bool active) async {
    routeCalls.add(active);
    return routeResponse;
  }

  @override
  Future<void> releaseNetwork() async => releases++;
  @override
  Future<void> update({
    required String filename,
    required int bytes,
    int? total,
  }) async {}
  @override
  Future<void> start({required int pendingFiles}) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {
    await interruptions.close();
    await super.dispose();
  }
}

class FlowFactory implements CameraSessionFactory {
  String cameraId = camera.id;
  String displayName = 'Sony ZV-E10';
  List<CameraFile> files = const [
    CameraFile(
      id: 'jpeg-1',
      name: 'DSC_0001.JPG',
      extension: 'JPG',
      format: CameraFileFormat.jpeg,
      byteLength: 4096,
      thumbnailKey: 'version-1',
    ),
  ];
  bool transportLost = false;
  bool verifyIdentity = true;
  int downloads = 0;
  int searches = 0;
  int failuresBeforeFound = 0;
  int failuresBeforeHandshake = 0;
  final connects = <CameraProfile>[];
  final sessions = <FlowSession>[];
  Completer<void>? handshake;
  Completer<void>? discovery;
  Object? connectError;
  @override
  String get id => 'fake';
  @override
  void validateSavedProfile(CameraProfile profile) {}
  @override
  Future<List<CameraProfile>> discover() async {
    searches++;
    await discovery?.future;
    if (searches <= failuresBeforeFound) return [];
    return [camera];
  }

  @override
  CameraSession create({required Uint8List guid}) {
    final session = FlowSession(this);
    sessions.add(session);
    return session;
  }
}

class FlowManualFactory implements CameraSessionFactory {
  FlowManualFactory(this.inner);
  final FlowFactory inner;

  @override
  String get id => 'sony-ptp';

  @override
  void validateSavedProfile(CameraProfile profile) {
    final host = profile.connectionConfiguration['host'] ?? '';
    final port = int.tryParse(
      profile.connectionConfiguration['port'] ?? '15740',
    );
    if (port == null) throw const FormatException('Invalid Sony camera port');
    SonyCameraEndpoint.manual(host, port: port);
  }

  @override
  Future<List<CameraProfile>> discover() async => const [];

  @override
  CameraSession create({required Uint8List guid}) {
    final session = FlowSession(inner);
    inner.sessions.add(session);
    return session;
  }
}

class FlowSession
    implements
        CameraSession,
        CameraSessionLossListener,
        CameraMetadataSource,
        CameraMetadataIdentity {
  FlowSession(this.factory);
  final FlowFactory factory;
  CameraProfile? _profile;
  void Function(Object error)? _lossHandler;
  @override
  bool get connected => _profile != null && !factory.transportLost;
  @override
  CameraProfile? get profile => _profile;
  @override
  String? get cacheNamespace => null;
  @override
  Future<CameraProfile> connect(CameraProfile target) async {
    factory.connects.add(target);
    await factory.handshake?.future;
    if (factory.connectError case final error?) throw error;
    if (factory.failuresBeforeHandshake-- > 0) {
      throw const SocketException('temporary handshake failure');
    }
    factory.transportLost = false;
    _profile = CameraProfile(
      id: factory.cameraId,
      displayName: factory.displayName,
      model: 'ZV-E10',
      connectionKind: target.connectionKind,
      connectionConfiguration: {
        ...target.connectionConfiguration,
        'identityVerified': '${factory.verifyIdentity}',
      },
    );
    return _profile!;
  }

  @override
  void setSessionLossHandler(void Function(Object error)? handler) {
    _lossHandler = handler;
  }

  void reportTransportLoss([
    Object error = const SocketException('camera went to sleep'),
  ]) {
    factory.transportLost = true;
    _lossHandler?.call(error);
  }

  @override
  Future<void> close() async {
    _lossHandler = null;
    _profile = null;
  }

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
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(items: factory.files);

  @override
  Future<CameraMetadataRefresh> refreshMetadata({
    required Map<String, CameraFile> cached,
    String? cachedSignature,
    bool forceFull = false,
    CameraMetadataProgress? onProgress,
  }) async {
    final page = await listFiles();
    return CameraMetadataRefresh(files: page.items, sourceSignature: 'flow-v1');
  }

  @override
  String? get metadataSignature => connected ? 'flow-v1' : null;

  @override
  Object? get metadataSession => connected ? _profile : null;

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async => null;
  @override
  void expectFile(String fileId, {String? sourceVersion, int? byteLength}) {}
  @override
  Stream<TransferProgress> downloadOriginal(
    String fileId,
    String destinationPath,
  ) async* {
    factory.downloads++;
    await File(destinationPath)
        .writeAsBytes(List<int>.filled(4096, 7), flush: true);
    yield const TransferProgress(bytesTransferred: 4096, totalBytes: 4096);
  }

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
  late FlowCredentials credentials;
  late AppRuntime runtime;

  Future<void> openRuntime({
    bool usePlatformStore = false,
    Duration autoReconnectDelay = const Duration(minutes: 2),
  }) async {
    background = FlowBackground();
    factory = FlowFactory();
    runtime = AppRuntime(
      supportDirectory: Directory('${root.path}/state'),
      cacheDirectory: Directory('${root.path}/cache'),
      importDirectory: Directory('${root.path}/imports'),
      background: background,
      credentialStore: usePlatformStore ? null : credentials,
      sessionRegistry: CameraSessionRegistry([
        factory,
        FlowManualFactory(factory),
      ]),
      connectionRetryDelay: Duration.zero,
      autoReconnectDelay: autoReconnectDelay,
    );
    await runtime.ready;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('qr-flow-');
    credentials = FlowCredentials();
    await openRuntime();
  });
  tearDown(() async {
    await runtime.close();
    await root.delete(recursive: true);
  });

  test(
    'QR credentials survive restart under the negotiated camera ID',
    () async {
      factory.cameraId = 'body-1';
      await runtime.connectFromQr(credential);
      await runtime.close();
      await openRuntime();
      expect(runtime.lastProfile?.id, 'body-1');
      expect(await credentials.readSecret(camera.id), isNull);
      final saved = await runtime.readCameraCredential('body-1');
      expect(saved?.ssid, 'DIRECT-camera');
      expect(saved?.password, 'password');
      expect(saved?.security, 'WPA');
    },
  );

  test(
    'platform credentials round-trip after restart and clear on forget',
    () async {
      const channel = MethodChannel('camport/camera_credentials');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        final arguments = call.arguments as Map;
        final id = arguments['profileId'] as String;
        switch (call.method) {
          case 'saveSecret':
            await credentials.saveSecret(id, arguments['secret'] as String);
          case 'readSecret':
            return credentials.readSecret(id);
          case 'deleteSecret':
            await credentials.deleteSecret(id);
          default:
            throw MissingPluginException();
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await runtime.close();
      await openRuntime(usePlatformStore: true);
      await runtime.connectFromQr(credential);
      await runtime.close();
      await openRuntime(usePlatformStore: true);
      expect(
        (await runtime.readCameraCredential(camera.id))?.ssid,
        credential.ssid,
      );
      await runtime.forgetProfile(camera.id);
      expect(await credentials.readSecret(camera.id), isNull);
      expect(runtime.savedProfiles, isEmpty);
    },
  );

  test(
    'failed credential deletion keeps the camera available for retry',
    () async {
      await runtime.connectFromQr(credential);
      await runtime.disconnect();
      credentials.deleteFailure = StateError('exposed ${credential.password}');
      await expectLater(
        runtime.forgetProfile(camera.id),
        throwsA(
          isA<StateError>().having(
            (failure) => failure.toString(),
            'message',
            isNot(contains(credential.password)),
          ),
        ),
      );
      await runtime.close();
      await openRuntime();
      expect(runtime.lastProfile?.id, camera.id);
      expect(await runtime.readCameraCredential(camera.id), isNotNull);
      credentials.deleteFailure = null;
      await runtime.forgetProfile(camera.id);
      expect(await credentials.readSecret(camera.id), isNull);
      await runtime.close();
      await openRuntime();
      expect(runtime.savedProfiles, isEmpty);
    },
  );

  testWidgets('forget shows a failed deletion and keeps the saved camera', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await runtime.connectFromQr(credential);
      await runtime.disconnect();
    });
    credentials.deleteFailure = StateError('unavailable');
    await tester.pumpWidget(MaterialApp(home: ConnectScreen(runtime: runtime)));
    final forget = find.byTooltip('忘记 Sony ZV-E10');
    await tester.tap(forget);
    await tester.pumpAndSettle();
    await tester.tap(find.text('忘记相机'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      for (
        var i = 0;
        i < 100 && find.textContaining('未能清除').evaluate().isEmpty;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('未能清除'), findsOneWidget);
    expect(find.text('Sony ZV-E10'), findsOneWidget);
  });

  testWidgets('save failure warns in the gallery without exposing QR data', (
    tester,
  ) async {
    GalleryPreferences.resetShared();
    const raw = r'W1:S:7H;P:secret\:one\;two;C:ZV-E10;';
    final scanned = CameraQrDecoder.decode(raw)!;
    credentials.saveFailure = StateError('$raw ${scanned.password}');
    final output = <String>[];
    final previousPrint = debugPrint;
    debugPrint = (message, {wrapWidth}) => output.add('$message');
    try {
      await tester.pumpWidget(
        MaterialApp(
          home: ConnectScreen(runtime: runtime, scanQr: (_) async => scanned),
        ),
      );
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('scan-connect')));
        for (var poll = 0; poll < 100 && !runtime.connected; poll++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        output.add(
          await File('${root.path}/state/runtime.json').readAsString(),
        );
      });
      await tester.pumpAndSettle();
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
      expect(find.textContaining('下次可能需要重新扫码'), findsOneWidget);
      expect(runtime.error, isNull);
      expect(output.join(), isNot(contains(scanned.password)));
      expect(output.join(), isNot(contains(raw)));
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    } finally {
      debugPrint = previousPrint;
    }
  });

  test(
    'cancelling a delayed credential update preserves the prior scan',
    () async {
      await runtime.connectFromQr(credential);
      final started = credentials.saving = Completer<void>();
      final resume = credentials.resumeSave = Completer<void>();
      final cancelled = expectLater(
        runtime.connectFromQr(updated),
        throwsStateError,
      );
      await started.future;
      await runtime.cancelConnection();
      resume.complete();
      await cancelled;
      final saved = await runtime.readCameraCredential(camera.id);
      expect(saved?.password, credential.password);
    },
  );

  test('Wi-Fi errors cannot echo the password or raw QR to callers', () async {
    const raw = 'W1:S:7H;P:test-pass;C:ZV-E10;';
    final scanned = CameraQrDecoder.decode(raw)!;
    final joining = background.joining = Completer<Map<String, Object?>>();
    final attempt = runtime.connectFromQr(scanned);
    await Future<void>.delayed(Duration.zero);
    joining.completeError(PlatformException(code: 'join', message: raw));
    await expectLater(attempt, throwsA(isA<CameraWifiUnavailableException>()));
    expect(runtime.error.toString(), isNot(contains(scanned.password)));
    background.joining = Completer<Map<String, Object?>>()
      ..complete({'connected': false, 'message': raw});
    await expectLater(
      runtime.connectFromQr(scanned),
      throwsA(isA<CameraWifiUnavailableException>()),
    );
    expect(runtime.networkMessage, isNot(contains(scanned.password)));
    expect(runtime.error.toString(), isNot(contains(scanned.password)));
    expect(await credentials.readSecret(camera.id), isNull);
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
      GalleryPreferences.resetShared();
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
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
      expect(find.textContaining('Sony ZV-E10'), findsWidgets);
      expect(runtime.connected, isTrue);
      final calendar = tester
          .widget<CameraCalendarScreen>(find.byType(CameraCalendarScreen))
          .calendar;
      for (var i = 0; i < 200; i++) {
        if (calendar.totalCount == 1 && calendar.hasSnapshot) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      final allFiles = find.text('全部文件');
      final verticalScrollable = find
          .byWidgetPredicate(
            (widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down,
          )
          .first;
      await tester.scrollUntilVisible(
        allFiles,
        300,
        scrollable: verticalScrollable,
      );
      await tester.pumpAndSettle();
      await tester.tap(allFiles);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(GalleryScreen), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('select-jpeg-1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('已选 1 个文件'), findsOneWidget);
      expect(runtime.queue.jobs, isEmpty);

      runtime.didChangeAppLifecycleState(AppLifecycleState.paused);
      factory.failuresBeforeHandshake = 5;
      background.interruptions.add(BackgroundTransferEvent.networkLost);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(runtime.error, isA<CameraWifiUnavailableException>());
      expect(find.textContaining('离线缓存'), findsWidgets);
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
    'resume reconnects a dropped protocol session from the saved credential',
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
      expect(background.joins, 2);
      expect(factory.searches, 2);
    },
  );

  test(
    'reconnecting a saved camera keeps selections that still exist',
    () async {
      final raw = CameraFile(
        id: 'raw-2',
        name: 'DSC_0002.ARW',
        extension: 'ARW',
        format: CameraFileFormat.raw,
        byteLength: 8192,
        capturedAt: DateTime.utc(2026, 12, 1, 8),
        thumbnailKey: 'version-2',
      );
      factory.files = [...factory.files, raw];
      await runtime.connectFromQr(credential);
      final first = runtime.calendarController('camera-1');
      await first.ready;
      expect(first.files.map((file) => file.id), ['jpeg-1', 'raw-2']);
      for (final file in first.files) {
        first.selection.toggleFile(file);
      }
      expect(first.selection.ids, {'jpeg-1', 'raw-2'});

      await runtime.disconnect();
      expect(runtime.connected, isFalse);

      factory.files = [factory.files.first];
      await runtime.connectSaved(runtime.lastProfile!);
      final second = runtime.calendarController('camera-1');
      expect(second, isNot(same(first)));
      expect(second.selection, same(first.selection));
      await second.ready;
      expect(second.files.map((file) => file.id), ['jpeg-1']);
      expect(second.selection.ids, {'jpeg-1'});
    },
  );

  test(
    'connecting a different camera clears the previous camera selection',
    () async {
      await runtime.connectFromQr(credential);
      final first = runtime.calendarController('camera-1');
      await first.ready;
      first.selection.toggleFile(first.files.single);
      expect(first.selection.ids, {'jpeg-1'});

      await runtime.disconnect();
      factory.cameraId = 'camera-2';
      await runtime.connectFromQr(credential);
      final second = runtime.calendarController('camera-2');
      await second.ready;
      expect(second.selection.isEmpty, isTrue);

      await runtime.disconnect();
      factory.cameraId = 'camera-1';
      await runtime.connectFromQr(credential);
      final third = runtime.calendarController('camera-1');
      expect(third, isNot(same(first)));
      expect(third.selection.isEmpty, isTrue);
    },
  );

  testWidgets(
    'failed idle reconnect shows the reason and stops until user retry',
    (tester) async {
      await tester.runAsync(() => runtime.connectFromQr(credential));
      await tester.pumpWidget(
        MaterialApp(home: ConnectScreen(runtime: runtime)),
      );
      factory.failuresBeforeHandshake = 8;
      Future<void> waitForRetries(int retries) async {
        for (var i = 0; i < 400; i++) {
          if (!runtime.autoReconnectInFlight &&
              runtime.autoReconnectRetries == retries) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        expect(runtime.autoReconnectRetries, retries);
      }

      await tester.runAsync(() async {
        background.interruptions.add(BackgroundTransferEvent.networkLost);
        await waitForRetries(1);
      });
      for (var retry = 2; retry <= 3; retry++) {
        await tester.runAsync(() async {
          runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
          await waitForRetries(retry);
        });
      }
      await tester.runAsync(() async {
        runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
        for (var i = 0; i < 400 && !runtime.autoReconnectExhausted; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
      });
      await tester.pumpAndSettle();
      expect(runtime.autoReconnectExhausted, isTrue);
      expect(runtime.connected, isFalse);
      expect(factory.searches, 5);
      expect(factory.failuresBeforeHandshake, 0);
      expect(
        find.textContaining('temporary handshake failure'),
        findsOneWidget,
      );
      expect(find.text('重试连接'), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.text('重试连接'));
        for (var i = 0; i < 400 && !runtime.connected; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
      });
      await tester.pumpAndSettle();
      expect(runtime.connected, isTrue);
      expect(runtime.autoReconnectExhausted, isFalse);
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
    },
  );

  test('a new scan supersedes an in-flight automatic reconnect', () async {
    await runtime.connectFromQr(credential);
    final stale = factory.handshake = Completer<void>();
    background.interruptions.add(BackgroundTransferEvent.networkLost);
    for (var i = 0; i < 200 && !runtime.autoReconnectInFlight; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(runtime.autoReconnectInFlight, isTrue);
    expect(runtime.autoReconnectPending, isTrue);
    factory.handshake = null;
    final result = await runtime.connectFromQr(credential);
    expect(runtime.connected, isTrue);
    expect(result.id, camera.id);
    expect(runtime.autoReconnectPending, isFalse);
    stale.complete();
    for (var i = 0; i < 200 && runtime.connecting; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(runtime.connected, isTrue);
    expect(runtime.profile?.id, camera.id);
    expect(runtime.error, isNull);
  });

  test(
    'returning to the app retries an idle camera after Wi-Fi loss',
    () async {
      await runtime.connectFromQr(credential);
      runtime.didChangeAppLifecycleState(AppLifecycleState.paused);
      background.interruptions.add(BackgroundTransferEvent.networkLost);
      for (var i = 0; i < 100 && runtime.connected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(runtime.connected, isFalse);
      expect(background.joins, 1);
      runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
      for (var i = 0; i < 100 && !runtime.connected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(runtime.connected, isTrue);
      expect(background.joins, 2);
      expect(runtime.profile?.displayName, 'Sony ZV-E10');
    },
  );

  test('finishing a background transfer releases the camera route and reconnects on resume', () async {
    Future<void> waitFor(bool Function() ready, {String? reason}) async {
      for (var i = 0; i < 400 && !ready(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(ready(), isTrue, reason: reason);
    }

    await runtime.connectFromQr(credential);
    await runtime.queue.add(
      cameraId: camera.id,
      files: [factory.files.single],
      destination: runtime.importDirectory,
    );
    final prepared = background.preparing = Completer<Map<String, Object?>>();
    final preparationsBefore = background.preparations;
    final run = runtime.queue.start();
    await waitFor(
      () =>
          background.preparations == preparationsBefore + 1 &&
          runtime.queue.isRunning,
      reason: 'expected the transfer to prepare the camera network',
    );
    runtime.didChangeAppLifecycleState(AppLifecycleState.paused);
    final releasesBefore = background.releases;
    prepared.complete({
      'connected': true,
      'message': '已绑定相机 Wi-Fi',
      'host': '192.168.122.1',
    });
    background.preparing = null;
    await run;
    await waitFor(
      () =>
          !runtime.queue.isRunning &&
          runtime.queue.jobs.single.state == TransferState.completed,
      reason: 'expected the background transfer to finish',
    );
    await waitFor(
      () => !runtime.connected && background.releases > releasesBefore,
      reason: 'expected the finished transfer to release the camera route',
    );
    expect(runtime.autoReconnectPending, isTrue);
    final joinsBefore = background.joins;
    runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await waitFor(
      () => runtime.connected && background.joins == joinsBefore + 1,
      reason: 'expected returning to the app to reconnect the saved camera',
    );
    expect(runtime.profile?.id, camera.id);
  });

  test(
    'the foreground reconnect timer retries until the camera returns',
    () async {
      await runtime.close();
      await openRuntime(autoReconnectDelay: const Duration(milliseconds: 20));
      await runtime.connectFromQr(credential);
      expect(background.joins, 1);
      factory.failuresBeforeHandshake = 2;
      background.interruptions.add(BackgroundTransferEvent.networkLost);
      for (var i = 0; i < 200 && runtime.connected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(runtime.connected, isFalse);
      for (var i = 0; i < 400 && !runtime.connected; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      for (var i = 0; i < 200 && runtime.autoReconnectPending; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(runtime.connected, isTrue);
      expect(runtime.autoReconnectPending, isFalse);
      expect(runtime.autoReconnectRetries, 0);
      expect(factory.searches, 3);
      expect(background.joins, 3);
    },
  );

  test(
    'losing the network during auto reconnect stops with a diagnostic',
    () async {
      await runtime.close();
      await openRuntime(autoReconnectDelay: const Duration(milliseconds: 2));
      await runtime.connectFromQr(credential);
      expect(factory.connects, hasLength(1));

      final output = <String>[];
      final previousPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) => output.add('$message');
      final hold = factory.handshake = Completer<void>();
      try {
        background.interruptions.add(BackgroundTransferEvent.networkLost);
        for (var i = 0; i < 400 && factory.connects.length < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        expect(factory.connects, hasLength(2));
        expect(runtime.autoReconnectInFlight, isTrue);
        for (var attempt = 1; attempt <= 4; attempt++) {
          background.interruptions.add(BackgroundTransferEvent.networkLost);
          if (attempt < 4) {
            for (
              var i = 0;
              i < 400 && factory.connects.length < attempt + 2;
              i++
            ) {
              await Future<void>.delayed(const Duration(milliseconds: 2));
            }
            expect(factory.connects, hasLength(attempt + 2));
            expect(runtime.autoReconnectInFlight, isTrue);
          } else {
            for (var i = 0; i < 400 && !runtime.autoReconnectExhausted; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 2));
            }
            expect(runtime.autoReconnectExhausted, isTrue);
          }
        }
        expect(runtime.autoReconnectRetries, 3);
        expect(runtime.connected, isFalse);

        final events = output
            .map((line) {
              final start = line.indexOf(DiagnosticEvent.prefix);
              if (start < 0) return null;
              return jsonDecode(
                line.substring(start + DiagnosticEvent.prefix.length),
              ) as Map<String, dynamic>;
            })
            .whereType<Map<String, dynamic>>()
            .toList();
        final failed = events
            .where(
              (event) =>
                  event['event'] == DiagnosticEvents.connectionFailed &&
                  (event['fields'] as Map<String, dynamic>?)?['source'] ==
                      'auto_reconnect',
            )
            .toList();
        expect(failed, isNotEmpty);
        expect(failed.last['fields']['retries'], 3);
        expect(failed.last['error']['stage'], 'auto_reconnect');
      } finally {
        debugPrint = previousPrint;
        factory.handshake = null;
        if (!hold.isCompleted) hold.complete();
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    },
  );

  test(
    'WEP credentials stop automatic reconnect before joining Wi-Fi',
    () async {
      await runtime.connectFromQr(credential);
      await credentials.saveSecret(
        camera.id,
        jsonEncode({
          'ssid': credential.ssid,
          'password': credential.password,
          'security': 'WEP',
        }),
      );
      background.interruptions.add(BackgroundTransferEvent.networkLost);
      for (var i = 0; i < 400 && !runtime.autoReconnectExhausted; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(runtime.autoReconnectExhausted, isTrue);
      expect(runtime.connected, isFalse);
      expect(runtime.autoReconnectError, contains('WEP'));
      expect(runtime.autoReconnectRetries, 0);
      expect(background.joins, 1);
      expect(factory.searches, 1);
    },
  );

  test('an unverified manual record retries only its saved address', () async {
    factory.cameraId = 'manual-1';
    factory.verifyIdentity = false;
    final manual = CameraProfile(
      id: 'manual-1',
      displayName: 'Manual camera',
      connectionKind: ConnectionKind.cameraAccessPoint,
      connectionConfiguration: const {'host': '192.168.122.1', 'port': '15740'},
    );
    await runtime.connectProfile(manual);
    expect(runtime.profile?.id, 'manual-1');
    expect(background.preparations, 1);
    background.interruptions.add(BackgroundTransferEvent.networkLost);
    for (
      var i = 0;
      i < 400 &&
          (runtime.connectionEpoch < 3 ||
              !runtime.connected ||
              runtime.autoReconnectPending);
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(runtime.connected, isTrue);
    expect(runtime.autoReconnectPending, isFalse);
    expect(runtime.profile?.id, 'manual-1');
    expect(
      runtime.profile?.connectionConfiguration['identityVerified'],
      'false',
    );
    expect(factory.connects, hasLength(2));
    expect(background.joins, 0);
    expect(factory.searches, 0);
    expect(background.preparations, 2);
  });

  test(
    'saved camera reconnects from its stored credential after restart',
    () async {
      factory.cameraId = 'body-1';
      await runtime.connectFromQr(credential);
      await runtime.close();
      await openRuntime();
      factory.cameraId = 'body-1';
      final saved = runtime.savedProfiles.single;
      expect(saved.id, 'body-1');

      final result = await runtime.connectSaved(saved);

      expect(result.id, 'body-1');
      expect(runtime.connected, isTrue);
      expect(runtime.profile?.id, 'body-1');
      expect(background.joins, 1);
      expect(factory.searches, 1);
    },
  );

  testWidgets(
    'tapping a saved camera rejoins the camera Wi-Fi and opens the gallery',
    (tester) async {
      GalleryPreferences.resetShared();
      final semantics = tester.ensureSemantics();
      await tester.runAsync(() async {
        await runtime.connectFromQr(credential);
        await runtime.disconnect();
      });
      await tester.pumpWidget(
        MaterialApp(home: ConnectScreen(runtime: runtime)),
      );
      expect(find.text('已保存的相机'), findsOneWidget);
      expect(find.text('Sony ZV-E10'), findsOneWidget);
      expect(find.bySemanticsIdentifier('scan-connect'), findsOneWidget);
      expect(
        find.bySemanticsIdentifier('saved-camera-camera-1'),
        findsOneWidget,
      );

      final searchesBefore = factory.searches;
      await tester.runAsync(() async {
        await tester.tap(find.bySemanticsIdentifier('saved-camera-camera-1'));
        for (var i = 0; i < 100 && !runtime.connected; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(runtime.connected, isTrue);
      });
      await tester.pumpAndSettle();

      expect(find.byType(CameraCalendarScreen), findsOneWidget);
      expect(runtime.profile?.id, camera.id);
      expect(factory.searches, searchesBefore + 1);
      semantics.dispose();
    },
  );

  testWidgets('home exposes search, manual, and saved-camera entries', (
    tester,
  ) async {
    GalleryPreferences.resetShared();
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      CameraTransferApp(runtimeFactory: () async => runtime),
    );
    await tester.pumpAndSettle();
    expect(find.text('已连接相机 Wi-Fi？搜索相机'), findsOneWidget);
    expect(find.text('其他连接方式'), findsOneWidget);
    expect(find.bySemanticsIdentifier('scan-qr'), findsOneWidget);
    expect(find.bySemanticsIdentifier('search-connected-wifi'), findsOneWidget);
    expect(find.bySemanticsIdentifier('other-connections'), findsOneWidget);

    await tester.tap(find.bySemanticsIdentifier('other-connections'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('camera-host')), findsOneWidget);
    expect(find.byKey(const Key('camera-port')), findsOneWidget);
    expect(find.bySemanticsIdentifier('manual-search-nearby'), findsOneWidget);
    expect(find.bySemanticsIdentifier('manual-connect'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    await tester.runAsync(() async {
      await runtime.connectFromQr(credential);
      await runtime.disconnect();
    });
    await tester.pumpWidget(
      CameraTransferApp(runtimeFactory: () async => runtime),
    );
    await tester.pumpAndSettle();
    expect(find.text('已保存的相机'), findsOneWidget);
    expect(find.text('Sony ZV-E10'), findsOneWidget);
    expect(find.textContaining('上次连接于今天'), findsOneWidget);
    expect(find.text('浏览本机缓存'), findsOneWidget);
    expect(find.bySemanticsIdentifier('saved-camera-camera-1'), findsOneWidget);
    expect(find.bySemanticsIdentifier('manage-connections'), findsOneWidget);
    await tester.tap(find.bySemanticsIdentifier('manage-connections'));
    await tester.pumpAndSettle();
    expect(find.text('重新连接'), findsOneWidget);
    expect(find.bySemanticsIdentifier('manage-reconnect'), findsOneWidget);
    expect(find.bySemanticsIdentifier('manage-forget'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    await tester.tap(find.bySemanticsIdentifier('saved-camera-camera-1'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(ConnectScreen), findsOneWidget);
    expect(find.textContaining('正在'), findsWidgets);
    for (var i = 0; i < 200 && !runtime.connected; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 2)),
      );
      await tester.pump(const Duration(milliseconds: 2));
    }
    expect(runtime.connected, isTrue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(CameraCalendarScreen), findsOneWidget);
    expect(runtime.profile?.id, camera.id);
    semantics.dispose();
  });

  testWidgets('home shows a subtle installed version at the bottom', (
    tester,
  ) async {
    const channel = MethodChannel('camport/app_info');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'version');
      return '1.2.3';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    GalleryPreferences.resetShared();

    await tester.pumpWidget(
      CameraTransferApp(runtimeFactory: () async => runtime),
    );
    await tester.pumpAndSettle();

    final label = find.byKey(const ValueKey('home-version-label'));
    expect(label, findsOneWidget);
    expect(find.text('v1.2.3'), findsOneWidget);
    expect(tester.getRect(label).bottom, greaterThan(820));
    final style = tester.widget<Text>(label).style;
    expect(style?.fontSize, 10);
    expect(style?.color?.a, lessThan(0.6));
  });

  testWidgets('home version label follows long content when scrolling', (
    tester,
  ) async {
    const channel = MethodChannel('camport/app_info');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => '1.2.3');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 500);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    GalleryPreferences.resetShared();

    await tester.pumpWidget(
      CameraTransferApp(runtimeFactory: () async => runtime),
    );
    await tester.pumpAndSettle();

    final label = find.byKey(const ValueKey('home-version-label'));
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(label, 200, scrollable: scrollable);
    await tester.pumpAndSettle();

    expect(
      tester.state<ScrollableState>(scrollable).position.pixels,
      greaterThan(0),
    );
    expect(label, findsOneWidget);
    final labelRect = tester.getRect(label);
    expect(labelRect.top, greaterThanOrEqualTo(0));
    expect(labelRect.bottom, lessThanOrEqualTo(500));
    expect(
      labelRect.top,
      greaterThanOrEqualTo(tester.getRect(find.text('浏览本机缓存')).bottom),
    );
  });

  testWidgets('home hides the version label when metadata is unavailable', (
    tester,
  ) async {
    const channel = MethodChannel('camport/app_info');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'app_info_unavailable'),
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    GalleryPreferences.resetShared();

    await tester.pumpWidget(
      CameraTransferApp(runtimeFactory: () async => runtime),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('home-version-label')), findsNothing);
    expect(find.text('浏览本机缓存'), findsOneWidget);
  });

  test('saved reconnect rejects a different body of the same model', () async {
    factory.cameraId = 'body-1';
    await runtime.connectFromQr(credential);
    final saved = runtime.savedProfiles.single;
    await runtime.disconnect();
    factory.cameraId = 'body-2';

    await expectLater(
      runtime.connectSaved(saved),
      throwsA(isA<CameraIdentityMismatchException>()),
    );

    expect(runtime.connected, isFalse);
    expect(runtime.error, isA<CameraIdentityMismatchException>());
    expect(runtime.savedProfiles.map((p) => p.id), ['body-1']);
  });

  test('saved reconnect surfaces a stale credential for rescan', () async {
    await runtime.connectFromQr(credential);
    await runtime.disconnect();
    final saved = runtime.savedProfiles.single;
    await credentials.deleteSecret(saved.id);

    await expectLater(
      runtime.connectSaved(saved),
      throwsA(isA<CameraCredentialUnavailableException>()),
    );

    expect(runtime.failedConnectionStage, CameraConnectionStage.joiningWifi);
    expect(runtime.connected, isFalse);
  });

  test(
    'saved reconnect reports a Wi-Fi join failure after a password change',
    () async {
      await runtime.connectFromQr(credential);
      await runtime.disconnect();
      final saved = runtime.savedProfiles.single;
      background.joining = Completer<Map<String, Object?>>()
        ..complete({'connected': false, 'message': '相机 Wi-Fi 密码已更改'});

      await expectLater(
        runtime.connectSaved(saved),
        throwsA(isA<CameraWifiUnavailableException>()),
      );

      expect(runtime.failedConnectionStage, CameraConnectionStage.joiningWifi);
      expect(runtime.connected, isFalse);
    },
  );

  test(
    'cancelling a saved reconnect ignores its late network response',
    () async {
      await runtime.connectFromQr(credential);
      await runtime.disconnect();
      final saved = runtime.savedProfiles.single;
      background.joining = Completer<Map<String, Object?>>();
      final attempt = runtime.connectSaved(saved);
      await Future<void>.delayed(Duration.zero);
      await runtime.cancelConnection();
      final cancelled = expectLater(attempt, throwsStateError);
      background.joining!.complete({
        'connected': true,
        'message': 'late network',
        'host': '192.168.122.1',
      });
      await cancelled;

      expect(runtime.connected, isFalse);
      expect(runtime.profile, isNull);
      expect(runtime.connectionStage, isNull);
    },
  );

  test(
    'a second saved reconnect cannot start while one is in progress',
    () async {
      await runtime.connectFromQr(credential);
      await runtime.disconnect();
      final saved = runtime.savedProfiles.single;
      background.joining = Completer<Map<String, Object?>>();
      final first = runtime.connectSaved(saved);
      await Future<void>.delayed(Duration.zero);

      await expectLater(runtime.connectSaved(saved), throwsStateError);

      background.joining!.complete({
        'connected': true,
        'message': '已连接相机 Wi-Fi',
        'host': '192.168.122.1',
      });
      await first;
      expect(runtime.connected, isTrue);
    },
  );

  bool connectionFinished() =>
      runtime.connected &&
      !runtime.connecting &&
      runtime.connectionStage == null;

  Future<void> waitFor(bool Function() ready, {String? reason}) async {
    for (var i = 0; i < 400 && !ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(ready(), isTrue, reason: reason);
  }

  Future<void> waitForConnectionAndRoute() async {
    await waitFor(connectionFinished, reason: 'expected connection to finish');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  testWidgets(
    'manual errors clear per field and retry uses the corrected address and port',
    (tester) async {
      GalleryPreferences.resetShared();
      await tester.pumpWidget(
        MaterialApp(home: ConnectScreen(runtime: runtime, manualOnOpen: true)),
      );
      await tester.pumpAndSettle();
      final hostField = find.byKey(const Key('camera-host'));
      final portField = find.byKey(const Key('camera-port'));
      final submit = find.byKey(const Key('manual-connect'));

      await tester.enterText(hostField, '8.8.8.8');
      await tester.enterText(portField, '70000');
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await tester.pump();
      expect(find.text('请输入相机的局域网 IPv4 地址'), findsOneWidget);
      expect(find.text('端口需在 1–65535 之间'), findsOneWidget);
      expect(background.preparations, 0);

      await tester.enterText(hostField, '192.168.122.1');
      await tester.pump();
      expect(find.text('请输入相机的局域网 IPv4 地址'), findsNothing);
      expect(find.text('端口需在 1–65535 之间'), findsOneWidget);

      await tester.enterText(portField, '15741');
      await tester.pump();
      expect(find.text('端口需在 1–65535 之间'), findsNothing);

      late Completer<Map<String, Object?>> failing;
      await tester.ensureVisible(submit);
      await tester.runAsync(() async {
        failing = background.preparing = Completer<Map<String, Object?>>();
        await tester.tap(submit);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        failing.complete({'connected': false, 'message': '相机 Wi-Fi 尚未就绪'});
        await waitFor(
          () => !runtime.connecting && runtime.connectionStage == null,
          reason: 'expected the failed manual attempt to settle',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pumpAndSettle();
      expect(find.textContaining('相机 Wi-Fi 尚未就绪'), findsOneWidget);
      expect(find.text('重试连接'), findsOneWidget);
      expect(factory.connects, isEmpty);

      background.preparing = null;
      await tester.runAsync(() async {
        await tester.tap(find.text('重试连接'));
        await waitForConnectionAndRoute();
      });
      await tester.pumpAndSettle();
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
      final target = factory.connects.single;
      expect(target.connectionConfiguration['host'], '192.168.122.1');
      expect(target.connectionConfiguration['port'], '15741');
    },
  );

  testWidgets(
    'manual connection shows waiting-network and camera-info stages',
    (tester) async {
      GalleryPreferences.resetShared();
      late Completer<Map<String, Object?>> preparing;
      await tester.pumpWidget(
        MaterialApp(home: ConnectScreen(runtime: runtime, manualOnOpen: true)),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('camera-host')),
        '192.168.122.1',
      );
      final submit = find.byKey(const Key('manual-connect'));
      await tester.ensureVisible(submit);
      await tester.runAsync(() async {
        preparing = background.preparing = Completer<Map<String, Object?>>();
        await tester.tap(submit);
        await waitFor(() => runtime.connecting);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pump();
      expect(find.text('等待相机网络'), findsOneWidget);
      expect(find.text('读取相机信息'), findsOneWidget);
      expect(find.text('正在连接相机 Wi-Fi'), findsOneWidget);

      late Completer<void> handshake;
      await tester.runAsync(() async {
        handshake = factory.handshake = Completer<void>();
        background.preparing = null;
        preparing.complete({
          'connected': true,
          'message': '已绑定相机 Wi-Fi',
          'host': '192.168.122.1',
        });
        await waitFor(
          () => factory.connects.isNotEmpty,
          reason: 'expected network preparation to reach the handshake',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pump();
      expect(find.text('正在读取相机信息'), findsOneWidget);
      expect(find.text('等待相机网络'), findsOneWidget);

      await tester.runAsync(() async {
        factory.handshake = null;
        handshake.complete();
        await waitForConnectionAndRoute();
      });
      await tester.pumpAndSettle();
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
    },
  );

  testWidgets(
    'QR connection shows Wi-Fi join, discovery, and camera-info stages',
    (tester) async {
      GalleryPreferences.resetShared();
      late Completer<Map<String, Object?>> joining;
      await tester.pumpWidget(
        MaterialApp(
          home: ConnectScreen(
            runtime: runtime,
            scanQr: (_) async => credential,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        joining = background.joining = Completer<Map<String, Object?>>();
        await tester.tap(find.byKey(const Key('scan-connect')));
        await waitFor(() => runtime.joiningWifi);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pump();
      expect(find.text('正在连接相机 Wi-Fi'), findsOneWidget);
      for (final step in ['读取二维码', '连接相机 Wi-Fi', '查找附近的相机', '读取相机信息']) {
        expect(find.text(step), findsOneWidget);
      }

      late Completer<void> discovery;
      await tester.runAsync(() async {
        discovery = factory.discovery = Completer<void>();
        background.joining = null;
        joining.complete({
          'connected': true,
          'message': '已连接相机 Wi-Fi',
          'host': '192.168.122.1',
        });
        await waitFor(
          () => runtime.connectionStage == CameraConnectionStage.searching,
          reason: 'expected discovery stage',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pump();
      expect(find.text('正在发现相机'), findsOneWidget);

      late Completer<void> handshake;
      await tester.runAsync(() async {
        handshake = factory.handshake = Completer<void>();
        factory.discovery = null;
        discovery.complete();
        await waitFor(
          () =>
              runtime.connectionStage == CameraConnectionStage.connecting &&
              runtime.connecting,
          reason: 'expected camera-info stage',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pump();
      expect(find.text('正在读取相机信息'), findsOneWidget);

      await tester.runAsync(() async {
        factory.handshake = null;
        handshake.complete();
        await waitForConnectionAndRoute();
      });
      await tester.pumpAndSettle();
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
    },
  );

  testWidgets('Wi-Fi search shows Wi-Fi, discovery, and camera-info stages', (
    tester,
  ) async {
    GalleryPreferences.resetShared();
    late Completer<Map<String, Object?>> preparing;
    await tester.pumpWidget(MaterialApp(home: ConnectScreen(runtime: runtime)));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      preparing = background.preparing = Completer<Map<String, Object?>>();
      await tester.tap(find.text('已经连接相机 Wi-Fi？  搜索相机'));
      await waitFor(() => runtime.discovering);
      await Future<void>.delayed(const Duration(milliseconds: 5));
    });
    await tester.pump();
    expect(find.text('正在连接相机 Wi-Fi'), findsOneWidget);
    expect(find.text('查找附近的相机'), findsOneWidget);
    expect(find.text('读取相机信息'), findsOneWidget);

    late Completer<void> discovery;
    await tester.runAsync(() async {
      discovery = factory.discovery = Completer<void>();
      background.preparing = null;
      preparing.complete({
        'connected': true,
        'message': '已绑定相机 Wi-Fi',
        'host': '192.168.122.1',
      });
      await waitFor(
        () => factory.searches > 0,
        reason: 'expected discovery to start',
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
    });
    await tester.pump();
    expect(find.text('正在发现相机'), findsOneWidget);

    late Completer<void> handshake;
    await tester.runAsync(() async {
      handshake = factory.handshake = Completer<void>();
      factory.discovery = null;
      discovery.complete();
      await waitFor(
        () => factory.connects.isNotEmpty,
        reason: 'expected discovery to start the handshake',
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
    });
    await tester.pump();
    expect(find.text('正在读取相机信息'), findsOneWidget);

    await tester.runAsync(() async {
      factory.handshake = null;
      handshake.complete();
      await waitForConnectionAndRoute();
    });
    await tester.pumpAndSettle();
    expect(find.byType(CameraCalendarScreen), findsOneWidget);
  });

  testWidgets(
    'cancel during handshake ignores a late success and rescan opens the gallery',
    (tester) async {
      GalleryPreferences.resetShared();
      late Completer<void> handshake;
      factory.handshake = handshake = Completer<void>();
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
        await waitFor(
          () =>
              runtime.connectionStage == CameraConnectionStage.connecting &&
              runtime.connecting,
          reason: 'expected the QR handshake stage',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pump();
      expect(find.text('正在读取相机信息'), findsOneWidget);

      await tester.tap(find.text('取消连接'));
      await tester.pumpAndSettle();
      expect(runtime.connected, isFalse);
      expect(find.byKey(const Key('scan-connect')), findsOneWidget);
      expect(find.text('正在读取相机信息'), findsNothing);

      await tester.runAsync(() async {
        factory.handshake = null;
        handshake.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pumpAndSettle();
      expect(find.byType(CameraCalendarScreen), findsNothing);
      expect(runtime.connected, isFalse);
      expect(runtime.error, isNull);

      await tester.runAsync(() async {
        await tester.tap(find.byKey(const Key('scan-connect')));
        await waitForConnectionAndRoute();
      });
      await tester.pumpAndSettle();
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
      expect(runtime.connected, isTrue);
    },
  );

  testWidgets(
    'Wi-Fi search failure offers retry and rescan, and retry recovers',
    (tester) async {
      GalleryPreferences.resetShared();
      background.preparing = Completer<Map<String, Object?>>()
        ..complete({'connected': false, 'message': '用户未授权相机 Wi-Fi'});
      await tester.pumpWidget(
        MaterialApp(home: ConnectScreen(runtime: runtime)),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('已经连接相机 Wi-Fi？  搜索相机'));
        await waitFor(
          () => !runtime.discovering && runtime.error != null,
          reason: 'expected the Wi-Fi search failure',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pumpAndSettle();
      expect(find.text('无法连接相机 Wi-Fi'), findsOneWidget);
      expect(find.textContaining('用户未授权相机 Wi-Fi'), findsOneWidget);
      expect(find.text('重新搜索'), findsOneWidget);
      expect(find.text('重新扫码'), findsOneWidget);
      expect(find.text('手动输入地址'), findsOneWidget);

      background.preparing = null;
      await tester.runAsync(() async {
        await tester.tap(find.text('重新搜索'));
        await waitForConnectionAndRoute();
      });
      await tester.pumpAndSettle();
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
      expect(runtime.connected, isTrue);
    },
  );

  testWidgets(
    'empty discovery can retry and open the gallery once the camera responds',
    (tester) async {
      GalleryPreferences.resetShared();
      factory.failuresBeforeFound = 1;
      await tester.pumpWidget(
        MaterialApp(home: ConnectScreen(runtime: runtime)),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('已经连接相机 Wi-Fi？  搜索相机'));
        await waitFor(
          () => !runtime.discovering && runtime.error != null,
          reason: 'expected empty discovery to fail',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pumpAndSettle();
      expect(find.text('还没有找到相机'), findsOneWidget);
      expect(find.text('重新搜索'), findsOneWidget);
      expect(find.text('重新扫码'), findsOneWidget);
      expect(find.byType(CameraCalendarScreen), findsNothing);

      await tester.runAsync(() async {
        await tester.tap(find.text('重新搜索'));
        await waitForConnectionAndRoute();
      });
      await tester.pumpAndSettle();
      expect(factory.searches, 2);
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
    },
  );

  testWidgets(
    'saved camera with a changed identity blocks the gallery and offers rescan',
    (tester) async {
      GalleryPreferences.resetShared();
      factory.cameraId = 'body-1';
      await tester.runAsync(() async {
        await runtime.connectFromQr(credential);
        await runtime.disconnect();
      });
      factory.cameraId = 'body-2';
      await tester.pumpWidget(
        MaterialApp(
          home: ConnectScreen(
            runtime: runtime,
            scanQr: (_) async => credential,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('Sony ZV-E10'));
        await waitFor(
          () => !runtime.connecting && runtime.error != null,
          reason: 'expected the identity mismatch to surface',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pumpAndSettle();
      expect(find.text('相机身份不匹配'), findsOneWidget);
      expect(find.text('重新扫码'), findsOneWidget);
      expect(find.byType(CameraCalendarScreen), findsNothing);
      expect(runtime.connected, isFalse);
      expect(runtime.savedProfiles.map((profile) => profile.id), ['body-1']);

      await tester.runAsync(() async {
        await tester.tap(find.text('重新扫码'));
        await waitForConnectionAndRoute();
      });
      await tester.pumpAndSettle();
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
      expect(runtime.profile?.id, 'body-2');
    },
  );

  testWidgets(
    'saved camera with a missing credential shows the Wi-Fi failure and rescan entry',
    (tester) async {
      GalleryPreferences.resetShared();
      await tester.runAsync(() async {
        await runtime.connectFromQr(credential);
        await runtime.disconnect();
        final saved = runtime.savedProfiles.single;
        await credentials.deleteSecret(saved.id);
      });
      await tester.pumpWidget(
        MaterialApp(home: ConnectScreen(runtime: runtime)),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('Sony ZV-E10'));
        await waitFor(
          () => !runtime.connecting && runtime.error != null,
          reason: 'expected the missing credential to surface',
        );
        await Future<void>.delayed(const Duration(milliseconds: 5));
      });
      await tester.pumpAndSettle();
      expect(find.text('无法连接相机 Wi-Fi'), findsOneWidget);
      expect(find.text('重新扫码'), findsOneWidget);
      expect(find.text('手动输入地址'), findsOneWidget);
      expect(find.byType(CameraCalendarScreen), findsNothing);
      expect(runtime.savedProfiles, hasLength(1));
    },
  );

  test(
    'queue restart never resumes when the saved camera identity changes',
    () async {
      await runtime.connectFromQr(credential);
      const jpeg = CameraFile(
        id: 'jpeg-1',
        name: 'DSC_0001.JPG',
        extension: 'JPG',
        format: CameraFileFormat.jpeg,
        byteLength: 4096,
        thumbnailKey: 'version-1',
      );
      await runtime.queue.add(
        cameraId: camera.id,
        files: [jpeg],
        destination: runtime.importDirectory,
      );
      await runtime.close();
      await openRuntime();
      factory.cameraId = 'other-camera';

      await runtime.queue.start();
      for (
        var i = 0;
        i < 500 &&
            (runtime.queue.isRunning ||
                runtime.queue.jobs.single.state == TransferState.queued);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }

      final job = runtime.queue.jobs.single;
      expect(job.state, isNot(TransferState.completed));
      expect(job.lastError, contains('不一致'));
      expect(factory.downloads, 0);
      expect(runtime.connected, isFalse);
      expect(runtime.profile, isNull);
      expect(runtime.savedProfiles.map((profile) => profile.id), [camera.id]);
      expect(await File(job.destinationPath).exists(), isFalse);
    },
  );

  test('overlapping camera routes release only with the last owner', () async {
    await runtime.connectFromQr(credential);
    final releasesBefore = background.releases;

    final first = runtime.acquireCameraRoute();
    await waitFor(
      () => background.routeCalls.contains(true),
      reason: 'expected the camera page to request the process route',
    );
    final callsAfterAcquire = background.routeCalls.length;

    final second = runtime.acquireCameraRoute();
    runtime.releaseCameraRoute(first);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(runtime.connected, isTrue);
    expect(background.releases, releasesBefore);
    expect(background.routeCalls.length, callsAfterAcquire);

    runtime.releaseCameraRoute(second);
    await waitFor(
      () => !runtime.connected && background.releases == releasesBefore + 1,
      reason: 'expected the last page owner to release the camera route',
    );
    expect(runtime.cameraNetworkNotice, isNull);
  });

  test('join and prepare log route evidence without credentials', () async {
    const evidence = {
      'routeMode': 'fallback',
      'originalWifiRetained': false,
      'internetAvailable': false,
      'localOnlyConcurrency': false,
      'fallback': true,
    };
    final response = {
      'connected': true,
      'host': '192.168.122.1',
      'message': credential.ssid,
      'password': credential.password,
      ...evidence,
    };
    background.joining = Completer<Map<String, Object?>>()..complete(response);
    background.preparing = Completer<Map<String, Object?>>()
      ..complete(response);
    final logged = <Map<String, Object?>>[];
    final originalDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message == null || !message.startsWith(DiagnosticEvent.prefix)) {
        return;
      }
      logged.add(
        jsonDecode(message.substring(DiagnosticEvent.prefix.length))
            as Map<String, Object?>,
      );
    };
    try {
      await runtime.connectFromQr(credential);
    } finally {
      debugPrint = originalDebugPrint;
    }
    for (final event in [
      DiagnosticEvents.networkJoined,
      DiagnosticEvents.networkPrepared,
    ]) {
      final record = logged.firstWhere((record) => record['event'] == event);
      expect(record['fields'], {
        'connected': true,
        'host': '192.168.*.*',
        ...evidence,
      });
    }
  });

  test(
    'fallback camera route reports the offline notice until parallel',
    () async {
      await runtime.connectFromQr(credential);
      background.routeResponse = {
        'connected': true,
        'message': '已绑定相机 Wi-Fi',
        'routeMode': 'fallback',
        'originalWifiRetained': false,
        'internetAvailable': false,
        'localOnlyConcurrency': false,
        'fallback': true,
      };
      final token = runtime.acquireCameraRoute();
      await waitFor(
        () => runtime.cameraNetworkNotice == '正在使用相机网络，暂时无法上网',
        reason: 'expected the fallback route to explain offline access',
      );
      expect(background.routeCalls, contains(true));

      background.routeResponse = {
        'connected': true,
        'message': '已绑定相机 Wi-Fi',
        'routeMode': 'parallel',
        'originalWifiRetained': true,
        'internetAvailable': true,
        'localOnlyConcurrency': true,
        'fallback': false,
      };
      runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await waitFor(
        () => runtime.cameraNetworkNotice == null,
        reason: 'expected a parallel route to clear the offline notice',
      );

      background.routeResponse = {
        'connected': true,
        'message': '已绑定相机 Wi-Fi',
        'routeMode': 'fallback',
        'originalWifiRetained': false,
        'internetAvailable': false,
      };
      runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await waitFor(
        () => runtime.cameraNetworkNotice == '正在使用相机网络，暂时无法上网',
        reason: 'expected capability-only fallback to show the offline notice',
      );

      background.routeResponse = {
        'connected': true,
        'message': '已绑定相机 Wi-Fi',
        'routeMode': 'fallback',
        'originalWifiRetained': true,
        'internetAvailable': false,
        'fallback': true,
      };
      runtime.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await waitFor(
        () => runtime.cameraNetworkNotice == '正在使用相机网络，暂时无法上网',
        reason: 'expected fallback without validated internet to stay offline',
      );

      runtime.releaseCameraRoute(token);
      await waitFor(
        () => !runtime.connected,
        reason: 'expected leaving the page to disconnect the idle camera',
      );
    },
  );
}
