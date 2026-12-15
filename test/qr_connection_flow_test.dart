import 'dart:async';
import 'dart:io';

import 'package:camport/app/app_runtime.dart';
import 'package:camport/data/adapters/camera_session_factory.dart';
import 'package:camport/data/local/gallery_preferences.dart';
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
  int joins = 0;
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
  Future<Map<String, Object?>> prepareNetwork() async =>
      preparing?.future ??
      {'connected': true, 'message': '已绑定相机 Wi-Fi', 'host': '192.168.122.1'};

  @override
  Future<void> releaseNetwork() async => releases++;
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
  bool transportLost = false;
  int downloads = 0;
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

class FlowSession
    implements CameraSession, CameraMetadataSource, CameraMetadataIdentity {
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
      id: factory.cameraId,
      displayName: 'Sony ZV-E10',
      model: 'ZV-E10',
      connectionKind: target.connectionKind,
      connectionConfiguration: {
        ...target.connectionConfiguration,
        'identityVerified': 'true',
      },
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
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async => CameraPage(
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

  Future<void> openRuntime({bool usePlatformStore = false}) async {
    background = FlowBackground();
    factory = FlowFactory();
    runtime = AppRuntime(
      supportDirectory: Directory('${root.path}/state'),
      cacheDirectory: Directory('${root.path}/cache'),
      importDirectory: Directory('${root.path}/imports'),
      background: background,
      credentialStore: usePlatformStore ? null : credentials,
      sessionRegistry: CameraSessionRegistry([factory]),
      connectionRetryDelay: Duration.zero,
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
      final allFiles = find.text('全部文件 · 1');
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
      await tester.runAsync(() async {
        await runtime.connectFromQr(credential);
        await runtime.disconnect();
      });
      await tester.pumpWidget(
        MaterialApp(home: ConnectScreen(runtime: runtime)),
      );
      expect(find.text('已保存的相机'), findsOneWidget);
      expect(find.text('Sony ZV-E10'), findsOneWidget);

      final searchesBefore = factory.searches;
      await tester.runAsync(() async {
        await tester.tap(find.text('Sony ZV-E10'));
        for (var i = 0; i < 100 && !runtime.connected; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(runtime.connected, isTrue);
      });
      await tester.pumpAndSettle();

      expect(find.byType(CameraCalendarScreen), findsOneWidget);
      expect(runtime.profile?.id, camera.id);
      expect(factory.searches, searchesBefore + 1);
    },
  );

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
}
