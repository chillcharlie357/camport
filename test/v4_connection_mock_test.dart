import 'dart:async';
import 'dart:io';

import 'package:camport/app/app_runtime.dart';
import 'package:camport/app/app_theme.dart';
import 'package:camport/data/adapters/camera_session_factory.dart';
import 'package:camport/data/dev_log.dart';
import 'package:camport/data/local/gallery_preferences.dart';
import 'package:camport/data/protocol/ptp_ip_transport.dart';
import 'package:camport/data/sony/sony_discovery.dart';
import 'package:camport/data/sony/sony_ptp_adapter.dart';
import 'package:camport/data/sony/sony_qr.dart';
import 'package:camport/domain/models/camera_profile.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/ports/camera_credential_store.dart';
import 'package:camport/domain/ports/camera_session.dart';
import 'package:camport/features/connection/connect_screen.dart';
import 'package:camport/features/gallery/camera_calendar_screen.dart';
import 'package:camport/platform/transfer_background.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import '../tool/mock_camera.dart';

const _credential = CameraWifiCredential(
  ssid: 'DIRECT-camera',
  password: 'password',
  security: 'WPA',
);

// The production adapter validates a LAN IPv4. This transport redirects the
// socket to the loopback mock camera while keeping the target port.
class _RedirectTransport extends PtpIpTransport {
  _RedirectTransport({required super.timeout})
    : super(keepAliveInterval: null, maxPacketBytes: 0xffffffff);

  @override
  Future<void> connect({
    required String host,
    required int port,
    required Uint8List guid,
    String friendlyName = 'CamPort',
    DiagnosticContext diagnostic = const DiagnosticContext(),
  }) => super.connect(
    host: '127.0.0.1',
    port: port,
    guid: guid,
    friendlyName: friendlyName,
    diagnostic: diagnostic,
  );
}

class _MockCameraFactory implements CameraSessionFactory {
  Duration timeout = const Duration(seconds: 5);
  final discovered = <CameraProfile>[];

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
  Future<List<CameraProfile>> discover() async => [...discovered];

  @override
  CameraSession create({required Uint8List guid}) => SonyPtpCameraAdapter(
    guid: guid,
    transport: _RedirectTransport(timeout: timeout),
  );
}

class _MemoryCredentials implements CameraCredentialStore {
  final secrets = <String, String>{};

  @override
  Future<void> saveSecret(String profileId, String secret) async {
    secrets[profileId] = secret;
  }

  @override
  Future<String?> readSecret(String profileId) async => secrets[profileId];

  @override
  Future<void> deleteSecret(String profileId) async {
    secrets.remove(profileId);
  }
}

class _MockBackground extends TransferBackground {
  _MockBackground()
    : super(channel: const MethodChannel('test/v4-connection-mock'));

  int joins = 0;
  int preparations = 0;
  int starts = 0;

  @override
  Future<Map<String, Object?>?> setCameraRouteActive(bool active) async => null;

  @override
  Future<Map<String, Object?>> joinCameraWifi({
    required String ssid,
    required String password,
    required String security,
    bool hidden = false,
  }) async {
    joins++;
    return {
      'connected': true,
      'message': '已连接相机 Wi-Fi',
      'host': '192.168.122.1',
    };
  }

  @override
  Future<Map<String, Object?>> prepareNetwork() async {
    preparations++;
    return {
      'connected': true,
      'message': '已绑定相机 Wi-Fi',
      'host': '192.168.122.1',
    };
  }

  @override
  Future<void> releaseNetwork() async {}

  @override
  Future<void> start({required int pendingFiles}) async => starts++;

  @override
  Future<void> update({
    required String filename,
    required int bytes,
    int? total,
  }) async {}

  @override
  Future<void> stop() async {}

  @override
  Future<void> openWifiSettings() async {}
}

CameraProfile _discovered(MockCamera camera) =>
    SonyCameraEndpoint.manual('192.168.122.1', port: camera.port).toProfile();

CameraProfile _manual(MockCamera camera) =>
    SonyCameraEndpoint.manual('192.168.122.1', port: camera.port).toProfile();

