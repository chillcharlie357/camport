import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_runtime.dart';
import '../../app/prototype_ui.dart';
import '../../data/sony/sony_discovery.dart';
import '../../data/sony/sony_qr.dart';
import '../../domain/models/camera_profile.dart';
import '../../domain/ports/camera_session.dart';
import '../../app/camera_routes.dart';
import '../import_queue/import_queue_screen.dart';
import 'qr_scan_screen.dart';
import '../../data/dev_log.dart';

/// User-initiated camera discovery and manual LAN connection.
///
/// Connecting always goes through [AppRuntime.connectProfile], which performs
/// the platform Wi-Fi/network preparation and PTP/IP handshake. This widget only
/// validates the manual address and renders the session state; it never talks to
/// the camera or opens sockets itself.
class ConnectScreen extends StatefulWidget {
  const ConnectScreen({
    required this.runtime,
    this.scanOnOpen = false,
    this.searchOnOpen = false,
    this.manualOnOpen = false,
    this.initialHost,
    this.initialPort,
    this.reconnectOnOpen,
    this.scanQr,
    super.key,
  });

  final AppRuntime runtime;

  /// Opens the QR scanner as soon as the screen appears.
  final bool scanOnOpen;

  /// Starts discovery for an already-connected camera Wi-Fi as soon as the
  /// screen appears.
  final bool searchOnOpen;

  /// Opens the manual address/port form when the screen appears.
  final bool manualOnOpen;
  final String? initialHost;
  final String? initialPort;

  /// Reconnects a saved camera immediately when the screen appears.
  final CameraProfile? reconnectOnOpen;

  /// Replaces the platform scanner at the UI boundary in tests.
  final Future<CameraWifiCredential?> Function(BuildContext context)? scanQr;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

enum _ConnectionStage { joiningWifi, searching, connecting }

enum _ConnectionFailureKind { wifi, notFound, handshake, connection, identity }

enum _ProgressFlow { qr, search, manual }

enum _RetryAction { scanQr, search, manual, connectProfile, connectSaved }

class _ConnectScreenState extends State<ConnectScreen> {
  final _hostController = TextEditingController();
  final _portController = TextEditingController(text: '15740');
  final _manualController = ExpansibleController();
  final _manualKey = GlobalKey();
  String? _hostError;
  String? _portError;
  String? _sessionError;
  bool _submitting = false;
  int _operation = 0;

  bool _leaving = false;
  Object? _routeToken;
  _ProgressFlow _flow = _ProgressFlow.search;
  _ConnectionStage? _stage;
  _ConnectionFailureKind? _failureKind;
  CameraProfile? _retryProfile;
  _RetryAction? _retryAction;

  AppRuntime get runtime => widget.runtime;

