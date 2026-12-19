import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

import '../data/local/gallery_preferences.dart';
import '../data/local/camera_metadata_repository.dart';
import '../data/local/thumbnail_disk_cache.dart';
import '../data/local/shared_storage.dart';
import '../data/adapters/camera_session_factory.dart';
import '../data/sony/sony_qr.dart';
import '../domain/models/camera_capabilities.dart';
import '../domain/models/camera_file.dart';
import '../domain/models/camera_page.dart';
import '../domain/models/camera_profile.dart';
import '../domain/models/transfer_job.dart';
import '../domain/models/transfer_progress.dart';
import '../domain/ports/camera_adapter.dart';
import '../domain/ports/camera_credential_store.dart';
import '../domain/ports/camera_metadata_source.dart';
import '../domain/ports/camera_preview_source.dart';
import '../domain/ports/camera_session.dart';
import '../domain/ports/import_destination.dart';
import '../domain/ports/preview_range_source.dart';
import '../domain/ports/raw_preview_source.dart';
import '../domain/ports/versioned_thumbnail_source.dart';
import '../features/import_queue/transfer_queue.dart';
import '../features/gallery/preview_download_state.dart';
import '../features/gallery/preview_import_result.dart';
import '../features/gallery/camera_calendar_controller.dart';
import '../features/gallery/gallery_selection.dart';
import '../platform/camera_credential_store.dart';
import '../platform/transfer_background.dart';
import '../data/dev_log.dart';

enum CameraConnectionStage { joiningWifi, searching, connecting, ready }

Map<String, Object?> _networkRouteDiagnosticFields(
  Map<String, Object?> network,
) {
  if (network['connected'] != true) return const {};
  final fields = <String, Object?>{};
  final routeMode = network['routeMode'];
  if (const {'fallback', 'parallel', 'other', 'cellular'}.contains(routeMode)) {
    fields['routeMode'] = routeMode;
  }
  for (final key in const [
    'originalWifiRetained',
    'internetAvailable',
    'localOnlyConcurrency',
    'fallback',
  ]) {
    final value = network[key];
    if (value is bool) fields[key] = value;
  }
  return fields;
}

/// One app/engine owner for sessions and work that outlives gallery routes.
class AppRuntime extends ChangeNotifier with WidgetsBindingObserver {
  AppRuntime({
    required this.supportDirectory,
    required this.cacheDirectory,
    required this.importDirectory,
    this.sharedStorageRoot,
    TransferBackground? background,
    CameraSessionRegistry? sessionRegistry,
    CameraCredentialStore? credentialStore,
    SharedStorageBackend? sharedStorageBackend,
    Future<CameraAdapter> Function(TransferJob)? resolveAdapter,
    ImportDestination Function(TransferJob)? resolveDestination,
    this.connectionRetryDelay = const Duration(milliseconds: 600),
    this.autoReconnectDelay = const Duration(minutes: 2),
  }) : sessionRegistry =
           sessionRegistry ??
           CameraSessionRegistry([
             SonyPtpSessionFactory(
               pageSize: () => GalleryPreferences.shared.pageSize,
             ),
           ]),
       background = background ?? TransferBackground(),
       credentialStore =
           credentialStore ?? const MethodChannelCameraCredentialStore(),
       sharedStorageBackend =
           sharedStorageBackend ?? const MethodChannelSharedStorageBackend() {
    metadataStore = FileCameraMetadataStore(
      directory: Directory('${supportDirectory.path}/metadata-v1'),
    );
    cache = ThumbnailDiskCache(
      directory: Directory('${cacheDirectory.path}/thumbnails-v1'),
    );
    queue = TransferQueue(
      directory: Directory('${supportDirectory.path}/queue-v1'),
      resolveAdapter: resolveAdapter ?? _resolveJob,
      resolveDestination: resolveDestination ?? _resolveDestination,
      onStart: _onQueueStart,
      onStop: _onQueueStop,
      onProgress: _progress,
    );
    queue.addListener(_queueChanged);
    _events = this.background.events.listen(_backgroundEvent);
    _routeEvents = this.background.networkRoutes.listen((route) {
      _applyNetworkResponse(route);
      _notify();
    });
    WidgetsBinding.instance.addObserver(this);
    ready = _initialize();
  }

  static Future<AppRuntime> open() async {
    String? sharedStorageRoot;
    try {
      sharedStorageRoot = await const MethodChannelSharedStorageBackend()
          .storageRoot();
    } catch (_) {
      // Non-Android or shared storage unavailable; fall back to private imports.
    }
    final runtime = AppRuntime(
      supportDirectory: await getApplicationSupportDirectory(),
      cacheDirectory: await getApplicationCacheDirectory(),
      importDirectory: Directory(
        '${(await getApplicationDocumentsDirectory()).path}/CamPort Imports',
      ),
      sharedStorageRoot: sharedStorageRoot,
    );
    try {
      await runtime.ready;
      if (runtime._autoResume &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        runtime._launchQueue();
      }
      return runtime;
    } catch (_) {
      await runtime.close();
      rethrow;
    }
  }

  final Directory supportDirectory;
  final Directory cacheDirectory;
  final Directory importDirectory;
  final String? sharedStorageRoot;
  final TransferBackground background;
  final CameraSessionRegistry sessionRegistry;
  final CameraCredentialStore credentialStore;
  final SharedStorageBackend sharedStorageBackend;
  final Duration connectionRetryDelay;
  final Duration autoReconnectDelay;
  late final ThumbnailDiskCache cache;
  late final TransferQueue queue;
  late final CameraMetadataStore metadataStore;
  late final Future<void> ready;
  late final StreamSubscription<BackgroundTransferEvent> _events;
  late final StreamSubscription<Map<String, Object?>> _routeEvents;
  final _profiles = <String, CameraProfile>{};
  final _proxies = <String, _SessionAdapter>{};
  final _calendarControllers = <String, CameraCalendarController>{};
  final _calendarControllerEpochs = <String, int>{};
  final _calendarSelections = <String, GallerySelection>{};
  Uint8List _guid = Uint8List(16);
  CameraSession? _adapter;
  CameraSession? _opening;
  Future<CameraProfile>? _connecting;
  Future<void> _writes = Future.value();
  Future<void> _credentialWrites = Future.value();
  String? _lastProfileId;
  final Map<String, DateTime> _lastConnectedAt = {};
  String? _cameraWifiGateway;
  String? _cameraWifiSsid;
  String? _cameraNetworkNotice;
  bool _cameraRouteHeld = false;
  final Set<Object> _cameraRouteOwners = {};
  Future<void>? _cameraRouteWrites;
  bool _cameraRouteSyncDirty = false;
  bool _cameraRouteResend = false;
  bool? _cameraRouteSentActive;
  int _generation = 0;
  int _discoveryGeneration = 0;
  int _connectionFlowGeneration = 0;
  int connectionEpoch = 0;
  bool _closed = false;
  bool _autoResume = false;
  bool _lifecyclePaused = false;
  Future<void>? _lifecyclePause;
  bool discovering = false;
  bool _joiningWifi = false;
  bool _forgetting = false;
  CameraConnectionStage? connectionStage;
  CameraConnectionStage? failedConnectionStage;
  int connectionAttempt = 1;
  bool _foreground = true;
  Timer? _autoReconnectTimer;
  int _autoReconnectGeneration = 0;
  int _autoReconnectRetries = 0;
  bool _autoReconnectActive = false;
  bool _autoReconnectExhausted = false;
  bool _autoReconnectAttemptInFlight = false;
  CameraProfile? _autoReconnectTarget;
  Object? error;
  String? networkMessage;
  String? credentialWarning;
  List<CameraProfile> endpoints = const [];
  DateTime _lastProgress = DateTime.fromMillisecondsSinceEpoch(0);

  bool get connecting => _connecting != null;
  bool get joiningWifi => _joiningWifi;
  bool get connected => _adapter?.connected == true;
  CameraProfile? get profile => _adapter?.profile;
  CameraProfile? get lastProfile => _profiles[_lastProfileId];
  String? get cameraNetworkNotice => _cameraNetworkNotice;
  bool get autoReconnecting => _autoReconnectActive && !_autoReconnectExhausted;
  bool get autoReconnectPending => _autoReconnectActive;
  bool get autoReconnectExhausted => _autoReconnectExhausted;
  bool get autoReconnectInFlight => _autoReconnectAttemptInFlight;
  int get autoReconnectRetries => _autoReconnectRetries;
  int get autoReconnectMaxRetries => _maxAutoReconnectRetries;
  CameraProfile? get autoReconnectProfile => _autoReconnectTarget;
  String? get autoReconnectError =>
      _autoReconnectExhausted ? (error?.toString() ?? '自动重连失败，请手动重试') : null;
  bool get cameraRouteHeld => _cameraRouteHeld;
  DateTime? lastConnectedAt(String cameraId) => _lastConnectedAt[cameraId];
  List<CameraProfile> get savedProfiles => List.unmodifiable(_profiles.values);
  String? get thumbnailNamespace => _adapter?.cacheNamespace;
  bool get autoResume => _autoResume;
  void _notify() {
    if (!_closed) notifyListeners();
  }

  File get _settings => File('${supportDirectory.path}/runtime.json');

  /// Marks a visible camera page as needing the camera network route.
  /// Overlapping pages each hold a token; the route is released with the last.
  Object acquireCameraRoute() {
    final token = Object();
    _cameraRouteOwners.add(token);
    if (_cameraRouteOwners.length == 1) _requestForegroundRouteSync();
    return token;
  }

  void releaseCameraRoute(Object token) {
    if (!_cameraRouteOwners.remove(token)) return;
    if (_cameraRouteOwners.isEmpty) {
      if (_foreground && connected && !queue.isRunning && !_joiningWifi) {
        unawaited(
          disconnect().catchError((Object error, StackTrace stack) {
            assert(
              devLog(
                () => DiagnosticEvent(
                  event: DiagnosticEvents.networkReleaseFailed,
                  status: DiagnosticStatus.error,
                  level: DiagnosticLogLevel.warning,
                  error: DiagnosticError.from(
                    error,
                    stack,
                    stage: 'release_page_route',
                  ),
                ),
              ),
            );
          }),
        );
      } else {
        _requestForegroundRouteSync();
      }
    }
  }

  bool get _wantsCameraRoute => _cameraRouteOwners.isNotEmpty && _foreground;

  /// Serializes foreground-route updates and coalesces bursts of ownership
  /// changes. The returned future completes after the latest desired state
  /// has been delivered (or the platform reported it unsupported).
  Future<void> _syncForegroundRoute() {
    if (_closed) return Future<void>.value();
    _cameraRouteSyncDirty = true;
    final current = _cameraRouteWrites;
    if (current != null) return current;
    late final Future<void> next;
    next = _drainForegroundRoute().whenComplete(() {
      if (identical(_cameraRouteWrites, next)) _cameraRouteWrites = null;
      if (_cameraRouteSyncDirty && !_closed) {
        unawaited(_syncForegroundRoute().catchError((Object _) {}));
      }
    });
    _cameraRouteWrites = next;
    return next;
  }

  void _requestForegroundRouteSync() {
    if (_closed) return;
    unawaited(_syncForegroundRoute().catchError((Object _) {}));
  }

  Future<void> _drainForegroundRoute() async {
    while (_cameraRouteSyncDirty && !_closed) {
      _cameraRouteSyncDirty = false;
      final desired = _wantsCameraRoute;
      if (_cameraRouteSentActive == desired && !_cameraRouteResend) continue;
      _cameraRouteResend = false;
      final previous = _cameraRouteSentActive;
      _cameraRouteSentActive = desired;
      try {
        final response = await background.setCameraRouteActive(desired);
        if (_closed) return;
        if (response != null) {
          _applyNetworkResponse(response);
          _notify();
        }
      } on UnsupportedError {
        _cameraRouteSentActive = null;
        return;
      } catch (_) {
        _cameraRouteSentActive = previous;
      }
    }
  }