Future<void> _waitFor(bool Function() ready, {String? reason}) async {
  for (var i = 0; i < 600 && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(ready(), isTrue, reason: reason);
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() ready, {
  String? reason,
}) async {
  for (var i = 0; i < 400 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  expect(ready(), isTrue, reason: reason);
}

Future<void> _runAndPump(
  WidgetTester tester,
  Future<void> Function() action, {
  String? reason,
}) async {
  var done = false;
  Object? failure;
  StackTrace? trace;
  unawaited(
    action().then(
      (_) => done = true,
      onError: (Object error, StackTrace stack) {
        failure = error;
        trace = stack;
        done = true;
      },
    ),
  );
  await _pumpUntil(tester, () => done, reason: reason);
  if (failure != null) Error.throwWithStackTrace(failure!, trace!);
}

Future<void> _closeRuntime(WidgetTester tester, AppRuntime runtime) async {
  await tester.pumpWidget(const SizedBox());
  await _runAndPump(
    tester,
    runtime.close,
    reason: 'expected the runtime to close inside the widget test zone',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();

  late Directory root;
  late _MockBackground background;
  late _MemoryCredentials credentials;
  late _MockCameraFactory factory;
  late AppRuntime runtime;

  setUp(() async {
    GalleryPreferences.resetShared();
    root = await Directory.systemTemp.createTemp('v4-connection-mock-');
    background = _MockBackground();
    credentials = _MemoryCredentials();
    factory = _MockCameraFactory();
    runtime = AppRuntime(
      supportDirectory: Directory('${root.path}/state'),
      cacheDirectory: Directory('${root.path}/cache'),
      importDirectory: Directory('${root.path}/imports'),
      background: background,
      credentialStore: credentials,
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
    'mock camera connects manually and via QR with verified identity and files',
    () async {
      final camera = await MockCamera.start(count: 3);
      addTearDown(camera.close);
      factory.discovered.add(_discovered(camera));

      final manual = await runtime.connectProfile(_manual(camera));
      expect(manual.model, 'ZV-E10 Mock');
      expect(manual.id, startsWith('sony:'));
      expect(manual.connectionConfiguration['identityVerified'], 'true');
      expect(runtime.connected, isTrue);
      final page = await runtime.galleryAdapter(manual.id).listFiles();
      expect(page.items, hasLength(3));

      await runtime.disconnect();
      expect(runtime.connected, isFalse);
      expect(runtime.savedProfiles.map((p) => p.id), [manual.id]);

      final viaQr = await runtime.connectFromQr(_credential);
      expect(viaQr.id, manual.id);
      expect(runtime.connected, isTrue);
      expect(background.joins, 1);
      expect(await runtime.readCameraCredential(manual.id), isNotNull);
    },
  );

  test('mock camera reports a refused connection', () async {
    final camera = await MockCamera.start(count: 1);
    final deadPort = camera.port;
    await camera.close();

    await expectLater(
      runtime.connectProfile(
        SonyCameraEndpoint.manual('192.168.122.1', port: deadPort).toProfile(),
      ),
      throwsA(isA<SocketException>()),
    );
    expect(runtime.connected, isFalse);
    expect(runtime.savedProfiles, isEmpty);
    expect(runtime.error, isA<SocketException>());
  });

  test('mock camera timeout surfaces as a timeout failure', () async {
    final camera = await MockCamera.start(
      count: 1,
      delay: const Duration(milliseconds: 250),
    );
    addTearDown(camera.close);
    factory.timeout = const Duration(milliseconds: 60);

    await expectLater(
      runtime.connectProfile(_manual(camera)),
      throwsA(isA<TimeoutException>()),
    );
    expect(runtime.connected, isFalse);
    expect(runtime.savedProfiles, isEmpty);
    expect(runtime.error, isA<TimeoutException>());
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });

  test(
    'saved reconnect verifies identity, keeps the record, and rescan recovers',
    () async {
      final first = await MockCamera.start(count: 1);
      addTearDown(first.close);
      final second = await MockCamera.start(
        count: 1,
        model: 'ZV-E10 Mock B',
        serial: 'CAMPORTMOCK02',
      );
      addTearDown(second.close);

      factory.discovered.add(_discovered(first));
      final savedProfile = await runtime.connectFromQr(_credential);
      final saved = runtime.savedProfiles.single;
      await runtime.disconnect();

      factory.discovered
        ..clear()
        ..add(_discovered(second));
      await expectLater(
        runtime.connectSaved(saved),
        throwsA(isA<CameraIdentityMismatchException>()),
      );
      expect(runtime.connected, isFalse);
      expect(runtime.error, isA<CameraIdentityMismatchException>());
      expect(runtime.savedProfiles.map((p) => p.id), [savedProfile.id]);
      expect(await runtime.readCameraCredential(savedProfile.id), isNotNull);

      final recovered = await runtime.connectFromQr(_credential);
      expect(recovered.id, isNot(savedProfile.id));
      expect(recovered.model, 'ZV-E10 Mock B');
      expect(runtime.connected, isTrue);
      expect(runtime.savedProfiles, hasLength(2));
      expect(background.joins, 3);
    },
  );

  testWidgets(
    'disconnect keeps the record and forgetting needs confirmation then clears only that camera',
    (tester) async {
      late MockCamera cameraA;
      late MockCamera cameraB;
      await tester.runAsync(() async {
        cameraA = await MockCamera.start(count: 2);
        cameraB = await MockCamera.start(
          count: 1,
          model: 'ZV-E10 Mock B',
          serial: 'CAMPORTMOCK02',
        );
      });
      addTearDown(cameraA.close);
      addTearDown(cameraB.close);

      late String idA;
      late String idB;
      late String importedPath;
      late Uint8List importedBytes;
      await tester.runAsync(() async {
        factory.discovered.add(_discovered(cameraA));
        idA = (await runtime.connectFromQr(_credential)).id;
        final original = await File(
          'docs/design/sony-transfer/assets/coast.jpg',
        ).readAsBytes();
        final file =
            (await runtime.galleryAdapter(idA).listFiles()).items.first;
        await runtime.importFiles(idA, [file]);
        await _waitFor(
          () =>
              runtime.queue.jobs.isNotEmpty &&
              runtime.queue.jobs.first.state == TransferState.completed &&
              !runtime.queue.isRunning,
          reason: 'expected the original import to finish',
        );
        final job = runtime.queue.jobs.first;
        importedPath = job.destinationPath;
        importedBytes = await File(importedPath).readAsBytes();
        expect(importedBytes, original);

        await expectLater(runtime.forgetProfile(idA), throwsStateError);
        expect(runtime.savedProfiles.map((p) => p.id), [idA]);

        await runtime.disconnect();
        expect(runtime.connected, isFalse);
        expect(runtime.savedProfiles.map((p) => p.id), [idA]);
        expect(await runtime.readCameraCredential(idA), isNotNull);

        factory.discovered
          ..clear()
          ..add(_discovered(cameraB));
        idB = (await runtime.connectFromQr(_credential)).id;
        await runtime.disconnect();
        expect(runtime.savedProfiles, hasLength(2));
        expect(credentials.secrets.keys.toSet(), {idA, idB});
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: ConnectScreen(runtime: runtime, manualOnOpen: true),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('ZV-E10 Mock'), findsOneWidget);
      expect(find.text('ZV-E10 Mock B'), findsOneWidget);

      await tester.tap(find.byTooltip('忘记 ZV-E10 Mock'));
      await tester.pumpAndSettle();
      expect(find.text('忘记这台相机？'), findsOneWidget);
      await tester.tap(find.text('保留'));
      await tester.pumpAndSettle();
      expect(runtime.savedProfiles, hasLength(2));
      expect(credentials.secrets.keys.toSet(), {idA, idB});

      await tester.tap(find.byTooltip('忘记 ZV-E10 Mock'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('忘记相机'));
      await _pumpUntil(
        tester,
        () =>
            runtime.savedProfiles.length == 1 &&
            find.text('ZV-E10 Mock').evaluate().isEmpty,
        reason: 'expected forgot profile to be removed from the list',
      );
      await tester.pumpAndSettle();
      expect(runtime.savedProfiles.map((p) => p.id), [idB]);
      expect(credentials.secrets.keys.toSet(), {idB});
      expect(find.text('ZV-E10 Mock'), findsNothing);
      expect(find.text('ZV-E10 Mock B'), findsOneWidget);
      final retained = await tester.runAsync(
        () => File(importedPath).readAsBytes(),
      );
      expect(retained, importedBytes);
      expect(runtime.queue.jobs.single.state, TransferState.completed);

      await tester.enterText(
        find.byKey(const Key('camera-host')),
        '192.168.122.1',
      );
      await tester.enterText(
        find.byKey(const Key('camera-port')),
        '${cameraA.port}',
      );
      final submit = find.byKey(const Key('manual-connect'));
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await _pumpUntil(
        tester,
        () =>
            runtime.connected &&
            !runtime.connecting &&
            runtime.connectionStage == null,
        reason: 'expected manual re-entry after forgetting',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
      expect(runtime.profile?.id, idA);
      expect(runtime.savedProfiles, hasLength(2));
      await _runAndPump(
        tester,
        runtime.disconnect,
        reason: 'expected the re-entered connection to disconnect',
      );
      await tester.pump();
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _closeRuntime(tester, runtime);
    },
  );

  testWidgets(
    'manual address and port errors are corrected in place and retry uses them',
    (tester) async {
      late MockCamera live;
      late MockCamera dead;
      late int deadPort;
      await tester.runAsync(() async {
        live = await MockCamera.start(count: 1);
        dead = await MockCamera.start(count: 1);
        deadPort = dead.port;
        await dead.close();
      });
      addTearDown(live.close);
      factory.discovered.add(_discovered(live));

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
      await tester.enterText(find.byKey(const Key('camera-port')), '$deadPort');
      final submit = find.byKey(const Key('manual-connect'));
      await tester.ensureVisible(submit);
      await tester.tap(submit);
      await _pumpUntil(
        tester,
        () =>
            !runtime.connecting &&
            runtime.connectionStage == null &&
            runtime.error != null,
        reason: 'expected the refused port to fail',
      );
      await tester.pumpAndSettle();
      expect(find.text('相机连接失败'), findsOneWidget);
      expect(find.text('重试连接'), findsOneWidget);
      expect(runtime.connected, isFalse);

      await tester.enterText(
        find.byKey(const Key('camera-port')),
        '${live.port}',
      );
      await tester.pump();
      await tester.tap(find.text('重试连接'));
      await _pumpUntil(
        tester,
        () =>
            runtime.connected &&
            !runtime.connecting &&
            runtime.connectionStage == null,
        reason: 'expected the corrected port to connect',
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(CameraCalendarScreen), findsOneWidget);
      expect(runtime.profile?.model, 'ZV-E10 Mock');
      expect(background.preparations, 2);
      await _runAndPump(
        tester,
        runtime.disconnect,
        reason: 'expected the corrected connection to disconnect',
      );
      await _closeRuntime(tester, runtime);
    },
  );
}