  @override
  void initState() {
    super.initState();
    _routeToken = runtime.acquireCameraRoute();
    if (widget.manualOnOpen) _manualController.expand();
    if (widget.initialHost != null) {
      _hostController.text = widget.initialHost!;
      _portController.text = widget.initialPort ?? '15740';
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _submit();
      });
    } else if (widget.scanOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scanQr());
    } else if (widget.reconnectOnOpen case final saved?) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _connectSaved(saved));
    } else if (widget.searchOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _search());
    }
  }

  bool _current(int operation) => mounted && operation == _operation;

  void _leave() {
    if (_leaving) return;
    _leaving = true;
    ++_operation;
    final token = _routeToken;
    _routeToken = null;
    if (token != null) runtime.releaseCameraRoute(token);
    if (!runtime.connected) {
      unawaited(
        runtime.cancelConnection().catchError((Object error, StackTrace stack) {
          assert(
            devLog(
              () => DiagnosticEvent(
                event: DiagnosticEvents.networkReleaseFailed,
                status: DiagnosticStatus.error,
                level: DiagnosticLogLevel.warning,
                error: DiagnosticError.from(
                  error,
                  stack,
                  stage: 'leave_connection_screen',
                ),
              ),
            ),
          );
        }),
      );
    }
  }

  @override
  void dispose() {
    _leave();
    _manualController.dispose();
    _hostController.dispose();
    _portController.dispose();
    super.dispose();
  }

  void _hostChanged(String _) {
    if (_hostError != null) setState(() => _hostError = null);
  }

  void _portChanged(String _) {
    if (_portError != null) setState(() => _portError = null);
  }

  void _openManual() {
    if (!_manualController.isExpanded) _manualController.expand();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final manualContext = _manualKey.currentContext;
      if (!mounted || manualContext == null) return;
      unawaited(
        Scrollable.ensureVisible(
          manualContext,
          duration: const Duration(milliseconds: 200),
          alignment: 0.1,
        ),
      );
    });
  }

  void _applyRuntimeStage(CameraConnectionStage stage) {
    if (!mounted) return;
    final mapped = switch (stage) {
      CameraConnectionStage.joiningWifi => _ConnectionStage.joiningWifi,
      CameraConnectionStage.searching => _ConnectionStage.searching,
      CameraConnectionStage.connecting ||
      CameraConnectionStage.ready => _ConnectionStage.connecting,
    };
    if (_stage != mapped) setState(() => _stage = mapped);
  }

  bool _validate() {
    final host = _hostController.text.trim();
    final port = int.tryParse(_portController.text.trim());
    final hostError = isCameraLanAddress(host) ? null : '请输入相机的局域网 IPv4 地址';
    final portError = port != null && port >= 1 && port <= 65535
        ? null
        : '端口需在 1–65535 之间';
    setState(() {
      _hostError = hostError;
      _portError = portError;
      _sessionError = null;
    });
    return hostError == null && portError == null;
  }

  bool get _autoReconnectBusy =>
      runtime.autoReconnectPending && !runtime.autoReconnectExhausted;

  bool get _runtimeConnectionBusy =>
      runtime.connectionStage != null ||
      runtime.joiningWifi ||
      runtime.discovering ||
      runtime.connecting;

  Future<void> _submit() async {
    if (_submitting ||
        (!_autoReconnectBusy && _runtimeConnectionBusy) ||
        !_validate()) {
      return;
    }
    _flow = _ProgressFlow.manual;
    final endpoint = SonyCameraEndpoint.manual(
      _hostController.text.trim(),
      port: int.parse(_portController.text.trim()),
    );
    await _connectProfile(endpoint.toProfile());
  }

  Future<void> _search() async {
    if (_submitting || (!_autoReconnectBusy && _runtimeConnectionBusy)) {
      return;
    }
    final operation = ++_operation;
    _flow = _ProgressFlow.search;
    setState(() {
      _submitting = true;
      _stage = _ConnectionStage.joiningWifi;
      _failureKind = null;
      _retryProfile = null;
      _retryAction = null;
      _sessionError = null;
    });
    try {
      await runtime.search(
        onStage: (stage) {
          if (_current(operation)) _applyRuntimeStage(stage);
        },
      );
      if (!_current(operation)) return;
      if (runtime.error != null || runtime.endpoints.isEmpty) {
        setState(() {
          _stage = null;
          _failureKind = runtime.error is CameraWifiUnavailableException
              ? _ConnectionFailureKind.wifi
              : _ConnectionFailureKind.notFound;
          _retryAction = _RetryAction.search;
          _sessionError = runtime.error?.toString();
        });
      } else if (runtime.endpoints.length == 1) {
        final endpoint = runtime.endpoints.single;
        await _connectProfile(endpoint, alreadyBusy: true, discovered: true);
      } else {
        setState(() => _stage = null);
      }
    } catch (error) {
      if (_current(operation)) {
        setState(() {
          _stage = null;
          _failureKind = error is CameraWifiUnavailableException
              ? _ConnectionFailureKind.wifi
              : _ConnectionFailureKind.notFound;
          _retryAction = _RetryAction.search;
          _sessionError = error.toString();
        });
      }
    } finally {
      if (_current(operation)) {
        setState(() {
          _submitting = false;
          if (runtime.connected) _stage = null;
        });
      }
    }
  }

  Future<void> _scanQr() async {
    if (!mounted ||
        _leaving ||
        _submitting ||
        (!_autoReconnectBusy && _runtimeConnectionBusy)) {
      return;
    }
    final operation = ++_operation;
    _flow = _ProgressFlow.qr;
    setState(() {
      _submitting = true;
      _failureKind = null;
      _retryProfile = null;
      _retryAction = null;
      _sessionError = null;
    });
    try {
      final credential =
          await (widget.scanQr?.call(context) ??
              Navigator.of(context).push<CameraWifiCredential>(
                MaterialPageRoute<CameraWifiCredential>(
                  builder: (_) => const QrScanScreen(),
                ),
              ));
      if (credential == null || !_current(operation)) return;
      setState(() {
        _stage = _ConnectionStage.joiningWifi;
        _failureKind = null;
        _retryProfile = null;
        _retryAction = null;
        _sessionError = null;
      });
      await runtime.connectFromQr(credential);
      if (!_current(operation)) return;
      _openGallery();
      if (runtime.credentialWarning case final warning?) {
        if (!mounted) return;
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(warning)));
      }
    } catch (error) {
      if (_current(operation)) {
        final kind = _classifyFailure(
          error,
          fallback: _ConnectionFailureKind.handshake,
        );
        final discovered = runtime.endpoints.length == 1
            ? runtime.endpoints.single
            : null;
        setState(() {
          _stage = null;
          _failureKind = kind;
          _retryProfile = kind == _ConnectionFailureKind.handshake
              ? discovered
              : null;
          _retryAction = switch (kind) {
            _ConnectionFailureKind.wifi ||
            _ConnectionFailureKind.identity => _RetryAction.scanQr,
            _ConnectionFailureKind.handshake when discovered != null =>
              _RetryAction.connectProfile,
            _ConnectionFailureKind.handshake ||
            _ConnectionFailureKind.notFound ||
            _ConnectionFailureKind.connection => _RetryAction.search,
          };
          _sessionError = error.toString();
        });
      }
    } finally {
      if (_current(operation)) {
        setState(() {
          _submitting = false;
          if (runtime.connected) _stage = null;
        });
      }
    }
  }

  Future<void> _connectEndpoint(CameraProfile endpoint) async {
    _flow = _ProgressFlow.search;
    await _connectProfile(endpoint, discovered: true);
  }

  Future<void> _connectProfile(
    CameraProfile profile, {
    bool alreadyBusy = false,
    bool discovered = false,
  }) async {
    if ((!alreadyBusy &&
            (_submitting || (!_autoReconnectBusy && _runtimeConnectionBusy))) ||
        (!_autoReconnectBusy && runtime.connecting)) {
      return;
    }
    final operation = alreadyBusy ? _operation : ++_operation;
    if (!alreadyBusy) setState(() => _submitting = true);
    setState(() {
      _stage = discovered
          ? _ConnectionStage.connecting
          : _ConnectionStage.joiningWifi;
      _failureKind = null;
      _retryProfile = profile;
      _retryAction = null;
      _sessionError = null;
    });
    try {
      await runtime.connectProfile(
        profile,
        onStage: (stage) {
          if (!_current(operation)) return;
          if (discovered && stage == CameraConnectionStage.joiningWifi) return;
          _applyRuntimeStage(stage);
        },
      );
      if (_current(operation)) _openGallery();
    } catch (error) {
      if (_current(operation)) {
        final kind = _classifyFailure(
          error,
          fallback: discovered
              ? _ConnectionFailureKind.handshake
              : _ConnectionFailureKind.connection,
        );
        setState(() {
          _stage = null;
          _failureKind = kind;
          _retryProfile = profile;
          _retryAction = discovered
              ? _RetryAction.connectProfile
              : _RetryAction.manual;
          _sessionError = error.toString();
        });
      }
    } finally {
      if (!alreadyBusy && _current(operation)) {
        setState(() {
          _submitting = false;
          if (runtime.connected) _stage = null;
        });
      }
    }
  }

  Future<void> _connectSaved(CameraProfile saved) async {
    if (_submitting ||
        (!_autoReconnectBusy && _runtimeConnectionBusy) ||
        (runtime.connected && runtime.profile?.id == saved.id)) {
      return;
    }
    final operation = ++_operation;
    _flow = _ProgressFlow.search;
    setState(() {
      _submitting = true;
      _stage = _ConnectionStage.joiningWifi;
      _failureKind = null;
      _retryProfile = saved;
      _retryAction = null;
      _sessionError = null;
    });
    try {
      await runtime.connectSaved(saved);
      if (_current(operation)) _openGallery();
    } catch (error) {
      if (_current(operation)) {
        final kind = _classifyFailure(
          error,
          fallback: _ConnectionFailureKind.connection,
        );
        setState(() {
          _stage = null;
          _failureKind = kind;
          _retryAction =
              kind == _ConnectionFailureKind.wifi ||
                  kind == _ConnectionFailureKind.identity
              ? _RetryAction.scanQr
              : _RetryAction.connectSaved;
          _sessionError = error.toString();
        });
      }
    } finally {
      if (_current(operation)) {
        setState(() {
          _submitting = false;
          if (runtime.connected) _stage = null;
        });
      }
    }
  }

  _ConnectionFailureKind _classifyFailure(
    Object error, {
    required _ConnectionFailureKind fallback,
  }) {
    if (error is CameraIdentityMismatchException) {
      return _ConnectionFailureKind.identity;
    }
    if (error is CameraCredentialUnavailableException ||
        error is CameraWifiUnavailableException ||
        error is CameraWifiUnsupportedException ||
        runtime.failedConnectionStage == CameraConnectionStage.joiningWifi) {
      return _ConnectionFailureKind.wifi;
    }
    if (runtime.failedConnectionStage == CameraConnectionStage.searching) {
      return _ConnectionFailureKind.notFound;
    }
    return fallback;
  }

  _RetryAction _effectiveRetryAction(_ConnectionFailureKind kind) {
    if (_retryAction case final action?) return action;
    return switch (kind) {
      _ConnectionFailureKind.wifi ||
      _ConnectionFailureKind.identity => _RetryAction.scanQr,
      _ConnectionFailureKind.notFound => _RetryAction.search,
      _ConnectionFailureKind.handshake || _ConnectionFailureKind.connection =>
        runtime.lastProfile != null
            ? _RetryAction.connectSaved
            : _RetryAction.search,
    };
  }

  String _retryLabel(_RetryAction action) => switch (action) {
    _RetryAction.scanQr => '重新扫码',
    _RetryAction.search => '重新搜索',
    _RetryAction.manual ||
    _RetryAction.connectProfile ||
    _RetryAction.connectSaved => '重试连接',
  };

  Future<void> _retryFailure(_ConnectionFailureKind kind) async {
    switch (_effectiveRetryAction(kind)) {
      case _RetryAction.scanQr:
        await _scanQr();
      case _RetryAction.search:
        await _search();
      case _RetryAction.manual:
        await _submit();
      case _RetryAction.connectProfile:
        final profile = _retryProfile;
        if (profile != null) {
          await _connectProfile(profile, discovered: true);
        } else {
          await _search();
        }
      case _RetryAction.connectSaved:
        final profile = _retryProfile ?? runtime.lastProfile;
        if (profile != null) {
          await _connectSaved(profile);
        } else {
          await _search();
        }
    }
  }

  Future<void> _cancelConnection() async {
    final operation = ++_operation;
    setState(() {
      _submitting = false;
      _stage = null;
      _failureKind = null;
      _retryProfile = null;
      _retryAction = null;
      _sessionError = null;
    });
    try {
      await runtime.cancelConnection();
    } catch (error) {
      if (_current(operation)) setState(() => _sessionError = error.toString());
    }
  }

  Future<void> _retryAutoReconnect() async {
    if (_submitting) return;
    final operation = ++_operation;
    setState(() {
      _submitting = true;
      _stage = null;
      _failureKind = null;
      _retryProfile = null;
      _retryAction = null;
      _sessionError = null;
    });
    try {
      await runtime.retryReconnect();
      if (!_current(operation)) return;
      if (runtime.connected) _openGallery();
    } catch (error) {
      if (_current(operation)) setState(() => _sessionError = error.toString());
    } finally {
      if (_current(operation)) setState(() => _submitting = false);
    }
  }

  Future<void> _forgetProfile(CameraProfile saved) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('忘记这台相机？'),
        content: Text('将删除 ${saved.displayName} 的本机连接记录和 Wi-Fi 凭据。已导入的文件会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('保留'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('忘记相机'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      await runtime.forgetProfile(saved.id);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(error.toString())));
      }
    }
  }

  Future<void> _disconnect() async {
    try {
      await runtime.disconnect();
    } catch (error) {
      if (mounted) setState(() => _sessionError = error.toString());
    }
  }

  void _openQueue() {
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ImportQueueScreen(runtime: runtime),
        ),
      ),
    );
  }

  void _openGallery() {
    if (!runtime.connected) return;
    final profile = runtime.profile;
    if (profile == null) return;
    unawaited(openCameraCalendar(context, runtime, profile.id));
  }

  @override
  Widget build(BuildContext context) {
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _leave();
      },
      child: _connectionView(),
    );
  }

  Widget _connectionView() {
    return AnimatedBuilder(
      animation: runtime,
      builder: (context, _) {
        final qrStage = switch (runtime.connectionStage) {
          CameraConnectionStage.joiningWifi => _ConnectionStage.joiningWifi,
          CameraConnectionStage.searching => _ConnectionStage.searching,
          CameraConnectionStage.connecting ||
          CameraConnectionStage.ready => _ConnectionStage.connecting,
          null => null,
        };
        final visibleStage = qrStage ?? _stage;
        final autoPending =
            runtime.autoReconnectPending && !runtime.autoReconnectExhausted;
        final autoExhausted = runtime.autoReconnectExhausted;
        final busy =
            _submitting ||
            (!autoPending && (runtime.connecting || qrStage != null));
        final routeFailure =
            !runtime.connected &&
            runtime.connectionStage == null &&
            (runtime.error is CameraWifiUnavailableException ||
                runtime.error is CameraWifiUnsupportedException);
        final failedStage =
            !runtime.connected && runtime.connectionStage == null
            ? runtime.failedConnectionStage
            : null;
        final runtimeFailure = routeFailure
            ? _ConnectionFailureKind.wifi
            : switch (failedStage) {
                CameraConnectionStage.joiningWifi =>
                  _ConnectionFailureKind.wifi,
                CameraConnectionStage.searching =>
                  _ConnectionFailureKind.notFound,
                CameraConnectionStage.connecting ||
                CameraConnectionStage.ready =>
                  runtime.error is CameraIdentityMismatchException
                      ? _ConnectionFailureKind.identity
                      : _ConnectionFailureKind.connection,
                null => null,
              };
        final failureKind = _failureKind ?? runtimeFailure;
        final retryAction = failureKind == null
            ? null
            : _effectiveRetryAction(failureKind);
        final failureMessage = autoExhausted
            ? runtime.autoReconnectError
            : _failureKind != null || runtimeFailure == null
            ? _sessionError
            : runtime.error?.toString();
        final primaryChildren = <Widget>[
          if (runtime.cameraNetworkNotice case final notice?)
            _CameraNetworkNotice(message: notice),
          if (runtime.connected)
            _StatusCard(
              runtime: runtime,
              onDisconnect: _disconnect,
              onCancelConnection: _cancelConnection,
              onOpenGallery: _openGallery,
              onOpenQueue: _openQueue,
            )
          else if (autoPending)
            _AutoReconnectCard(
              inFlight: runtime.autoReconnectInFlight,
              retries: runtime.autoReconnectRetries,
              maxRetries: runtime.autoReconnectMaxRetries,
              onRetry: _retryAutoReconnect,
              onCancel: _cancelConnection,
              onScan: _scanQr,
            )
          else if (autoExhausted)
            _ConnectionFailureCard(
              kind: _ConnectionFailureKind.connection,
              message: failureMessage,
              submitting: _submitting,
              primaryLabel: '重试连接',
              onRetry: _retryAutoReconnect,
              onScan: _scanQr,
              onManual: _openManual,
              onOpenWifiSettings: runtime.background.openWifiSettings,
            )
          else if (visibleStage != null && !routeFailure)
            _ConnectionProgressCard(
              stage: visibleStage,
              flow: _flow,
              attempt: qrStage == null ? 1 : runtime.connectionAttempt,
              onCancel: _cancelConnection,
            )
          else if (runtime.endpoints.length > 1)
            _DiscoverySection(
              runtime: runtime,
              submitting: _submitting,
              onSearch: _search,
              onConnect: _connectEndpoint,
            )
          else if (failureKind != null)
            _ConnectionFailureCard(
              kind: failureKind,
              message: failureMessage,
              submitting: _submitting,
              primaryLabel: retryAction == null
                  ? '重试连接'
                  : _retryLabel(retryAction),
              onRetry: () => _retryFailure(failureKind),
              onScan: _scanQr,
              onManual: _openManual,
              onOpenWifiSettings: runtime.background.openWifiSettings,
            )
          else
            _ScanSection(submitting: busy, onScan: _scanQr, onSearch: _search),
        ];
        final secondaryChildren = <Widget>[
          if (!runtime.connected && runtime.savedProfiles.isNotEmpty)
            _SavedCamerasSection(
              profiles: runtime.savedProfiles,
              busy: busy,
              onConnect: _connectSaved,
              onForget: _forgetProfile,
            ),
          _ManualSection(
            key: _manualKey,
            manualController: _manualController,
            hostController: _hostController,
            portController: _portController,
            hostError: _hostError,
            portError: _portError,
            submitting: busy,
            onSubmit: _submit,
            onHostChanged: _hostChanged,
            onPortChanged: _portChanged,
            onOpenWifiSettings: runtime.background.openWifiSettings,
          ),
        ];
        return Scaffold(
          appBar: AppBar(title: const Text('连接相机')),
          body: SafeArea(
            child: LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 720;
                final content = wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            flex: 5,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: primaryChildren,
                            ),
                          ),
                          const SizedBox(width: 28),
                          Expanded(
                            flex: 4,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: secondaryChildren,
                            ),
                          ),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ...primaryChildren,
                          const SizedBox(height: 20),
                          ...secondaryChildren,
                        ],
                      );
                return SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: wide ? 1120 : 560),
                      child: content,
                    ),
                  ),
                );
              },
            ),
          ),
        );
      },
    );
  }
}