  /// Native `releaseNetwork` clears its page ownership too. If a camera page
  /// is still mounted in the foreground, restore that logical ownership after
  /// the release (without binding a network by itself).
  Future<void> _restoreForegroundRouteAfterNativeRelease() async {
    if (_closed) return;
    final desired = _wantsCameraRoute;
    _cameraRouteSentActive = desired ? null : false;
    if (!desired) return;
    try {
      await _syncForegroundRoute();
    } catch (_) {
      /* The next join or prepare still retries ownership synchronously. */
    }
  }

  void _applyNetworkResponse(Map<String, Object?> network) {
    final message = network['message'];
    if (message is String) networkMessage = message;
    if (network['connected'] != true) {
      _cameraNetworkNotice = null;
      return;
    }
    final fallback = network['fallback'];
    final retained = network['originalWifiRetained'];
    final internet = network['internetAvailable'];
    if (fallback == true) {
      _cameraNetworkNotice = '正在使用相机网络，暂时无法上网';
    } else if (fallback == false) {
      _cameraNetworkNotice = null;
    } else if (retained == false && internet == false) {
      _cameraNetworkNotice = '正在使用相机网络，暂时无法上网';
    } else if (retained == true || internet == true) {
      _cameraNetworkNotice = null;
    }
  }

  void _clearRouteState() {
    _cameraWifiGateway = null;
    _cameraWifiSsid = null;
    _cameraNetworkNotice = null;
    _cameraRouteHeld = false;
  }

  static const _maxAutoReconnectRetries = 3;

  /// Cancels pending timers, in-flight attempts and manual-retry state.
  /// A stale attempt can never publish a session after this call.
  void _cancelAutoReconnect() {
    final wasActive =
        _autoReconnectActive ||
        _autoReconnectExhausted ||
        _autoReconnectAttemptInFlight ||
        _autoReconnectTimer != null;
    ++_autoReconnectGeneration;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _autoReconnectActive = false;
    _autoReconnectExhausted = false;
    _autoReconnectAttemptInFlight = false;
    _autoReconnectRetries = 0;
    _autoReconnectTarget = null;
    if (!wasActive) return;
    ++_generation;
    ++_discoveryGeneration;
    ++_connectionFlowGeneration;
    _connecting = null;
    connectionStage = null;
    discovering = false;
    _joiningWifi = false;
    endpoints = const [];
    final opening = _opening;
    _opening = null;
    if (opening != null) unawaited(opening.close());
  }

  Future<void> _supersedeAutoReconnect() async {
    final wasActive =
        _autoReconnectActive ||
        _autoReconnectExhausted ||
        _autoReconnectAttemptInFlight ||
        _autoReconnectTimer != null;
    _cancelAutoReconnect();
    if (!wasActive || _closed || queue.isRunning) return;
    try {
      await background.releaseNetwork();
    } catch (_) {
      /* Native join cleanup is best-effort; the next prepare revalidates. */
    } finally {
      await _restoreForegroundRouteAfterNativeRelease();
    }
  }

  void _attachSessionLoss(CameraSession session) {
    if (session is! CameraSessionLossListener) return;
    final listener = session as CameraSessionLossListener;
    listener.setSessionLossHandler((loss) {
      if (_closed || !identical(session, _adapter)) return;
      unawaited(
        _handleCameraConnectionLost(
          loss is CameraWifiUnavailableException ||
                  loss is CameraCredentialUnavailableException
              ? loss
              : CameraWifiUnavailableException('相机连接已断开：$loss'),
        ),
      );
    });
  }

  void _detachSessionLoss(CameraSession? session) {
    if (session is CameraSessionLossListener) {
      (session as CameraSessionLossListener).setSessionLossHandler(null);
    }
  }

  CameraProfile? _savedReconnectTarget(CameraSession? active) {
    final id = active?.profile?.id ?? _lastProfileId;
    if (id == null) return active?.profile;
    return _profiles[id] ?? active?.profile;
  }

  void _scheduleAutoReconnectAttempt(int generation) {
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = Timer(autoReconnectDelay, () {
      _autoReconnectTimer = null;
      if (_closed ||
          generation != _autoReconnectGeneration ||
          !_autoReconnectActive ||
          _autoReconnectExhausted) {
        return;
      }
      if (!_foreground || queue.isRunning) return;
      unawaited(_attemptAutoReconnect());
    });
  }

  Future<void> _releaseRouteAfterReconnectStops() async {
    if (queue.isRunning) return;
    _clearRouteState();
    try {
      await background.releaseNetwork();
    } catch (_) {
      /* The route may already have been released when the Wi-Fi dropped. */
    } finally {
      await _restoreForegroundRouteAfterNativeRelease();
    }
    _notify();
  }

  Future<void> _attemptAutoReconnect({bool resetBackoff = false}) async {
    if (_closed || !_foreground || queue.isRunning) return;
    final target = _autoReconnectTarget;
    if (target == null || _autoReconnectAttemptInFlight) return;
    if (resetBackoff) _autoReconnectRetries = 0;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _autoReconnectActive = true;
    _autoReconnectExhausted = false;
    _autoReconnectAttemptInFlight = true;
    final generation = _autoReconnectGeneration;
    _notify();
    var succeeded = false;
    try {
      await _runAutoReconnectAttempt(target, generation);
      if (_closed || generation != _autoReconnectGeneration) return;
      succeeded = true;
    } catch (failure, stack) {
      if (_closed || generation != _autoReconnectGeneration) return;
      _autoReconnectAttemptInFlight = false;
      error = failure;
      if (_isTerminalReconnectFailure(failure) ||
          _autoReconnectRetries >= _maxAutoReconnectRetries) {
        _autoReconnectActive = false;
        _autoReconnectExhausted = true;
        _autoReconnectTimer = null;
        _reportAutoReconnectStopped(failure, stack);
        _notify();
        await _releaseRouteAfterReconnectStops();
        return;
      }
      _autoReconnectRetries++;
      _notify();
      if (_foreground) _scheduleAutoReconnectAttempt(generation);
    } finally {
      if (succeeded && !_closed && generation == _autoReconnectGeneration) {
        _autoReconnectAttemptInFlight = false;
        _autoReconnectActive = false;
        _autoReconnectExhausted = false;
        _autoReconnectTarget = null;
        _autoReconnectRetries = 0;
        error = null;
        _notify();
      }
    }
  }

  bool _isTerminalReconnectFailure(Object failure) =>
      failure is CameraCredentialUnavailableException ||
      failure is CameraIdentityMismatchException ||
      failure is CameraWifiUnsupportedException;