class _ScanSection extends StatelessWidget {
  const _ScanSection({
    required this.submitting,
    required this.onScan,
    required this.onSearch,
  });

  final bool submitting;
  final VoidCallback onScan;
  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.photo_camera_outlined, size: 46, color: colors.primary),
        const SizedBox(height: 22),
        Text('连接你的相机', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 6),
        Text('扫描相机屏幕上的二维码', style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: 20),
        Semantics(
          identifier: 'scan-connect',
          container: true,
          child: SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton.icon(
              key: const Key('scan-connect'),
              onPressed: submitting ? null : onScan,
              icon: const Icon(Icons.qr_code_scanner, size: 20),
              label: const Text('扫描相机二维码'),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Semantics(
          identifier: 'search-camera',
          container: true,
          child: SizedBox(
            width: double.infinity,
            child: TextButton(
              onPressed: submitting ? null : onSearch,
              child: const Text('已经连接相机 Wi-Fi？  搜索相机'),
            ),
          ),
        ),
      ],
    );
  }
}

class _CameraNetworkNotice extends StatelessWidget {
  const _CameraNetworkNotice({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.secondaryContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.wifi_off, size: 18, color: colors.onSecondaryContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: colors.onSecondaryContainer),
            ),
          ),
        ],
      ),
    );
  }
}

class _AutoReconnectCard extends StatelessWidget {
  const _AutoReconnectCard({
    required this.inFlight,
    required this.retries,
    required this.maxRetries,
    required this.onRetry,
    required this.onCancel,
    required this.onScan,
  });

  final bool inFlight;
  final int retries;
  final int maxRetries;
  final VoidCallback onRetry;
  final VoidCallback onCancel;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.sync, color: colors.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '正在自动重连相机',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              inFlight ? '正在重新连接相机 Wi-Fi 并读取相机信息…' : '相机可能已休眠；稍后会自动重试，也可以立即重试。',
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            if (retries > 0) ...[
              const SizedBox(height: 4),
              Text(
                '已自动重试 $retries/$maxRetries 次',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 16),
            Semantics(
              identifier: 'auto-reconnect-retry',
              container: true,
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  onPressed: inFlight ? null : onRetry,
                  child: const Text('立即重试'),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                Semantics(
                  identifier: 'auto-reconnect-stop',
                  container: true,
                  child: OutlinedButton(
                    onPressed: onCancel,
                    child: const Text('停止重连'),
                  ),
                ),
                Semantics(
                  identifier: 'auto-reconnect-scan',
                  container: true,
                  child: OutlinedButton(
                    onPressed: onScan,
                    child: const Text('重新扫码'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ConnectionProgressCard extends StatelessWidget {
  const _ConnectionProgressCard({
    required this.stage,
    required this.flow,
    required this.attempt,
    required this.onCancel,
  });

  final _ConnectionStage stage;
  final _ProgressFlow flow;
  final int attempt;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final steps = switch (flow) {
      _ProgressFlow.qr => const ['读取二维码', '连接相机 Wi-Fi', '查找附近的相机', '读取相机信息'],
      _ProgressFlow.search => const ['连接相机 Wi-Fi', '查找附近的相机', '读取相机信息'],
      _ProgressFlow.manual => const ['等待相机网络', '读取相机信息'],
    };
    final activeStep = switch ((flow, stage)) {
      (_ProgressFlow.qr, _ConnectionStage.joiningWifi) => 1,
      (_ProgressFlow.qr, _ConnectionStage.searching) => 2,
      (_ProgressFlow.qr, _ConnectionStage.connecting) => 3,
      (_ProgressFlow.search, _ConnectionStage.joiningWifi) => 0,
      (_ProgressFlow.search, _ConnectionStage.searching) => 1,
      (_ProgressFlow.search, _ConnectionStage.connecting) => 2,
      (_ProgressFlow.manual, _ConnectionStage.joiningWifi) => 0,
      (_ProgressFlow.manual, _ConnectionStage.searching) => 0,
      (_ProgressFlow.manual, _ConnectionStage.connecting) => 1,
    };
    final title = switch (stage) {
      _ConnectionStage.joiningWifi => '正在连接相机 Wi-Fi',
      _ConnectionStage.searching => '正在发现相机',
      _ConnectionStage.connecting => '正在读取相机信息',
    };
    final subtitle = switch (stage) {
      _ConnectionStage.joiningWifi => '等待相机网络就绪',
      _ConnectionStage.searching => '正在查找附近的相机',
      _ConnectionStage.connecting => '已连接相机网络，正在读取相机信息',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.wifi, color: colors.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        attempt > 1 ? '$subtitle · 第 $attempt 次尝试' : subtitle,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            for (var i = 0; i < steps.length; i++)
              _ProgressStep(
                title: steps[i],
                active: i == activeStep,
                complete: i < activeStep,
                last: i == steps.length - 1,
              ),
            Align(
              alignment: Alignment.centerRight,
              child: Semantics(
                identifier: 'cancel-connection',
                container: true,
                child: TextButton(
                  onPressed: onCancel,
                  child: const Text('取消连接'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProgressStep extends StatelessWidget {
  const _ProgressStep({
    required this.title,
    required this.active,
    required this.complete,
    required this.last,
  });

  final String title;
  final bool active;
  final bool complete;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final color = complete || active ? colors.primary : colors.outlineVariant;
    return SizedBox(
      height: last ? 42 : 58,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 28,
            child: Column(
              children: [
                Container(
                  width: 26,
                  height: 26,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: color, width: active ? 2 : 1),
                    color: complete ? color.withValues(alpha: .12) : null,
                  ),
                  alignment: Alignment.center,
                  child: complete
                      ? Icon(Icons.check, size: 15, color: color)
                      : active
                      ? SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.7,
                            color: color,
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                if (!last)
                  Expanded(
                    child: Container(
                      width: 1,
                      color: color.withValues(alpha: .35),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Text(
              title,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: active || complete
                    ? Theme.of(context).colorScheme.onSurface
                    : Theme.of(context).colorScheme.onSurfaceVariant,
                fontWeight: active ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ConnectionFailureCard extends StatelessWidget {
  const _ConnectionFailureCard({
    required this.kind,
    required this.message,
    required this.submitting,
    required this.primaryLabel,
    required this.onRetry,
    required this.onScan,
    required this.onManual,
    required this.onOpenWifiSettings,
  });

  final _ConnectionFailureKind kind;
  final String? message;
  final bool submitting;
  final String primaryLabel;
  final VoidCallback onRetry;
  final VoidCallback onScan;
  final VoidCallback onManual;
  final VoidCallback onOpenWifiSettings;

  @override
  Widget build(BuildContext context) {
    final title = switch (kind) {
      _ConnectionFailureKind.wifi => '无法连接相机 Wi-Fi',
      _ConnectionFailureKind.notFound => '还没有找到相机',
      _ConnectionFailureKind.handshake => '找到相机，连接未完成',
      _ConnectionFailureKind.connection => '相机连接失败',
      _ConnectionFailureKind.identity => '相机身份不匹配',
    };
    final description = switch (kind) {
      _ConnectionFailureKind.wifi => '请确认已允许系统连接相机 Wi-Fi，再重试或重新扫码。',
      _ConnectionFailureKind.notFound => '相机 Wi-Fi 已连接，但相机没有响应搜索。',
      _ConnectionFailureKind.handshake => '请让相机保持在“发送到智能手机”连接状态后重试。',
      _ConnectionFailureKind.connection => '请确认相机仍处于连接状态，然后重试。',
      _ConnectionFailureKind.identity => '已连接到另一台相机，为避免打开错误的图库，请重新扫码确认。',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 6),
            Text(description, style: Theme.of(context).textTheme.bodyMedium),
            if (message != null && message!.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(message!, style: Theme.of(context).textTheme.bodySmall),
            ],
            const SizedBox(height: 18),
            Semantics(
              identifier: 'connection-retry',
              container: true,
              child: SizedBox(
                width: double.infinity,
                height: 50,
                child: FilledButton(
                  onPressed: submitting ? null : onRetry,
                  child: Text(submitting ? '正在连接…' : primaryLabel),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (primaryLabel != '重新扫码')
                  Semantics(
                    identifier: 'connection-rescan',
                    container: true,
                    child: OutlinedButton(
                      onPressed: submitting ? null : onScan,
                      child: const Text('重新扫码'),
                    ),
                  ),
                Semantics(
                  identifier: 'connection-manual',
                  container: true,
                  child: OutlinedButton(
                    onPressed: submitting ? null : onManual,
                    child: const Text('手动输入地址'),
                  ),
                ),
                Semantics(
                  identifier: 'connection-wifi-settings',
                  container: true,
                  child: OutlinedButton(
                    onPressed: onOpenWifiSettings,
                    child: const Text('Wi-Fi 设置'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.runtime,
    required this.onDisconnect,
    required this.onCancelConnection,
    required this.onOpenGallery,
    required this.onOpenQueue,
  });

  final AppRuntime runtime;
  final VoidCallback onDisconnect;
  final VoidCallback onCancelConnection;
  final VoidCallback onOpenGallery;
  final VoidCallback onOpenQueue;

  @override
  Widget build(BuildContext context) {
    final profile = runtime.profile;
    final colors = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.photo_camera_outlined, color: colors.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    profile == null ? '尚未连接' : profile.displayName,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                if (runtime.connected)
                  const _ConnectedBadge()
                else if (runtime.connecting) ...[
                  const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Semantics(
                    identifier: 'cancel-connection',
                    container: true,
                    child: TextButton(
                      onPressed: onCancelConnection,
                      child: const Text('取消连接'),
                    ),
                  ),
                ],
              ],
            ),
            if (profile != null) ...[
              const SizedBox(height: 8),
              Text(
                '${profile.model ?? profile.displayName} · Wi-Fi 相机热点',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
            if (runtime.connected) ...[
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  Semantics(
                    identifier: 'open-gallery',
                    container: true,
                    child: FilledButton(
                      onPressed: onOpenGallery,
                      child: const Text('浏览图库'),
                    ),
                  ),
                  Semantics(
                    identifier: 'open-import-queue',
                    container: true,
                    child: OutlinedButton(
                      onPressed: onOpenQueue,
                      child: const Text('导入队列'),
                    ),
                  ),
                  Semantics(
                    identifier: 'disconnect-camera',
                    container: true,
                    child: TextButton(
                      onPressed: onDisconnect,
                      child: const Text('断开连接'),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ConnectedBadge extends StatelessWidget {
  const _ConnectedBadge();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      label: '相机已连接',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(100),
          border: Border.all(color: colors.outline),
        ),
        child: Text('已连接', style: Theme.of(context).textTheme.labelSmall),
      ),
    );
  }
}

class _DiscoverySection extends StatelessWidget {
  const _DiscoverySection({
    required this.runtime,
    required this.submitting,
    required this.onSearch,
    required this.onConnect,
  });

  final AppRuntime runtime;
  final bool submitting;
  final VoidCallback onSearch;
  final ValueChanged<CameraProfile> onConnect;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('选择要连接的相机', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 6),
        Text('附近发现多台相机', style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: 12),
        Semantics(
          identifier: 'discovery-rescan',
          container: true,
          child: SizedBox(
            width: double.infinity,
            height: 48,
            child: TextButton.icon(
              onPressed: submitting || runtime.discovering || runtime.connecting
                  ? null
                  : onSearch,
              icon: const Icon(Icons.refresh, size: 18),
              label: Text(runtime.discovering ? '正在搜索…' : '重新搜索'),
            ),
          ),
        ),
        if (runtime.endpoints.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final endpoint in runtime.endpoints)
            Semantics(
              identifier: 'discovered-camera-${semanticsIdPart(endpoint.id)}',
              container: true,
              child: ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: const Icon(Icons.wifi),
                title: Text(endpoint.displayName),
                subtitle: Text(
                  endpoint.connectionConfiguration['host'] ?? endpoint.id,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: submitting || runtime.connecting
                    ? null
                    : () => onConnect(endpoint),
              ),
            ),
        ],
      ],
    );
  }
}

class _SavedCamerasSection extends StatelessWidget {
  const _SavedCamerasSection({
    required this.profiles,
    required this.busy,
    required this.onConnect,
    required this.onForget,
  });

  final List<CameraProfile> profiles;
  final bool busy;
  final ValueChanged<CameraProfile> onConnect;
  final ValueChanged<CameraProfile> onForget;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                '已保存的相机',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            const SizedBox(height: 4),
            for (final saved in profiles)
              Semantics(
                identifier: 'saved-camera-${semanticsIdPart(saved.id)}',
                container: true,
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  leading: const Icon(Icons.photo_camera_outlined),
                  title: Text(saved.displayName),
                  subtitle: Text(
                    saved.connectionConfiguration['host'] ?? '地址未知',
                  ),
                  trailing: Semantics(
                    identifier:
                        'forget-saved-camera-${semanticsIdPart(saved.id)}',
                    container: true,
                    child: IconButton(
                      tooltip: '忘记 ${saved.displayName}',
                      onPressed: busy ? null : () => onForget(saved),
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ),
                  onTap: busy ? null : () => onConnect(saved),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _ManualSection extends StatelessWidget {
  const _ManualSection({
    required this.manualController,
    required this.hostController,
    required this.portController,
    required this.hostError,
    required this.portError,
    required this.submitting,
    required this.onSubmit,
    required this.onHostChanged,
    required this.onPortChanged,
    required this.onOpenWifiSettings,
    super.key,
  });

  final ExpansibleController manualController;
  final TextEditingController hostController;
  final TextEditingController portController;
  final String? hostError;
  final String? portError;
  final bool submitting;
  final VoidCallback onSubmit;
  final ValueChanged<String> onHostChanged;
  final ValueChanged<String> onPortChanged;
  final VoidCallback onOpenWifiSettings;

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      key: const Key('manual-connection'),
      controller: manualController,
      tilePadding: EdgeInsets.zero,
      title: const Text('其他连接方式'),
      childrenPadding: const EdgeInsets.only(bottom: 12),
      children: [
        TextField(
          key: const Key('camera-host'),
          controller: hostController,
          keyboardType: TextInputType.url,
          autocorrect: false,
          onChanged: onHostChanged,
          decoration: InputDecoration(
            labelText: '相机 IP 地址',
            hintText: '192.168.122.1',
            errorText: hostError,
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const Key('camera-port'),
          controller: portController,
          keyboardType: TextInputType.number,
          onChanged: onPortChanged,
          decoration: InputDecoration(labelText: '端口', errorText: portError),
        ),
        const SizedBox(height: 10),
        Semantics(
          identifier: 'manual-connect',
          container: true,
          child: SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton(
              key: const Key('manual-connect'),
              onPressed: submitting ? null : onSubmit,
              child: Text(submitting ? '正在连接…' : '连接相机'),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Semantics(
          identifier: 'open-wifi-settings',
          container: true,
          child: SizedBox(
            width: double.infinity,
            height: 52,
            child: OutlinedButton.icon(
              onPressed: onOpenWifiSettings,
              icon: const Icon(Icons.settings, size: 19),
              label: const Text('打开 Wi-Fi 设置'),
            ),
          ),
        ),
      ],
    );
  }
}