  void _reportAutoReconnectStopped(Object failure, [StackTrace? stack]) {
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.connectionFailed,
          status: DiagnosticStatus.error,
          level: DiagnosticLogLevel.warning,
          fields: {
            'source': 'auto_reconnect',
            'retries': _autoReconnectRetries,
          },
          error: DiagnosticError.from(failure, stack, stage: 'auto_reconnect'),
        ),
      ),
    );
  }

  Future<void> _runAutoReconnectAttempt(
    CameraProfile saved,
    int autoGeneration,
  ) async {
    final previousSession = _adapter;
    if (_verified(saved)) {
      final credential = await readCameraCredential(saved.id);
      if (_closed || autoGeneration != _autoReconnectGeneration) {
        throw StateError('连接已取消');
      }
      if (credential == null) {
        throw const CameraCredentialUnavailableException(
          '已保存的相机凭据不可用，请重新扫码连接。',
        );
      }
      if (credential.security == 'WEP') {
        throw const CameraWifiUnsupportedException(
          'Android 不支持自动加入 WEP 加密的相机 Wi-Fi；请重新扫码或在系统 Wi-Fi 设置中手动连接相机。',
        );
      }
      await _runConnection(
        (flow) => _discoverFromSaved(saved, flow),
        expectedIdentity: saved.id,
      );
    } else {
      // A manual record without a verified identity retries only its saved
      // address; it never joins a Wi-Fi or assumes an unverified identity.
      await _runConnection((_) => saved);
    }
    if (_closed || autoGeneration != _autoReconnectGeneration) {
      final active = _adapter;
      if (active != null && !identical(active, previousSession)) {
        _detachSessionLoss(active);
        _adapter = null;
        connectionEpoch++;
        try {
          await active.close();
        } catch (_) {
          /* The stale session is already being discarded. */
        }
      }
      throw StateError('连接已取消');
    }
  }

  /// Manual retry entry after automatic reconnection stopped or failed.
  Future<void> retryReconnect() async {
    if (_closed || queue.isRunning) return;
    final target =
        _autoReconnectTarget ?? _savedReconnectTarget(_adapter) ?? lastProfile;
    await _supersedeAutoReconnect();
    if (_closed || queue.isRunning) return;
    if (target == null) return;
    _autoReconnectTarget = target;
    _autoReconnectActive = true;
    _autoReconnectExhausted = false;
    _autoReconnectRetries = 0;
    error = null;
    _notify();
    if (_foreground) {
      await _attemptAutoReconnect(resetBackoff: true);
    }
  }

  void _suspendAutoReconnectForBackground() {
    if (!_autoReconnectActive && !_autoReconnectAttemptInFlight) return;
    final inFlight = _autoReconnectAttemptInFlight;
    ++_autoReconnectGeneration;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    if (inFlight) {
      _autoReconnectAttemptInFlight = false;
      ++_generation;
      ++_discoveryGeneration;
      ++_connectionFlowGeneration;
      _connecting = null;
      connectionStage = null;
      discovering = false;
      _joiningWifi = false;
      endpoints = const [];
      final opening = _opening;
      _opening = null;
      if (opening != null) unawaited(opening.close());
      if (!_closed && !queue.isRunning) {
        unawaited(
          background
              .releaseNetwork()
              .catchError((Object _) {
                /* The native join may already have been cancelled. */
              })
              .then((_) => _restoreForegroundRouteAfterNativeRelease()),
        );
      }
    }
    _notify();
  }

  Future<void> _onQueueStart(int pendingFiles) async {
    _cancelAutoReconnect();
    await _prepareTransferNetwork();
    await background.start(pendingFiles: pendingFiles);
  }

  Future<void> _onQueueStop() async {
    try {
      await background.stop();
    } on UnsupportedError {
      // Non-Android targets have no foreground protection service.
    }
    if (_cameraRouteOwners.isEmpty) {
      _cameraNetworkNotice = null;
      _cameraRouteHeld = false;
    }
    if (!_foreground && connected && !queue.isRunning) {
      await _handleCameraConnectionLost(
        const CameraWifiUnavailableException('后台传输已结束，已释放相机网络。'),
      );
    }
    _notify();
  }

  Future<void> _prepareTransferNetwork() async {
    final runnable = queue.jobs.where((job) => job.state.isRunnable);
    if (runnable.isEmpty) return;
    final cameraId = runnable.first.cameraId;
    final saved = _profiles[cameraId];
    if (saved == null) return;
    final host = saved.connectionConfiguration['host'];
    final credential = await readCameraCredential(saved.id);
    if (_closed) return;
    background.configureCameraNetwork(
      expectedHost: host ?? _cameraWifiGateway,
      expectedSsid: credential?.ssid ?? _cameraWifiSsid,
    );
    final Map<String, Object?> network;
    try {
      network = await _prepareCameraNetwork(
        expectedGateway: _cameraWifiGateway,
        expectedHost: host ?? _cameraWifiGateway,
        expectedSsid: credential?.ssid ?? _cameraWifiSsid,
        diagnostic: DiagnosticContext(
          operationId: DiagnosticIds.create('transfer_network'),
        ),
      );
    } on UnsupportedError {
      return;
    }
    if (_closed) return;
    if (network['connected'] != true) {
      throw CameraWifiUnavailableException(
        network['message'] as String? ?? '请先连接相机 Wi-Fi 再继续导入。',
      );
    }
  }

  Future<Map<String, Object?>> _prepareCameraNetwork({
    String? expectedGateway,
    String? expectedHost,
    String? expectedSsid,
    DiagnosticContext diagnostic = const DiagnosticContext(),
  }) async {
    final generation = _generation;
    final stopwatch = Stopwatch()..start();
    background.configureCameraNetwork(
      expectedHost: expectedHost ?? expectedGateway,
      expectedSsid: expectedSsid,
    );
    await _syncForegroundRoute();
    if (_closed || generation != _generation) throw StateError('连接已取消');
    late final Map<String, Object?> network;
    try {
      network = await background.prepareNetwork().timeout(
        const Duration(seconds: 15),
      );
    } on TimeoutException {
      if (_closed || generation != _generation) throw StateError('连接已取消');
      _clearRouteState();
      try {
        await background.releaseNetwork();
      } catch (cleanupError) {
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.networkReleaseFailed,
              level: DiagnosticLogLevel.warning,
              status: DiagnosticStatus.error,
              context: diagnostic,
              error: DiagnosticError.from(
                cleanupError,
                StackTrace.current,
                stage: 'prepare_network_cleanup',
              ),
            ),
          ),
        );
      } finally {
        await _restoreForegroundRouteAfterNativeRelease();
      }
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.networkPrepareFailed,
            status: DiagnosticStatus.timeout,
            level: DiagnosticLogLevel.warning,
            context: diagnostic,
            duration: stopwatch.elapsed,
            fields: {'reason': 'timeout'},
          ),
        ),
      );
      throw const CameraWifiUnavailableException('连接相机 Wi-Fi 超时，请重新扫描相机二维码。');
    }
    if (_closed || generation != _generation) throw StateError('连接已取消');
    _applyNetworkResponse(network);
    if (network['connected'] != true) {
      final failure = CameraWifiUnavailableException(
        networkMessage ?? '相机 Wi-Fi 已断开，请重新扫码连接。',
      );
      _clearRouteState();
      try {
        await background.releaseNetwork();
      } catch (cleanupError) {
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.networkReleaseFailed,
              level: DiagnosticLogLevel.warning,
              status: DiagnosticStatus.error,
              context: diagnostic,
              error: DiagnosticError.from(
                cleanupError,
                StackTrace.current,
                stage: 'prepare_network_cleanup',
              ),
            ),
          ),
        );
      } finally {
        await _restoreForegroundRouteAfterNativeRelease();
      }
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.networkPrepareFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: diagnostic,
            duration: stopwatch.elapsed,
            fields: {'reason': 'disconnected'},
          ),
        ),
      );
      throw failure;
    }
    final actualGateway = network['host'];
    if (expectedGateway != null && actualGateway != expectedGateway) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.networkRouteMismatch,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: diagnostic,
            fields: {
              'expected_host': DiagnosticRedactor.host(expectedGateway),
              'actual_host': actualGateway is String
                  ? DiagnosticRedactor.host(actualGateway)
                  : 'unknown',
            },
          ),
        ),
      );
      _clearRouteState();
      try {
        await background.releaseNetwork();
      } catch (cleanupError) {
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.networkReleaseFailed,
              level: DiagnosticLogLevel.warning,
              status: DiagnosticStatus.error,
              context: diagnostic,
              error: DiagnosticError.from(
                cleanupError,
                StackTrace.current,
                stage: 'route_mismatch_cleanup',
              ),
            ),
          ),
        );
      } finally {
        await _restoreForegroundRouteAfterNativeRelease();
      }
      throw const CameraWifiUnavailableException(
        '手机当前连接的不是相机 Wi-Fi，请重新扫描相机二维码。',
      );
    }
    _cameraWifiGateway = actualGateway is String
        ? actualGateway
        : expectedHost ?? expectedGateway ?? _cameraWifiGateway;
    _cameraWifiSsid = expectedSsid ?? _cameraWifiSsid;
    _cameraRouteHeld = true;
    _requestForegroundRouteSync();
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.networkPrepared,
          context: diagnostic,
          duration: stopwatch.elapsed,
          fields: {
            'connected': network['connected'] == true,
            if (actualGateway is String)
              'host': DiagnosticRedactor.host(actualGateway),
            ..._networkRouteDiagnosticFields(network),
          },
        ),
      ),
    );
    _notify();
    return network;
  }

  /// Releases the process Wi-Fi binding and forgets the transient QR route.
  Future<void> releaseCameraNetwork() async {
    _clearRouteState();
    final stopwatch = Stopwatch()..start();
    try {
      await background.releaseNetwork();
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.networkReleased,
            duration: stopwatch.elapsed,
          ),
        ),
      );
    } catch (error, stack) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.networkReleaseFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            duration: stopwatch.elapsed,
            error: DiagnosticError.from(
              error,
              stack,
              stage: 'release_camera_network',
            ),
          ),
        ),
      );
      rethrow;
    } finally {
      await _restoreForegroundRouteAfterNativeRelease();
    }
  }

  Future<void> _initialize() async {
    await supportDirectory.create(recursive: true);
    await importDirectory.create(recursive: true);
    if (await _settings.exists()) {
      if (await _settings.length() > 1024 * 1024) {
        throw const FormatException('连接记录过大');
      }
      final data =
          jsonDecode(await _settings.readAsString()) as Map<String, dynamic>;
      final rawGuid = base64Decode(data['guid'] as String);
      if (rawGuid.length != 16) throw const FormatException('无效的相机客户端标识');
      _guid = rawGuid;
      _autoResume = data['autoResume'] == true;
      _lastProfileId = data['lastProfileId'] as String?;
      final connectedTimes = data['lastConnectedAt'];
      if (connectedTimes is Map) {
        for (final entry in connectedTimes.entries) {
          final time = DateTime.tryParse('${entry.value}');
          if (time != null) _lastConnectedAt['${entry.key}'] = time.toLocal();
        }
      }
      for (final raw in data['profiles'] as List<dynamic>) {
        final item = raw as Map<String, dynamic>;
        final config = Map<String, String>.from(item['config'] as Map);
        final p = CameraProfile(
          id: item['id'] as String,
          displayName: item['name'] as String,
          model: item['model'] as String?,
          firmware: item['firmware'] as String?,
          connectionKind: ConnectionKind.values.byName(
            item['connectionKind'] as String? ?? 'cameraAccessPoint',
          ),
          connectionConfiguration: config,
        );
        sessionRegistry.validateSavedProfile(p);
        _profiles[p.id] = p;
      }
    } else {
      final random = Random.secure();
      _guid = Uint8List.fromList(List.generate(16, (_) => random.nextInt(256)));
      await _persist();
    }
    await queue.ready;
    // A disposable cache cannot stop a durable import queue from opening.
    try {
      await cache.ready;
    } catch (error, stack) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.thumbnailFailed,
            level: DiagnosticLogLevel.warning,
            status: DiagnosticStatus.error,
            fields: const {'stage': 'disk_init', 'disk_cache': false},
            error: DiagnosticError.from(error, stack, stage: 'disk_init'),
          ),
        ),
      );
    }
  }

  Future<void> _persist() {
    final snapshot = jsonEncode({
      'version': 1,
      'guid': base64Encode(_guid),
      'autoResume': _autoResume,
      'lastProfileId': _lastProfileId,
      'lastConnectedAt': _lastConnectedAt.map(
        (id, time) => MapEntry(id, time.toUtc().toIso8601String()),
      ),
      'profiles': _profiles.values
          .map(
            (p) => {
              'id': p.id,
              'name': p.displayName,
              'model': p.model,
              'firmware': p.firmware,
              'connectionKind': p.connectionKind.name,
              'config': p.connectionConfiguration,
            },
          )
          .toList(),
    });
    final operation = _writes.then((_) async {
      final part = File('${_settings.path}.part');
      await part.writeAsString(snapshot, flush: true);
      await part.rename(_settings.path);
    });
    _writes = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  bool _verified(CameraProfile profile) =>
      profile.connectionConfiguration['identityVerified'] == 'true';

  Future<CameraWifiCredential?> readCameraCredential(String profileId) async {
    await _credentialWrites;
    final profile = _profiles[profileId];
    if (profile == null || !_verified(profile)) return null;
    try {
      final secret = await credentialStore.readSecret(profileId);
      if (secret == null || _profiles[profileId] != profile) return null;
      final data = jsonDecode(secret) as Map<String, dynamic>;
      final credential = CameraWifiCredential(
        ssid: data['ssid'] as String,
        password: data['password'] as String,
        security: data['security'] as String,
      );
      if (credential.ssid.trim().isEmpty ||
          !const {'WPA', 'WEP', 'nopass'}.contains(credential.security) ||
          (!credential.isOpen && credential.password.isEmpty)) {
        return null;
      }
      return credential;
    } catch (_) {
      return null;
    }
  }

  /// Forget a saved endpoint only when no unfinished transfer depends on it.
  Future<void> forgetProfile(String profileId) async {
    if (_autoReconnectTarget?.id == profileId) {
      await _supersedeAutoReconnect();
    }
    if (_forgetting ||
        connectionStage != null ||
        connected && profile?.id == profileId ||
        connecting ||
        queue.jobs.any(
          (job) =>
              job.cameraId == profileId &&
              job.state != TransferState.completed &&
              job.state != TransferState.cancelled,
        )) {
      throw StateError('该相机正在使用或仍有未完成的导入任务，请先完成或取消任务');
    }
    final old = _profiles[profileId];
    if (old == null) return;
    _forgetting = true;
    final previousLast = _lastProfileId;
    final previousConnectedAt = _lastConnectedAt[profileId];
    try {
      await _credentialWrites;
      await credentialStore.deleteSecret(profileId);
      _profiles.remove(profileId);
      if (_lastProfileId == profileId) _lastProfileId = null;
      _lastConnectedAt.remove(profileId);
      _disposeCalendar(profileId);
      await _persist();
    } catch (_) {
      _profiles[profileId] = old;
      _lastProfileId = previousLast;
      if (previousConnectedAt != null) {
        _lastConnectedAt[profileId] = previousConnectedAt;
      }
      throw StateError('未能清除相机记录或 Wi-Fi 凭据，请重试');
    } finally {
      _forgetting = false;
      _notify();
    }
  }

  Future<void> search({
    void Function(CameraConnectionStage stage)? onStage,
  }) async {
    await _supersedeAutoReconnect();
    if (_closed) return;
    await _search(onStage: onStage);
  }

  Future<void> _search({
    void Function(CameraConnectionStage stage)? onStage,
  }) async {
    if (_closed ||
        _joiningWifi ||
        discovering ||
        connecting ||
        queue.isRunning) {
      return;
    }
    final generation = ++_discoveryGeneration;
    final stopwatch = Stopwatch()..start();
    final diagnostic = DiagnosticContext(
      operationId: DiagnosticIds.create('discovery'),
    );
    discovering = true;
    error = null;
    endpoints = const [];
    _notify();
    try {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.discoveryStarted,
            context: diagnostic,
          ),
        ),
      );
      onStage?.call(CameraConnectionStage.joiningWifi);
      final network = await _prepareCameraNetwork(
        expectedGateway: _cameraWifiGateway,
        expectedSsid: _cameraWifiSsid,
        diagnostic: diagnostic,
      );
      if (generation != _discoveryGeneration) return;
      _applyNetworkResponse(network);
      if (network['connected'] != true) {
        throw StateError(networkMessage ?? '请先连接相机 Wi-Fi');
      }
      onStage?.call(CameraConnectionStage.searching);
      final found = await sessionRegistry.discover();
      if (generation != _discoveryGeneration) return;
      endpoints = found;
      if (endpoints.isEmpty) {
        error = StateError('没有发现相机；请确认智能手机连接模式，或手动输入相机 IP');
      }
    } catch (e, stack) {
      if (generation != _discoveryGeneration) return;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.discoveryFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.error,
            context: diagnostic,
            duration: stopwatch.elapsed,
            error: DiagnosticError.from(e, stack, stage: 'discovery'),
          ),
        ),
      );
      error = e;
    } finally {
      if (generation == _discoveryGeneration) {
        discovering = false;
        if (!connected &&
            !queue.isRunning &&
            !connecting &&
            endpoints.isEmpty &&
            _cameraRouteOwners.isEmpty &&
            !_autoReconnectActive &&
            _cameraWifiGateway == null) {
          try {
            assert(
              devLog(
                () => DiagnosticEvent(
                  event: DiagnosticEvents.discoveryNetworkReleased,
                  context: diagnostic,
                ),
              ),
            );
            await background.releaseNetwork();
            _clearRouteState();
          } catch (failure) {
            assert(
              devLog(
                () => DiagnosticEvent(
                  event: DiagnosticEvents.networkReleaseFailed,
                  status: DiagnosticStatus.error,
                  level: DiagnosticLogLevel.warning,
                  context: diagnostic,
                  error: DiagnosticError.from(
                    failure,
                    StackTrace.current,
                    stage: 'discovery_cleanup',
                  ),
                ),
              ),
            );
            if (generation == _discoveryGeneration) error ??= failure;
          } finally {
            if (!_closed) {
              _cameraRouteSentActive = _wantsCameraRoute ? null : false;
              if (_wantsCameraRoute) _requestForegroundRouteSync();
            }
          }
        } else if (!connected && endpoints.isNotEmpty) {
          assert(
            devLog(
              () => DiagnosticEvent(
                event: DiagnosticEvents.discoveryNetworkRetained,
                context: diagnostic,
              ),
            ),
          );
        }
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.discoveryCompleted,
              status: error == null
                  ? DiagnosticStatus.ok
                  : DiagnosticStatus.error,
              level: error == null
                  ? DiagnosticLogLevel.info
                  : DiagnosticLogLevel.warning,
              context: diagnostic,
              duration: stopwatch.elapsed,
              fields: {
                'camera_count': endpoints.length,
                'count': endpoints.length,
                if (error != null) 'reason': 'incomplete',
              },
            ),
          ),
        );
        _notify();
      }
    }
  }

  /// Joins a camera Wi-Fi network from scanned QR credentials. After a
  /// successful join, the caller should invoke [search] to discover and then
  /// handshake with the camera.
  Future<Map<String, Object?>> joinCameraWifi(
    CameraWifiCredential credential,
  ) async {
    await _supersedeAutoReconnect();
    if (_closed) throw StateError('应用会话已关闭');
    return _joinCameraWifi(credential);
  }

  Future<Map<String, Object?>> _joinCameraWifi(
    CameraWifiCredential credential,
  ) async {
    if (_joiningWifi || discovering || connecting || queue.isRunning) {
      throw StateError('正在连接或导入，请先完成当前操作再扫码');
    }
    final generation = ++_generation;
    final diagnostic = DiagnosticContext(
      operationId: DiagnosticIds.create('network'),
    );
    final stopwatch = Stopwatch()..start();
    _joiningWifi = true;
    // A new QR attempt supersedes any route identity from a previous scan.
    _cameraWifiGateway = null;
    _cameraWifiSsid = null;
    _cameraNetworkNotice = null;
    _cameraRouteHeld = false;
    networkMessage = null;
    error = null;
    _notify();
    const failure = CameraWifiUnavailableException('无法连接相机 Wi-Fi，请重新扫码或手动连接。');
    late final Map<String, Object?> result;
    try {
      result = await background.joinCameraWifi(
        ssid: credential.ssid,
        password: credential.password,
        security: credential.security,
      );
      final message = result['message'] as String?;
      if (message != null &&
          (message.contains(RegExp(r'WIFI:|W\d+:')) ||
              credential.password.isNotEmpty &&
                  message.contains(credential.password))) {
        throw failure;
      }
    } catch (error, stack) {
      if (generation == _generation) {
        _clearRouteState();
        try {
          await background.releaseNetwork();
        } catch (cleanupError, cleanupStack) {
          assert(
            devLog(
              () => DiagnosticEvent(
                event: DiagnosticEvents.networkReleaseFailed,
                status: DiagnosticStatus.error,
                level: DiagnosticLogLevel.warning,
                context: diagnostic,
                error: DiagnosticError.from(
                  cleanupError,
                  cleanupStack,
                  stage: 'qr_join_cleanup',
                ),
              ),
            ),
          );
        } finally {
          await _restoreForegroundRouteAfterNativeRelease();
        }
      }
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.networkJoinFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: diagnostic,
            duration: stopwatch.elapsed,
            error: DiagnosticError.from(error, stack, stage: 'join_wifi'),
          ),
        ),
      );
      if (_closed || generation != _generation) throw StateError('连接已取消');
      throw failure;
    } finally {
      if (generation == _generation) {
        _joiningWifi = false;
        _notify();
      }
    }
    if (_closed || generation != _generation) throw StateError('连接已取消');
    final gateway = result['host'];
    _cameraWifiGateway = result['connected'] == true && gateway is String
        ? gateway
        : null;
    if (result['connected'] == true) {
      _cameraWifiSsid = credential.ssid;
      _cameraRouteHeld = true;
    } else {
      _cameraNetworkNotice = null;
      _cameraRouteHeld = false;
    }
    _applyNetworkResponse(result);
    if (result['connected'] == true) {
      _cameraRouteSentActive = false;
      _requestForegroundRouteSync();
    }
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.networkJoined,
          context: diagnostic,
          duration: stopwatch.elapsed,
          fields: {
            'connected': result['connected'] == true,
            if (_cameraWifiGateway case final String host)
              'host': DiagnosticRedactor.host(host),
            ..._networkRouteDiagnosticFields(result),
          },
        ),
      ),
    );
    _notify();
    return result;
  }

  /// Only discovery and handshake are retried; system Wi-Fi approval is not.
  Future<CameraProfile> connectFromQr(CameraWifiCredential credential) async {
    if (_closed || _forgetting) {
      throw StateError('已有连接正在进行，请先取消');
    }
    if (queue.isRunning) throw StateError('正在导入原片，请先完成当前任务');
    await _supersedeAutoReconnect();
    if (_closed ||
        _forgetting ||
        connectionStage != null ||
        connecting ||
        discovering ||
        _joiningWifi) {
      throw StateError('已有连接正在进行，请先取消');
    }
    if (queue.isRunning) throw StateError('正在导入原片，请先完成当前任务');
    credentialWarning = null;
    return _runConnection(
      (flow) => _discoverFromQr(credential, flow),
      credential: credential,
    );
  }

  /// Reconnects a saved camera from its stored Wi-Fi credential without a
  /// QR re-scan. The actual camera identity is verified before the gallery
  /// opens or any saved transfer task resumes.
  Future<CameraProfile> connectSaved(CameraProfile saved) async {
    if (_closed || _forgetting) {
      throw StateError('已有连接正在进行，请先取消');
    }
    if (queue.isRunning) throw StateError('正在导入原片，请先完成当前任务');
    await _supersedeAutoReconnect();
    if (_closed ||
        _forgetting ||
        connectionStage != null ||
        connecting ||
        discovering ||
        _joiningWifi) {
      throw StateError('已有连接正在进行，请先取消');
    }
    if (queue.isRunning) throw StateError('正在导入原片，请先完成当前任务');
    credentialWarning = null;
    if (!_verified(saved)) {
      // A saved manual record without a verified identity keeps its previous
      // direct-connect behaviour; its host was chosen by the user.
      return _runConnection((flow) => saved);
    }
    return _runConnection(
      (flow) => _discoverFromSaved(saved, flow),
      expectedIdentity: saved.id,
    );
  }

  void _checkFlow(int flow) {
    if (_closed || flow != _connectionFlowGeneration) {
      throw StateError('连接已取消');
    }
  }

  void _showStage(int flow, CameraConnectionStage stage, int attempt) {
    _checkFlow(flow);
    connectionAttempt = attempt;
    connectionStage = stage;
    _notify();
    _checkFlow(flow);
  }

  Future<CameraProfile> _discoverFromQr(
    CameraWifiCredential credential,
    int flow,
  ) async {
    _showStage(flow, CameraConnectionStage.joiningWifi, 1);
    final previous = _detachSession();
    if (previous != null) {
      await previous.close();
      _checkFlow(flow);
    }
    final network = await _joinCameraWifi(credential);
    _checkFlow(flow);
    if (network['connected'] != true) {
      throw CameraWifiUnavailableException(
        network['message'] as String? ?? '无法连接相机 Wi-Fi，请重新扫码。',
      );
    }
    for (var attempt = 1; ; attempt++) {
      _showStage(flow, CameraConnectionStage.searching, attempt);
      await _search();
      _checkFlow(flow);
      if (endpoints.length == 1) return endpoints.single;
      if (endpoints.length > 1) throw StateError('发现多台相机，请在连接页面选择相机');
      if (error is CameraWifiUnavailableException || attempt == 3) {
        throw error ?? StateError('没有发现相机');
      }
      await Future<void>.delayed(connectionRetryDelay);
    }
  }

  Future<CameraProfile> _discoverFromSaved(
    CameraProfile saved,
    int flow,
  ) async {
    _showStage(flow, CameraConnectionStage.joiningWifi, 1);
    final credential = await readCameraCredential(saved.id);
    _checkFlow(flow);
    if (credential == null) {
      throw const CameraCredentialUnavailableException('已保存的相机凭据不可用，请重新扫码连接。');
    }
    final previous = _detachSession();
    if (previous != null) {
      await previous.close();
      _checkFlow(flow);
    }
    if (credential.security == 'WEP') {
      throw const CameraWifiUnsupportedException(
        'Android 不支持自动加入 WEP 加密的相机 Wi-Fi；请重新扫码或在系统 Wi-Fi 设置中手动连接相机。',
      );
    }
    final network = await _joinCameraWifi(credential);
    _checkFlow(flow);
    if (network['connected'] != true) {
      if (network['reason'] == 'wepUnsupported') {
        throw const CameraWifiUnsupportedException(
          'Android 不支持自动加入 WEP 加密的相机 Wi-Fi；请重新扫码或在系统 Wi-Fi 设置中手动连接相机。',
        );
      }
      throw CameraWifiUnavailableException(
        network['message'] as String? ?? '无法连接相机 Wi-Fi，请重新扫码。',
      );
    }
    for (var attempt = 1; ; attempt++) {
      _showStage(flow, CameraConnectionStage.searching, attempt);
      await _search();
      _checkFlow(flow);
      if (endpoints.isNotEmpty) {
        return _matchSavedEndpoint(saved);
      }
      if (error is CameraWifiUnavailableException || attempt == 3) {
        throw error ?? StateError('没有发现相机');
      }
      await Future<void>.delayed(connectionRetryDelay);
    }
  }

  CameraProfile _matchSavedEndpoint(CameraProfile saved) {
    final savedUdn = saved.connectionConfiguration['udn']?.toLowerCase();
    final savedHost = saved.connectionConfiguration['host'];
    final savedPort = saved.connectionConfiguration['port'] ?? '15740';
    CameraProfile? hostMatch;
    for (final endpoint in endpoints) {
      final endpointUdn = endpoint.id.toLowerCase();
      final configUdn = endpoint.connectionConfiguration['udn']?.toLowerCase();
      if (savedUdn != null &&
          savedUdn.isNotEmpty &&
          (endpointUdn == savedUdn || configUdn == savedUdn)) {
        return endpoint;
      }
      if (savedHost != null &&
          savedHost.isNotEmpty &&
          endpoint.connectionConfiguration['host'] == savedHost &&
          (endpoint.connectionConfiguration['port'] ?? '15740') == savedPort) {
        hostMatch ??= endpoint;
      }
    }
    if (hostMatch != null) return hostMatch;
    throw const CameraIdentityMismatchException('发现的相机与已保存的相机身份不一致，请重新扫码确认。');
  }

  Future<void> _storeQrCredential(
    CameraWifiCredential credential,
    CameraProfile camera,
    int flow,
  ) async {
    bool current() =>
        !_closed &&
        flow == _connectionFlowGeneration &&
        connected &&
        profile?.id == camera.id;
    if (!current()) return;
    if (!_verified(camera)) {
      credentialWarning = '无法核实相机身份，下次可能需要重新扫码。';
      return;
    }
    try {
      final previous = await credentialStore.readSecret(camera.id);
      if (!current()) return;
      await credentialStore.saveSecret(
        camera.id,
        jsonEncode({
          'ssid': credential.ssid,
          'password': credential.password,
          'security': credential.security,
        }),
      );
      if (!current()) {
        if (previous == null) {
          await credentialStore.deleteSecret(camera.id);
        } else {
          await credentialStore.saveSecret(camera.id, previous);
        }
      }
    } catch (error, stack) {
      if (current()) {
        credentialWarning = '未能保存相机 Wi-Fi 凭据，下次可能需要重新扫码。';
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.credentialSaveFailed,
              status: DiagnosticStatus.error,
              level: DiagnosticLogLevel.warning,
              fields: {'profile_id': camera.id},
              error: DiagnosticError.from(
                error,
                stack,
                stage: 'credential_save',
              ),
            ),
          ),
        );
      }
    }
  }

  // QR and idle reconnect share the same handshake budget and cancellation.
  Future<CameraProfile> _runConnection(
    FutureOr<CameraProfile> Function(int flow) resolveTarget, {
    CameraWifiCredential? credential,
    String? expectedIdentity,
  }) async {
    final flow = ++_connectionFlowGeneration;
    final diagnostic = DiagnosticContext(
      operationId: DiagnosticIds.create('connection'),
    );
    final stopwatch = Stopwatch()..start();
    failedConnectionStage = null;
    try {
      final resolved = resolveTarget(flow);
      if (resolved is CameraProfile) {
        _showStage(flow, CameraConnectionStage.joiningWifi, 1);
      }
      final target = resolved is CameraProfile ? resolved : await resolved;
      for (var attempt = 1; ; attempt++) {
        _showStage(flow, CameraConnectionStage.connecting, attempt);
        final CameraProfile result;
        try {
          result = await _connectProfile(
            target,
            forTransfer: false,
            expectedIdentity: expectedIdentity,
            diagnostic: diagnostic,
            attempt: attempt,
            source: credential != null ? 'qr_scan' : 'saved_camera',
          );
        } on CameraWifiUnavailableException {
          rethrow;
        } on CameraCredentialUnavailableException {
          rethrow;
        } on CameraWifiUnsupportedException {
          rethrow;
        } on CameraStorageUnavailableException {
          // connectProfile has already retried storage initialization.
          rethrow;
        } on CameraIdentityMismatchException {
          rethrow;
        } on UnsupportedError {
          rethrow;
        } catch (_) {
          _checkFlow(flow);
          if (attempt == 2) rethrow;
          await Future<void>.delayed(connectionRetryDelay);
          continue;
        }
        _showStage(flow, CameraConnectionStage.ready, attempt);
        if (credential != null) {
          _credentialWrites = _credentialWrites.then(
            (_) => _storeQrCredential(credential, result, flow),
          );
          await _credentialWrites;
          _checkFlow(flow);
        }
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.connectionReady,
              context: diagnostic,
              duration: stopwatch.elapsed,
              fields: {
                'attempt': attempt,
                'model': result.model ?? result.displayName,
                'source': credential != null ? 'qr_scan' : 'saved_camera',
              },
            ),
          ),
        );
        return result;
      }
    } catch (failure, stack) {
      if (flow == _connectionFlowGeneration) {
        failedConnectionStage = connectionStage;
        error = failure;
      }
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.connectionFailed,
            status: failure is TimeoutException
                ? DiagnosticStatus.timeout
                : failure is StateError && failure.toString().contains('取消')
                ? DiagnosticStatus.cancelled
                : DiagnosticStatus.error,
            level: DiagnosticLogLevel.error,
            context: diagnostic,
            duration: stopwatch.elapsed,
            fields: {'source': credential != null ? 'qr_scan' : 'saved_camera'},
            error: DiagnosticError.from(
              failure,
              stack,
              stage: 'connection_flow',
            ),
          ),
        ),
      );
      rethrow;
    } finally {
      if (flow == _connectionFlowGeneration) {
        connectionStage = null;
        _notify();
      }
    }
  }

  Future<CameraProfile> connectProfile(
    CameraProfile target, {
    String? expectedIdentity,
    DiagnosticContext? diagnostic,
    int attempt = 1,
    String source = 'direct',
    void Function(CameraConnectionStage stage)? onStage,
  }) async {
    await _supersedeAutoReconnect();
    if (_closed) throw StateError('应用会话已关闭');
    return _connectProfile(
      target,
      forTransfer: false,
      expectedIdentity: expectedIdentity,
      diagnostic: diagnostic,
      attempt: attempt,
      source: source,
      onStage: onStage,
    );
  }

  Future<CameraProfile> _connectProfile(
    CameraProfile target, {
    required bool forTransfer,
    String? expectedIdentity,
    DiagnosticContext? diagnostic,
    int attempt = 1,
    String source = 'direct',
    void Function(CameraConnectionStage stage)? onStage,
  }) {
    if (_closed) return Future.error(StateError('应用会话已关闭'));
    if (_forgetting) return Future.error(StateError('正在清除相机记录，请稍后重试'));
    if (queue.isRunning &&
        !forTransfer &&
        !(connected && profile?.id == target.id)) {
      return Future.error(StateError('正在导入原片，请先暂停导入队列再切换相机'));
    }
    final existing = _connecting;
    if (existing != null) {
      return existing.then(
        (_) => _connectProfile(
          target,
          forTransfer: forTransfer,
          expectedIdentity: expectedIdentity,
          diagnostic: diagnostic,
          attempt: attempt,
          source: source,
          onStage: onStage,
        ),
      );
    }
    if (connected && profile?.id == target.id) return Future.value(profile!);
    final context =
        diagnostic ??
        DiagnosticContext(operationId: DiagnosticIds.create('connection'));
    failedConnectionStage = null;
    final host = target.connectionConfiguration['host'] ?? '';
    final port = int.tryParse(
      target.connectionConfiguration['port'] ?? '15740',
    );
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.connectionStarted,
          context: context,
          fields: {
            'attempt': attempt,
            'source': source,
            'reconnect':
                target.connectionConfiguration['identityVerified'] == 'true',
            if (host.isNotEmpty) 'host': DiagnosticRedactor.host(host),
            'port': ?port,
            'model': target.model ?? target.displayName,
          },
        ),
      ),
    );
    var connectTarget = target;
    final cameraGateway = _cameraWifiGateway;
    if (cameraGateway != null &&
        target.connectionConfiguration['host'] == cameraGateway) {
      connectTarget = CameraProfile(
        id: target.id,
        displayName: target.displayName,
        model: target.model,
        firmware: target.firmware,
        connectionKind: target.connectionKind,
        connectionConfiguration: {
          ...target.connectionConfiguration,
          'cameraWifiGateway': cameraGateway,
        },
      );
    }
    final generation = ++_generation;
    final operation =
        _connectWithStorageRetry(
          connectTarget,
          generation,
          forTransfer: forTransfer,
          expectedIdentity: expectedIdentity,
          diagnostic: context,
          onStage: onStage,
        ).catchError((Object failure, StackTrace stack) async {
          assert(
            devLog(
              () => DiagnosticEvent(
                event: DiagnosticEvents.connectionAttemptFailed,
                status: failure is TimeoutException
                    ? DiagnosticStatus.timeout
                    : DiagnosticStatus.error,
                level: DiagnosticLogLevel.error,
                context: context,
                fields: {
                  'attempt': attempt,
                  'model': connectTarget.model ?? connectTarget.displayName,
                },
                error: DiagnosticError.from(
                  failure,
                  stack,
                  stage: 'connect_profile',
                ),
              ),
            ),
          );
          // Keep the explicitly joined camera route while the connection UI
          // offers retry. It is released when that route is left, or when the
          // user starts a fresh QR join.
          Error.throwWithStackTrace(failure, stack);
        });
    _connecting = operation;
    _notify();
    return operation.whenComplete(() {
      if (identical(_connecting, operation)) {
        _connecting = null;
        _notify();
      }
    });
  }

  Future<CameraProfile> _connectWithStorageRetry(
    CameraProfile target,
    int generation, {
    required bool forTransfer,
    String? expectedIdentity,
    required DiagnosticContext diagnostic,
    void Function(CameraConnectionStage stage)? onStage,
  }) async {
    try {
      return await _connect(
        target,
        generation,
        forTransfer: forTransfer,
        expectedIdentity: expectedIdentity,
        diagnostic: diagnostic,
        onStage: onStage,
      );
    } on CameraStorageUnavailableException catch (error, stack) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.connectionStorageRetry,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: diagnostic,
            fields: {'attempt': 2, 'retryable': true},
            error: DiagnosticError.from(
              error,
              stack,
              stage: 'storage_initialization',
              retryable: true,
            ),
          ),
        ),
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      if (_closed || generation != _generation) throw StateError('连接已取消');
      return _connect(
        target,
        generation,
        forTransfer: forTransfer,
        expectedIdentity: expectedIdentity,
        diagnostic: diagnostic,
        onStage: onStage,
      );
    }
  }

  Future<CameraProfile> _connect(
    CameraProfile target,
    int generation, {
    required bool forTransfer,
    String? expectedIdentity,
    required DiagnosticContext diagnostic,
    void Function(CameraConnectionStage stage)? onStage,
  }) async {
    error = null;
    final host = target.connectionConfiguration['host'] ?? 'unknown';
    final port = target.connectionConfiguration['port'] ?? '15740';
    final stopwatch = Stopwatch()..start();
    final configuredGateway =
        target.connectionConfiguration['cameraWifiGateway'];
    final expectedGateway =
        configuredGateway ??
        (_cameraWifiGateway != null &&
                target.connectionConfiguration['host'] == _cameraWifiGateway
            ? _cameraWifiGateway
            : null);
    final configuredHost = target.connectionConfiguration['host'];
    final expectedHost =
        expectedGateway ??
        (configuredHost != null && configuredHost.isNotEmpty
            ? configuredHost
            : null);
    onStage?.call(CameraConnectionStage.joiningWifi);
    final network = await _prepareCameraNetwork(
      expectedGateway: expectedGateway,
      expectedHost: expectedHost,
      expectedSsid: _cameraWifiSsid,
      diagnostic: diagnostic,
    );
    if (_closed || generation != _generation) throw StateError('连接已取消');
    _applyNetworkResponse(network);
    if (network['connected'] != true) {
      throw StateError(networkMessage ?? '请先连接相机 Wi-Fi');
    }
    if (queue.isRunning &&
        !forTransfer &&
        !(connected && profile?.id == target.id)) {
      throw StateError('正在导入原片，请先暂停导入队列再切换相机');
    }
    await _detachSession()?.close();
    if (_closed || generation != _generation) throw StateError('连接已取消');
    onStage?.call(CameraConnectionStage.connecting);
    final adapter = sessionRegistry.create(target, _guid);
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.sessionTransportStarted,
          context: diagnostic,
          fields: {
            'adapter': sessionRegistry.adapterId(target),
            'host': DiagnosticRedactor.host(host),
            'port': int.tryParse(port) ?? 0,
          },
        ),
        verboseOnly: true,
      ),
    );
    _opening = adapter;
    CameraProfile? previousProfile;
    final previousLastId = _lastProfileId;
    final previousConnectedTimes = Map<String, DateTime>.from(_lastConnectedAt);
    try {
      final result = await adapter.connect(target);
      if (sessionRegistry.adapterId(result) !=
          sessionRegistry.adapterId(target)) {
        throw StateError('相机适配器标识发生变化，请重新连接');
      }
      if (expectedIdentity != null && result.id != expectedIdentity) {
        throw const CameraIdentityMismatchException('连接的相机与所选记录不一致，请重新扫码确认。');
      }
      if (_closed || generation != _generation) throw StateError('连接已取消');
      previousProfile = _profiles[result.id];
      _profiles[result.id] = result;
      _lastProfileId = result.id;
      _lastConnectedAt[result.id] = DateTime.now().toLocal();
      try {
        await _persist();
      } catch (_) {
        if (previousProfile == null) {
          _profiles.remove(result.id);
        } else {
          _profiles[result.id] = previousProfile;
        }
        _lastProfileId = previousLastId;
        _lastConnectedAt
          ..clear()
          ..addAll(previousConnectedTimes);
        rethrow;
      }
      if (_closed || generation != _generation) throw StateError('连接已取消');
      _adapter = adapter;
      _attachSessionLoss(adapter);
      _opening = null;
      connectionEpoch++;
      _discardOtherCalendars(result.id);
      onStage?.call(CameraConnectionStage.ready);
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.connectionProfilePersisted,
            context: diagnostic,
            duration: stopwatch.elapsed,
            fields: {
              'profile_id': result.id,
              'model': result.model ?? result.displayName,
            },
          ),
        ),
      );
      _notify();
      return result;
    } catch (e, stack) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.connectionFailed,
            status: e is TimeoutException
                ? DiagnosticStatus.timeout
                : e is StateError && e.toString().contains('取消')
                ? DiagnosticStatus.cancelled
                : DiagnosticStatus.error,
            level: DiagnosticLogLevel.error,
            context: diagnostic,
            duration: stopwatch.elapsed,
            error: DiagnosticError.from(e, stack, stage: 'adapter_connect'),
          ),
        ),
      );
      _detachSessionLoss(adapter);
      await adapter.close();
      if (identical(_adapter, adapter)) _adapter = null;
      if (identical(_opening, adapter)) _opening = null;
      if (generation == _generation) {
        error = e;
        _notify();
      }
      rethrow;
    }
  }

  Future<CameraSession> _ensureCamera(
    String cameraId, {
    bool forTransfer = false,
  }) async {
    if (connected && profile?.id == cameraId) return _adapter!;
    if (!forTransfer &&
        (connectionStage != null ||
            connected ||
            _autoReconnectActive ||
            _autoReconnectExhausted)) {
      throw StateError('相机会话已变化，请重新连接');
    }
    final saved = _profiles[cameraId];
    if (saved == null) throw StateError('找不到此相机的连接记录，请重新连接并选择文件');
    await _connectProfile(
      saved,
      forTransfer: forTransfer,
      expectedIdentity: cameraId,
    );
    if (profile?.id != cameraId) throw StateError('相机身份已变化，未开始原片传输');
    return _adapter!;
  }

  Future<CameraAdapter> _resolveJob(TransferJob job) async {
    final adapter = await _ensureCamera(job.cameraId, forTransfer: true);
    adapter.expectFile(
      job.cameraFileId,
      sourceVersion: job.sourceVersion,
      byteLength: job.totalBytes,
    );
    return adapter;
  }

  CameraAdapter galleryAdapter(String cameraId) =>
      _proxies.putIfAbsent(cameraId, () => _SessionAdapter(this, cameraId));

  CameraCalendarController calendarController(String cameraId) {
    final epoch = connectionEpoch;
    final existing = _calendarControllers[cameraId];
    if (existing != null && _calendarControllerEpochs[cameraId] == epoch) {
      return existing;
    }
    existing?.dispose();
    final selection = _calendarSelections.putIfAbsent(
      cameraId,
      GallerySelection.new,
    );
    final controller = CameraCalendarController(
      adapter: galleryAdapter(cameraId),
      cameraId: cameraId,
      store: metadataStore,
      selection: selection,
      isConnected: () => connected && profile?.id == cameraId,
    );
    _calendarControllers[cameraId] = controller;
    _calendarControllerEpochs[cameraId] = epoch;
    return controller;
  }

  void _disposeCalendarControllers() {
    for (final controller in _calendarControllers.values) {
      controller.dispose();
    }
    _calendarControllers.clear();
    _calendarControllerEpochs.clear();
    for (final selection in _calendarSelections.values) {
      selection.dispose();
    }
    _calendarSelections.clear();
  }

  void _disposeCalendar(String cameraId) {
    _calendarControllers.remove(cameraId)?.dispose();
    _calendarControllerEpochs.remove(cameraId);
    _calendarSelections.remove(cameraId)?.dispose();
  }

  void _discardOtherCalendars(String keepCameraId) {
    final others = _calendarSelections.keys
        .where((cameraId) => cameraId != keepCameraId)
        .toList();
    for (final cameraId in others) {
      _disposeCalendar(cameraId);
    }
  }

  SharedStorageImportDestination _resolveDestination(TransferJob job) {
    final root = sharedStorageRoot;
    if (root == null) {
      throw StateError('共享存储不可用，无法访问保存目标：${job.targetKind}');
    }
    return SharedStorageImportDestination(
      kind: job.targetKind,
      storageRoot: root,
      backend: sharedStorageBackend,
    );
  }

  ImportDestination _defaultImportDestination() {
    final root = sharedStorageRoot;
    if (root == null) return PrivateImportDestination(importDirectory);
    return SharedStorageImportDestination(
      kind: SharedStorageImportDestination.pictures,
      storageRoot: root,
      backend: sharedStorageBackend,
    );
  }

  /// Destination for a chosen kind ('pictures' or 'downloads'). Falls back to
  /// the private import directory when shared storage is unavailable.
  ImportDestination importDestination(String kind) {
    final root = sharedStorageRoot;
    if (root == null) return PrivateImportDestination(importDirectory);
    return SharedStorageImportDestination(
      kind: kind,
      storageRoot: root,
      backend: sharedStorageBackend,
    );
  }

  bool get hasSharedStorage => sharedStorageRoot != null;

  Future<Uint8List> readLocalPhoto(TransferJob job) async {
    if (job.state != TransferState.completed || !_isViewable(job.fileName)) {
      throw StateError('没有可查看的本机照片');
    }
    if (job.isSharedStorage) {
      final destination = _resolveDestination(job);
      final check = await destination.verifyPublication(job);
      if (check.status != PublicationStatus.matched) {
        throw FileSystemException(
          check.reason ?? '无法核实本机照片（${check.status.name}）',
        );
      }
      final uri = check.mediaStoreUri ?? job.mediaStoreUri;
      if (uri != null) {
        final bytes = await sharedStorageBackend.readPhoto(uri, job.totalBytes);
        _verifyLocalBytes(job, bytes);
        return bytes;
      }
    }
    final file = File(job.destinationPath);
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != job.totalBytes) {
      throw const FileSystemException('本机文件已移动或不可访问');
    }
    final bytes = await file.readAsBytes();
    _verifyLocalBytes(job, bytes);
    return bytes;
  }

  static void _verifyLocalBytes(TransferJob job, Uint8List bytes) {
    if (bytes.length != job.totalBytes) {
      throw const FileSystemException('本机文件大小与导入时不符');
    }
    final checksum = job.checksum;
    if (checksum != null && sha256.convert(bytes).toString() != checksum) {
      throw const FileSystemException('本机文件内容与导入时不一致');
    }
  }

  /// Reads a completed preview import by its durable destination path. Shared
  /// storage targets resolve the persisted MediaStore URI through the queue's
  /// own verification path instead of assuming the raw path is readable.
  Future<Uint8List> readSavedPhoto(String destinationPath) async {
    final job = queue.jobs.firstWhere(
      (job) => job.destinationPath == destinationPath,
      orElse: () => throw StateError('没有可查看的本机照片'),
    );
    return readLocalPhoto(job);
  }

  static bool _isViewable(String name) =>
      SharedStorageImportDestination.isImageName(name);

  static bool _isTerminal(TransferState state) =>
      state == TransferState.completed ||
      state == TransferState.failed ||
      state == TransferState.cancelled ||
      state == TransferState.interrupted;

  TransferJob? _jobById(String id) {
    for (final job in queue.jobs) {
      if (job.id == id) return job;
    }
    return null;
  }

  Future<TransferJob> _awaitJob(String id) {
    final completer = Completer<TransferJob>();
    void listener() {
      final job = _jobById(id);
      if (job != null && _isTerminal(job.state) && !completer.isCompleted) {
        completer.complete(job);
      }
    }

    queue.addListener(listener);
    listener();
    return completer.future.whenComplete(() => queue.removeListener(listener));
  }

  Future<void> importFiles(
    String cameraId,
    List<CameraFile> files, {
    ImportDestination? target,
  }) async {
    if (files.isEmpty) return;
    final resolved = target ?? _defaultImportDestination();
    for (final (batchFiles, batchTarget) in _importBatches(resolved, files)) {
      await queue.add(
        cameraId: cameraId,
        thumbnailNamespace: profile?.id == cameraId ? thumbnailNamespace : null,
        files: batchFiles,
        target: batchTarget,
      );
    }
    try {
      await resumeTransfers();
    } catch (failure) {
      // The queue entry is already durable. Keep it visible for a manual
      // retry instead of telling the caller that the import was not queued.
      error = failure;
      _notify();
    }
  }

  /// Imports the given files (viewable JPEG/PNG first) and resolves once the
  /// first viewable original reaches a terminal state. The remaining members
  /// stay in the queue and are reported as still queued.
  Future<PreviewImportResult> importForPreview(
    String cameraId,
    List<CameraFile> files, {
    ImportDestination? target,
  }) async {
    if (files.isEmpty) return PreviewImportResult.empty;
    final resolved = target ?? _defaultImportDestination();
    final requested = <({CameraFile file, TransferJob job})>[];
    final seenFileIds = <String>{};
    for (final (batchFiles, batchTarget) in _importBatches(resolved, files)) {
      final result = await queue.addOrReuse(
        cameraId: cameraId,
        thumbnailNamespace: profile?.id == cameraId ? thumbnailNamespace : null,
        files: batchFiles,
        target: batchTarget,
      );
      for (final file in batchFiles) {
        final job = result.byFileId[file.id];
        if (job != null && seenFileIds.add(file.id)) {
          requested.add((file: file, job: job));
        }
      }
    }
    if (requested.isEmpty) return PreviewImportResult.empty;
    final allCompleted = requested.every((item) {
      final job = _jobById(item.job.id) ?? item.job;
      return job.state == TransferState.completed;
    });
    if (!allCompleted) {
      try {
        await resumeTransfers();
      } catch (failure) {
        error = failure;
        _notify();
      }
    }
    for (final item in requested) {
      if (_isViewable(item.job.fileName)) {
        final current = _jobById(item.job.id) ?? item.job;
        if (current.state != TransferState.completed) {
          await _awaitJob(current.id);
        }
        return _previewResult(requested);
      }
    }
    // No viewable member; resolve once the first transfer settles.
    final first = _jobById(requested.first.job.id) ?? requested.first.job;
    if (first.state != TransferState.completed) {
      await _awaitJob(first.id);
    }
    return _previewResult(requested);
  }

  PreviewImportResult _previewResult(
    List<({CameraFile file, TransferJob job})> requested,
  ) {
    final completed = <String, String>{};
    final queued = <String>[];
    final failed = <String, String>{};
    final unverified = <String>{};
    for (final item in requested) {
      final job = _jobById(item.job.id) ?? item.job;
      if (isVerifiedPublishedJob(job)) {
        completed[item.file.id] = job.destinationPath;
        continue;
      }
      if (job.state.isInFlight || job.state == TransferState.interrupted) {
        queued.add(item.file.id);
        continue;
      }
      if (job.state == TransferState.completed) {
        if (job.isSharedStorage) {
          unverified.add(item.file.id);
          failed[item.file.id] = job.lastError ?? '暂时无法核实共享存储中的原片';
        } else {
          failed[item.file.id] = job.lastError ?? '尚未确认发布成功，未标记为已保存';
        }
        continue;
      }
      failed[item.file.id] = job.lastError ?? '导入失败';
    }
    return PreviewImportResult(
      completed: Map.unmodifiable(completed),
      queued: List.unmodifiable(queued),
      failed: Map.unmodifiable(failed),
      unverified: Set.unmodifiable(unverified),
    );
  }

  /// Retries or re-verifies one preview download without resubmitting the
  /// whole RAW/JPEG group. A shared job in `completed` state is reconciled
  /// locally (no retransmission) so an unverified publication never becomes
  /// "saved" until the target confirms its publication and content.
  Future<PreviewImportResult> retryPreviewDownload(
    String cameraId,
    CameraFile file,
    TransferJob job,
  ) async {
    if (!jobMatchesPreviewFile(job, cameraId: cameraId, file: file)) {
      return PreviewImportResult(
        completed: const {},
        queued: const [],
        failed: {file.id: '下载任务与当前文件不匹配'},
        unverified: const {},
      );
    }
    var current = _jobById(job.id);
    if (current == null) return importForPreview(cameraId, [file]);
    if (isVerifiedPublishedJob(current)) {
      return _previewResult([(file: file, job: current)]);
    }
    if (current.state == TransferState.completed) {
      if (current.isSharedStorage) {
        await queue.reverify(current.id);
      }
      return _previewResult([(file: file, job: current)]);
    }
    Future<void>? pending;
    if (current.state == TransferState.failed ||
        current.state == TransferState.cancelled) {
      try {
        await _prepareJobRun();
        pending = queue.retryJob(current.id).catchError((Object failure) {
          error = failure;
          _notify();
        });
      } catch (failure) {
        error = failure;
        _notify();
      }
    } else if (current.state == TransferState.queued ||
        current.state == TransferState.interrupted) {
      try {
        await _prepareJobRun();
        pending = queue.resumeJob(current.id).catchError((Object failure) {
          error = failure;
          _notify();
        });
      } catch (failure) {
        error = failure;
        _notify();
      }
    }
    current = _jobById(current.id) ?? current;
    if (pending != null) {
      await pending;
    } else if (!_isTerminal(current.state)) {
      await _awaitJob(current.id);
    }
    current = _jobById(current.id) ?? current;
    return _previewResult([(file: file, job: current)]);
  }

  /// Android MediaStore forbids non-image files (RAW, MP4, …) in the
  /// Pictures/ primary directory, so a Pictures target splits into one batch
  /// for gallery-visible images and one for everything else in Downloads.
  List<(List<CameraFile>, ImportDestination)> _importBatches(
    ImportDestination target,
    List<CameraFile> files,
  ) {
    final viewable = <CameraFile>[];
    final others = <CameraFile>[];
    for (final file in files) {
      (_isViewable(file.name) ? viewable : others).add(file);
    }
    if (target is! SharedStorageImportDestination ||
        target.kind != SharedStorageImportDestination.pictures) {
      return [
        ([...viewable, ...others], target),
      ];
    }
    return [
      if (viewable.isNotEmpty) (viewable, target),
      if (others.isNotEmpty) (others, _downloadsImportDestination()),
    ];
  }

  ImportDestination _downloadsImportDestination() {
    final root = sharedStorageRoot;
    if (root == null) return PrivateImportDestination(importDirectory);
    return SharedStorageImportDestination(
      kind: SharedStorageImportDestination.downloads,
      storageRoot: root,
      backend: sharedStorageBackend,
    );
  }

  Future<void> resumeTransfers() async {
    _autoResume = true;
    _lifecyclePaused = false;
    error = null;
    _notify();
    try {
      await _persist();
    } catch (failure) {
      error = failure;
      _notify();
      rethrow;
    }
    _launchQueue();
  }

  Future<void> _prepareJobRun() async {
    _autoResume = true;
    _lifecyclePaused = false;
    error = null;
    _notify();
    try {
      await _persist();
    } catch (failure) {
      error = failure;
      _notify();
      rethrow;
    }
  }

  /// Resumes one queued or interrupted job without starting unrelated jobs.
  Future<void> resumeJob(String jobId) async {
    await _prepareJobRun();
    if (_closed) return;
    unawaited(
      queue.resumeJob(jobId).catchError((Object e) {
        error = e;
        _notify();
      }),
    );
  }

  /// Retries one failed or cancelled job without restarting the whole queue.
  Future<void> retryJob(String jobId) async {
    await _prepareJobRun();
    if (_closed) return;
    unawaited(
      queue.retryJob(jobId).catchError((Object e) {
        error = e;
        _notify();
      }),
    );
  }

  /// Pauses one job while preserving the state of every other queue entry.
  Future<void> pauseJob(String jobId) async {
    await queue.pauseJob(jobId);
  }

  void _launchQueue() {
    if (_closed) return;
    unawaited(
      queue.start().catchError((Object e) {
        error = e;
        _notify();
      }),
    );
  }

  Future<void> pauseTransfers() async {
    _cancelAutoReconnect();
    _autoResume = false;
    _lifecyclePaused = false;
    await _persist();
    ++_generation;
    await _opening?.close();
    _opening = null;
    await queue.pause();
    _notify();
  }

  Future<void> _progress(TransferJob job) async {
    final now = DateTime.now();
    if (now.difference(_lastProgress).inMilliseconds < 500 &&
        job.bytesTransferred != job.totalBytes) {
      return;
    }
    _lastProgress = now;
    await background.update(
      filename: job.fileName,
      bytes: job.bytesTransferred,
      total: job.totalBytes,
    );
  }

  void _queueChanged() {
    _notify();
  }

  void _backgroundEvent(BackgroundTransferEvent event) {
    if (_closed) return;
    if (event == BackgroundTransferEvent.networkLost) {
      unawaited(_handleCameraNetworkLost());
      return;
    }
    if (event == BackgroundTransferEvent.resumeRequested) {
      if (_autoResume && _lifecyclePaused) {
        unawaited(_resumeAfterLifecyclePause());
      }
      return;
    }
    if (event == BackgroundTransferEvent.pauseRequested) {
      unawaited(
        pauseTransfers().catchError((Object e) {
          error = e;
          _notify();
        }),
      );
    } else if (queue.isRunning) {
      _lifecyclePaused = _autoResume;
      _lifecyclePause ??=
          (() async {
            ++_generation;
            await _opening?.close();
            _opening = null;
            await queue.pause();
          })().catchError((Object e) {
            error = e;
            _notify();
          });
    }
  }

  Future<void> _handleCameraNetworkLost() async {
    await _handleCameraConnectionLost(
      const CameraWifiUnavailableException('相机 Wi-Fi 已断开，请重新连接相机。'),
    );
  }

  Future<void> _closeSessionQuietly(
    CameraSession? session,
    String stage,
  ) async {
    if (session == null) return;
    try {
      await session.close();
    } catch (failure, stack) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.sessionCloseFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            error: DiagnosticError.from(failure, stack, stage: stage),
          ),
        ),
      );
    }
  }

  Future<void> _handleCameraConnectionLost(Object cause) async {
    if (_closed) return;
    final active = _adapter;
    final opening = _opening;
    final hadConnecting = _connecting != null;
    if (active == null && opening == null && !hadConnecting) return;

    final activeWasConnected = active != null;
    final autoAttemptLost =
        !activeWasConnected && _autoReconnectAttemptInFlight;
    final previousAutoTarget = _autoReconnectTarget;
    final previousRetries = _autoReconnectRetries;
    final target = !queue.isRunning
        ? (activeWasConnected
              ? _savedReconnectTarget(active)
              : (autoAttemptLost ? previousAutoTarget : null))
        : null;

    _detachSessionLoss(active);
    if (!identical(opening, active)) _detachSessionLoss(opening);
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    final autoGeneration = ++_autoReconnectGeneration;
    _autoReconnectAttemptInFlight = false;
    _autoReconnectActive = false;
    _autoReconnectExhausted = false;
    _autoReconnectRetries = 0;
    _autoReconnectTarget = null;

    ++_generation;
    ++_discoveryGeneration;
    ++_connectionFlowGeneration;
    if (active != null || opening != null) connectionEpoch++;
    _adapter = null;
    _opening = null;
    _connecting = null;
    connectionStage = null;
    failedConnectionStage = null;
    discovering = false;
    _joiningWifi = false;
    endpoints = const [];
    _clearRouteState();
    error = cause;

    if (target != null && !autoAttemptLost) {
      _autoReconnectTarget = target;
      _autoReconnectActive = true;
    }
    _notify();

    if (queue.isRunning) {
      _lifecyclePaused = false;
      try {
        await queue.pause();
      } catch (failure, stack) {
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.connectionFailed,
              status: DiagnosticStatus.error,
              level: DiagnosticLogLevel.warning,
              error: DiagnosticError.from(
                failure,
                stack,
                stage: 'pause_after_network_lost',
              ),
            ),
          ),
        );
      }
    }
    await _closeSessionQuietly(opening, 'close_interrupted_opening');
    if (!identical(active, opening)) {
      await _closeSessionQuietly(active, 'close_interrupted_session');
    }
    if (_closed) return;

    if (!queue.isRunning) {
      try {
        await background.releaseNetwork();
      } catch (_) {
        /* The native route may already be released after network loss. */
      } finally {
        await _restoreForegroundRouteAfterNativeRelease();
      }
    }
    if (_closed || target == null) return;

    if (autoAttemptLost) {
      final nextRetries = previousRetries + 1;
      _autoReconnectTarget = target;
      if (nextRetries > _maxAutoReconnectRetries) {
        _autoReconnectRetries = _maxAutoReconnectRetries;
        _autoReconnectActive = false;
        _autoReconnectExhausted = true;
        _reportAutoReconnectStopped(cause);
      } else {
        _autoReconnectRetries = nextRetries;
        _autoReconnectActive = true;
        _autoReconnectExhausted = false;
        if (_foreground) _scheduleAutoReconnectAttempt(autoGeneration);
      }
      _notify();
      return;
    }

    if (_foreground && _autoReconnectActive) {
      await _attemptAutoReconnect();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      if (_wantsCameraRoute) {
        _cameraRouteResend = true;
        _cameraRouteSentActive = false;
      }
      _requestForegroundRouteSync();
      final active = _adapter;
      if (active != null && !active.connected) {
        unawaited(
          _handleCameraConnectionLost(
            const CameraWifiUnavailableException('相机连接已断开，请重新连接相机。'),
          ),
        );
      } else if (_autoReconnectActive &&
          !_autoReconnectExhausted &&
          !_autoReconnectAttemptInFlight) {
        unawaited(_attemptAutoReconnect());
      }
      if (_autoResume) unawaited(_resumeAfterLifecyclePause());
      return;
    }
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      final leavingForeground = _foreground;
      _foreground = false;
      _requestForegroundRouteSync();
      _suspendAutoReconnectForBackground();
      if (leavingForeground && connected && !queue.isRunning && !_joiningWifi) {
        unawaited(
          _handleCameraConnectionLost(
            const CameraWifiUnavailableException('应用已退到后台，已释放相机网络。'),
          ),
        );
      }
    }
  }

  Future<void> _resumeAfterLifecyclePause() async {
    await _lifecyclePause;
    _lifecyclePause = null;
    if (!_closed && _autoResume) {
      _lifecyclePaused = false;
      _launchQueue();
    }
  }

  // Detach before awaiting cleanup. A late callback may close only its own
  // session and must never release the Wi-Fi route of a newer attempt.
  CameraSession? _invalidateConnection() {
    ++_generation;
    ++_discoveryGeneration;
    ++_connectionFlowGeneration;
    connectionStage = null;
    failedConnectionStage = null;
    _joiningWifi = false;
    discovering = false;
    endpoints = const [];
    _connecting = null;
    final opening = _opening;
    _opening = null;
    return opening;
  }

  Future<void> cancelConnection() async {
    if (_closed || queue.isRunning) return;
    _cancelAutoReconnect();
    final opening = _invalidateConnection();
    error = null;
    await Future.wait([
      if (!connected) releaseCameraNetwork(),
      if (opening != null) opening.close(),
    ]);
    _notify();
  }

  CameraSession? _detachSession() {
    final active = _adapter;
    if (active != null) {
      _detachSessionLoss(active);
      _adapter = null;
      connectionEpoch++;
      _notify();
    }
    return active;
  }

  Future<void> disconnect() async {
    _cancelAutoReconnect();
    final opening = _invalidateConnection();
    final active = _detachSession();
    await opening?.close();
    await pauseTransfers();
    await active?.close();
    await releaseCameraNetwork();
    _notify();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    ++_generation;
    ++_discoveryGeneration;
    ++_connectionFlowGeneration;
    ++_autoReconnectGeneration;
    _autoReconnectTimer?.cancel();
    _autoReconnectTimer = null;
    _autoReconnectActive = false;
    _autoReconnectExhausted = false;
    _autoReconnectAttemptInFlight = false;
    _autoReconnectTarget = null;
    _detachSessionLoss(_opening);
    _detachSessionLoss(_adapter);
    WidgetsBinding.instance.removeObserver(this);
    await _events.cancel();
    await _routeEvents.cancel();
    queue.removeListener(_queueChanged);
    await queue.close();
    _disposeCalendarControllers();
    await _opening?.close();
    await _adapter?.close();
    try {
      await background.stop();
      await releaseCameraNetwork();
    } catch (_) {
      /* Native process cleanup is idempotent. */
    }
    try {
      await cache.close();
    } catch (_) {
      /* Disposable cache failure. */
    }
    await _writes;
    await _credentialWrites;
    await background.dispose();
    super.dispose();
  }
}

typedef _FileVersion = ({
  String? thumbnailKey,
  int byteLength,
  DateTime? capturedAt,
  String name,
  String? directory,
  CameraFileFormat format,
  String extension,
  Duration? duration,
});

class _SessionAdapter
    implements
        CameraAdapter,
        CameraMetadataSource,
        CameraMetadataIdentity,
        CameraMetadataActivity,
        PreviewRangeSource,
        PreviewPrefixCapability,
        VersionedThumbnailSource,
        RawPreviewSource,
        CameraPreviewSource {
  _SessionAdapter(this.runtime, this.cameraId);
  final AppRuntime runtime;
  final String cameraId;
  int _listedEpoch = -1;
  int _versionsEpoch = -1;
  int _listingGeneration = 0;
  final _versions = <String, _FileVersion>{};

  static _FileVersion _version(CameraFile file) => (
    thumbnailKey: file.thumbnailKey,
    byteLength: file.byteLength,
    capturedAt: file.capturedAt,
    name: file.name,
    directory: file.directory,
    format: file.format,
    extension: file.extension,
    duration: file.duration,
  );

  static List<String> _changedFields(
    _FileVersion? previous,
    _FileVersion current,
  ) {
    if (previous == null) return const [];
    return [
      if (previous.thumbnailKey != current.thumbnailKey) 'thumbnail_key',
      if (previous.byteLength != current.byteLength) 'byte_length',
      if (previous.capturedAt != current.capturedAt) 'captured_at',
      if (previous.name != current.name) 'name',
      if (previous.directory != current.directory) 'directory',
      if (previous.format != current.format) 'format',
      if (previous.extension != current.extension) 'extension',
      if (previous.duration != current.duration) 'duration',
    ];
  }

  void _emitVersionChanged(
    CameraFile file,
    CameraFileVersionChangeReason reason, {
    _FileVersion? previous,
    _FileVersion? current,
  }) {
    final changedFields = _changedFields(previous, current ?? _version(file));
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.metadataFileVersionChanged,
          status: DiagnosticStatus.error,
          level: DiagnosticLogLevel.warning,
          fields: {
            'file_id': file.id,
            'reason': reason.loggingName,
            'changed_fields': changedFields,
          },
        ),
      ),
    );
  }

  @override
  Future<CameraProfile> connect(CameraProfile profile) =>
      runtime.connectProfile(profile);
  @override
  Future<CameraCapabilities> discoverCapabilities() async =>
      (await runtime._ensureCamera(cameraId)).discoverCapabilities();

  CameraSession get _gallerySession {
    final active = _gallerySessionOrNull;
    if (active == null) throw StateError('相机会话已变化，请重新连接');
    return active;
  }

  CameraSession? get _gallerySessionOrNull {
    final active = runtime._adapter;
    if (runtime._closed ||
        active == null ||
        !active.connected ||
        active.profile?.id != cameraId) {
      return null;
    }
    return active;
  }

  @override
  Object? get metadataSession =>
      _gallerySessionOrNull == null ? null : runtime.connectionEpoch;

  @override
  bool get metadataScanActive {
    final active = _gallerySessionOrNull;
    return active is CameraMetadataActivity &&
        (active as CameraMetadataActivity).metadataScanActive;
  }

  @override
  String? get metadataSignature {
    final active = _gallerySessionOrNull;
    if (active is! CameraMetadataIdentity) return null;
    return (active as CameraMetadataIdentity).metadataSignature;
  }

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) async {
    final generation = cursor == null
        ? ++_listingGeneration
        : _listingGeneration;
    final adapter = _gallerySession;
    if (cursor != null && _listedEpoch != runtime.connectionEpoch) {
      throw StateError('相机会话已变化，请重新载入图库');
    }
    final epoch = runtime.connectionEpoch;
    final page = await adapter.listFiles(
      cursor: cursor,
      newestFirst: newestFirst,
    );
    if (epoch != runtime.connectionEpoch ||
        generation != _listingGeneration ||
        !identical(adapter, _gallerySession)) {
      throw StateError('相机会话已变化，请重试');
    }
    for (final file in page.items) {
      _rememberVersion(file, epoch);
    }
    _listedEpoch = epoch;
    return page;
  }

  @override
  Future<CameraMetadataRefresh> refreshMetadata({
    required Map<String, CameraFile> cached,
    String? cachedSignature,
    bool forceFull = false,
    CameraMetadataProgress? onProgress,
  }) async {
    final adapter = _gallerySession;
    if (adapter is! CameraMetadataSource) {
      throw UnsupportedError('当前相机不支持元信息刷新');
    }
    final epoch = runtime.connectionEpoch;
    void accept(CameraMetadataRefresh progress) {
      if (epoch != runtime.connectionEpoch ||
          !identical(adapter, _gallerySessionOrNull)) {
        return;
      }
      for (final file in progress.files) {
        _rememberVersion(file, epoch);
      }
    }

    final result = await (adapter as CameraMetadataSource).refreshMetadata(
      cached: cached,
      cachedSignature: cachedSignature,
      forceFull: forceFull,
      onProgress: onProgress == null
          ? null
          : (progress) {
              accept(progress);
              onProgress(progress);
            },
    );
    accept(result);
    if (epoch != runtime.connectionEpoch ||
        !identical(adapter, _gallerySession)) {
      throw StateError('相机会话已变化，请重新载入图库');
    }
    _listedEpoch = epoch;
    return result;
  }

  @override
  Future<Uint8List?> loadThumbnail(String fileId) async =>
      (await runtime._ensureCamera(cameraId)).loadThumbnail(fileId);

  void _rememberVersion(CameraFile file, int epoch) {
    if (_versionsEpoch != epoch) {
      _versions.clear();
      _versionsEpoch = epoch;
    }
    final current = _version(file);
    final previous = _versions[file.id];
    if (previous != null && previous != current) {
      _emitVersionChanged(
        file,
        CameraFileVersionChangeReason.versionChanged,
        previous: previous,
        current: current,
      );
    }
    _versions[file.id] = current;
  }

  void _checkVersion(CameraFile file, int epoch) {
    final current = _version(file);
    if (epoch != runtime.connectionEpoch) {
      _emitVersionChanged(
        file,
        CameraFileVersionChangeReason.sessionChanged,
        previous: _versionsEpoch == epoch ? _versions[file.id] : null,
        current: current,
      );
      throw CameraFileVersionChangedException(
        file.id,
        CameraFileVersionChangeReason.sessionChanged,
      );
    }
    final expected = _versions[file.id];
    if (expected != null && expected != current) {
      _emitVersionChanged(
        file,
        CameraFileVersionChangeReason.versionChanged,
        previous: expected,
        current: current,
      );
      throw CameraFileVersionChangedException(
        file.id,
        CameraFileVersionChangeReason.versionChanged,
      );
    }
    if (expected == null) {
      if (_listedEpoch == epoch) {
        _emitVersionChanged(
          file,
          CameraFileVersionChangeReason.listingChanged,
          current: current,
        );
        throw CameraFileVersionChangedException(
          file.id,
          CameraFileVersionChangeReason.listingChanged,
        );
      }
      // A calendar snapshot can provide visible files before the first page is
      // listed. Admit the first observation and verify it again after the camera
      // response, so a concurrent metadata change is still rejected.
      _rememberVersion(file, epoch);
    }
  }

  @override
  Future<Uint8List?> loadVersionedThumbnail(CameraFile file) async {
    final adapter = _gallerySession;
    final epoch = runtime.connectionEpoch;
    _checkVersion(file, epoch);
    final bytes = await adapter.loadThumbnail(file.id);
    _checkVersion(file, epoch);
    return bytes;
  }

  @override
  Future<RawPreview?> loadRawPreview(CameraFile file) async {
    final adapter = _gallerySession;
    final epoch = runtime.connectionEpoch;
    _checkVersion(file, epoch);
    if (adapter is! RawPreviewSource) return null;
    final preview = await (adapter as RawPreviewSource).loadRawPreview(file);
    _checkVersion(file, epoch);
    return preview;
  }

  @override
  PreviewDevice previewDevice(CameraFile file) {
    final active = _gallerySessionOrNull;
    if (active is CameraPreviewSource) {
      return (active as CameraPreviewSource).previewDevice(file);
    }
    final profile = active?.profile ?? runtime._profiles[cameraId];
    return (
      model: profile?.model ?? '',
      firmware: profile?.firmware ?? '',
      mode: 'unavailable',
      format: file.format,
    );
  }

  @override
  List<PreviewMethod> verifiedPreviewMethods(PreviewDevice device) {
    final active = _gallerySessionOrNull;
    if (active is! CameraPreviewSource) return const [];
    return (active as CameraPreviewSource).verifiedPreviewMethods(device);
  }

  @override
  Future<Uint8List?> requestPreview(
    CameraFile file,
    PreviewMethod method, {
    required int maxEdge,
    required int maxBytes,
  }) async {
    final adapter = _gallerySession;
    final epoch = runtime.connectionEpoch;
    _checkVersion(file, epoch);
    if (adapter is! CameraPreviewSource) return null;
    final preview = await (adapter as CameraPreviewSource).requestPreview(
      file,
      method,
      maxEdge: maxEdge,
      maxBytes: maxBytes,
    );
    _checkVersion(file, epoch);
    return preview;
  }

  @override
  bool get previewRequiresPrefixRead {
    final session = _gallerySessionOrNull;
    return session is PreviewPrefixCapability &&
        (session as PreviewPrefixCapability).previewRequiresPrefixRead;
  }

  @override
  PreviewRangeReader openPreviewRanges(
    CameraFile file, {
    bool Function()? isNeeded,
  }) {
    final adapter = _gallerySession;
    final epoch = runtime.connectionEpoch;
    _checkVersion(file, epoch);
    if (adapter is! PreviewRangeSource) return (offset, length) async => null;
    final readRange = (adapter as PreviewRangeSource).openPreviewRanges(
      file,
      isNeeded: isNeeded,
    );
    return (offset, length) async {
      if (isNeeded?.call() == false) return null;
      _checkVersion(file, epoch);
      final bytes = await readRange(offset, length);
      if (isNeeded?.call() == false) return null;
      _checkVersion(file, epoch);
      return bytes;
    };
  }

  @override
  Stream<TransferProgress> downloadOriginal(
    String fileId,
    String destinationPath,
  ) =>
      Stream.fromFuture(runtime._ensureCamera(cameraId))
          .asyncExpand((a) => a.downloadOriginal(fileId, destinationPath));
}
