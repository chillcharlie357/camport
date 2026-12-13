import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/app_runtime.dart';
import '../../app/app_theme.dart';
import '../../data/sony/sony_discovery.dart';
import '../../data/sony/sony_qr.dart';
import '../../domain/models/camera_profile.dart';
import '../../domain/ports/camera_session.dart';
import '../gallery/gallery_screen.dart';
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
    this.scanQr,
    super.key,
  });

  final AppRuntime runtime;

  /// Opens the QR scanner as soon as the screen appears.
  final bool scanOnOpen;

  /// Replaces the platform scanner at the UI boundary in tests.
  final Future<CameraWifiCredential?> Function(BuildContext context)? scanQr;

  @override
  State<ConnectScreen> createState() => _ConnectScreenState();
}

enum _ConnectionStage { joiningWifi, searching, connecting }

enum _ConnectionFailureKind { wifi, notFound, handshake, connection, identity }

class _ConnectScreenState extends State<ConnectScreen> {
  final _hostController = TextEditingController();
  final _portController = TextEditingController(text: '15740');
  String? _hostError;
  String? _portError;
  String? _sessionError;
  bool _submitting = false;
  int _operation = 0;

  bool _leaving = false;
  _ConnectionStage? _stage;
  _ConnectionFailureKind? _failureKind;
  CameraProfile? _retryProfile;
  bool _savedRetry = false;

  AppRuntime get runtime => widget.runtime;

  @override
  void initState() {
    super.initState();
    if (widget.scanOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _scanQr());
    }
  }

  bool _current(int operation) => mounted && operation == _operation;

  void _leave() {
    if (_leaving) return;
    _leaving = true;
    ++_operation;
    if (!runtime.connected) {
      unawaited(
        runtime.cancelConnection().catchError((Object error) {
          assert(
            devLog(() => 'CamPort flow: camera route cleanup failed: $error'),
          );
        }),
      );
    }
  }

  @override
  void dispose() {
    _leave();
    _hostController.dispose();
    _portController.dispose();
    super.dispose();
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

  Future<void> _submit() async {
    if (_submitting || runtime.connecting || !_validate()) return;
    final endpoint = SonyCameraEndpoint.manual(
      _hostController.text.trim(),
      port: int.parse(_portController.text.trim()),
    );
    await _connectProfile(endpoint.toProfile());
  }

  Future<void> _search() async {
    if (_submitting || runtime.discovering || runtime.connecting) {
      return;
    }
    final operation = ++_operation;
    setState(() {
      _submitting = true;
      _stage = _ConnectionStage.searching;
      _failureKind = null;
      _retryProfile = null;
      _savedRetry = false;
      _sessionError = null;
    });
    assert(devLog(() => 'CamPort flow: discovery started source=wifi-search'));
    try {
      await runtime.search();
      if (!_current(operation)) return;
      if (runtime.error != null || runtime.endpoints.isEmpty) {
        assert(devLog(() => 'CamPort flow: discovery ended without a camera'));
        setState(() {
          _stage = null;
          _failureKind = runtime.error is CameraWifiUnavailableException
              ? _ConnectionFailureKind.wifi
              : _ConnectionFailureKind.notFound;
          _sessionError = runtime.error?.toString();
        });
      } else if (runtime.endpoints.length == 1) {
        final endpoint = runtime.endpoints.single;
        assert(
          devLog(
            () =>
                'CamPort flow: one camera found; auto-connect host=${endpoint.connectionConfiguration['host'] ?? 'unknown'}',
          ),
        );
        await _connectProfile(endpoint, alreadyBusy: true, discovered: true);
      } else {
        assert(
          devLog(
            () =>
                'CamPort flow: ${runtime.endpoints.length} cameras found; awaiting selection',
          ),
        );
        setState(() => _stage = null);
      }
    } catch (error) {
      assert(devLog(() => 'CamPort flow: discovery failed: $error'));
      if (_current(operation)) {
        setState(() {
          _stage = null;
          _failureKind = error is CameraWifiUnavailableException
              ? _ConnectionFailureKind.wifi
              : _ConnectionFailureKind.notFound;
          _sessionError = error.toString();
        });
      }
    } finally {
      if (_current(operation)) {
        setState(() {
          _submitting = false;
          if (runtime.connected || _stage == _ConnectionStage.searching) {
            _stage = null;
          }
        });
      }
    }
  }

  Future<void> _scanQr() async {
    if (!mounted ||
        _leaving ||
        _submitting ||
        runtime.connectionStage != null ||
        runtime.joiningWifi ||
        runtime.discovering ||
        runtime.connecting) {
      return;
    }
    final operation = ++_operation;
    setState(() => _submitting = true);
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
        _savedRetry = false;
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
        setState(() {
          _stage = null;
          _failureKind =
              error is CameraWifiUnavailableException ||
                  runtime.failedConnectionStage ==
                      CameraConnectionStage.joiningWifi
              ? _ConnectionFailureKind.wifi
              : runtime.failedConnectionStage == CameraConnectionStage.searching
              ? _ConnectionFailureKind.notFound
              : _ConnectionFailureKind.handshake;
          if (_failureKind == _ConnectionFailureKind.handshake &&
              runtime.endpoints.length == 1) {
            _retryProfile = runtime.endpoints.single;
          }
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
    await _connectProfile(endpoint, discovered: true);
  }

  Future<void> _connectProfile(
    CameraProfile profile, {
    bool alreadyBusy = false,
    bool discovered = false,
  }) async {
    if ((!alreadyBusy && _submitting) || runtime.connecting) return;
    final operation = alreadyBusy ? _operation : ++_operation;
    if (!alreadyBusy) setState(() => _submitting = true);
    setState(() {
      _stage = _ConnectionStage.connecting;
      _failureKind = null;
      _retryProfile = profile;
      _savedRetry = false;
      _sessionError = null;
    });
    assert(
      devLog(
        () =>
            'CamPort flow: PTP connect started host=${profile.connectionConfiguration['host'] ?? 'unknown'} port=${profile.connectionConfiguration['port'] ?? '15740'} model=${profile.model ?? 'unknown'}',
      ),
    );
    try {
      await runtime.connectProfile(profile);
      assert(
        devLog(
          () =>
              'CamPort flow: PTP connect succeeded model=${runtime.profile?.model ?? runtime.profile?.displayName ?? 'unknown'}',
        ),
      );
      if (_current(operation)) _openGallery();
    } catch (error, stackTrace) {
      assert(
        devLog(() => 'CamPort flow: PTP connect failed: $error\n$stackTrace'),
      );
      if (_current(operation)) {
        setState(() {
          _stage = null;
          _failureKind = error is CameraWifiUnavailableException
              ? _ConnectionFailureKind.wifi
              : discovered
              ? _ConnectionFailureKind.handshake
              : _ConnectionFailureKind.connection;
          if (error is CameraWifiUnavailableException) _retryProfile = null;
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
        runtime.connecting ||
        runtime.connectionStage != null ||
        runtime.discovering ||
        runtime.joiningWifi) {
      return;
    }
    final operation = ++_operation;
    setState(() {
      _submitting = true;
      _stage = null;
      _failureKind = null;
      _retryProfile = saved;
      _savedRetry = true;
      _sessionError = null;
    });
    assert(
      devLog(
        () => 'CamPort flow: saved-camera reconnect started id=${saved.id}',
      ),
    );
    try {
      await runtime.connectSaved(saved);
      if (_current(operation)) _openGallery();
    } catch (error) {
      assert(
        devLog(() => 'CamPort flow: saved-camera reconnect failed: $error'),
      );
      if (_current(operation)) {
        setState(() {
          _stage = null;
          _failureKind =
              error is CameraCredentialUnavailableException ||
                  error is CameraWifiUnavailableException ||
                  runtime.failedConnectionStage ==
                      CameraConnectionStage.joiningWifi
              ? _ConnectionFailureKind.wifi
              : error is CameraIdentityMismatchException
              ? _ConnectionFailureKind.identity
              : runtime.failedConnectionStage == CameraConnectionStage.searching
              ? _ConnectionFailureKind.notFound
              : _ConnectionFailureKind.connection;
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

  Future<void> _retryConnection() async {
    final retryProfile =
        runtime.failedConnectionStage == CameraConnectionStage.connecting &&
            _failureKind == null
        ? runtime.lastProfile
        : _retryProfile;
    if (_failureKind == _ConnectionFailureKind.wifi ||
        _failureKind == _ConnectionFailureKind.identity) {
      await _scanQr();
    } else if (_savedRetry && _retryProfile != null) {
      await _connectSaved(_retryProfile!);
    } else if (retryProfile != null) {
      await _connectProfile(retryProfile, discovered: true);
    } else {
      await _search();
    }
  }

  Future<void> _cancelConnection() async {
    final operation = ++_operation;
    setState(() {
      _submitting = false;
      _stage = null;
      _failureKind = null;
      _sessionError = null;
    });
    try {
      await runtime.cancelConnection();
    } catch (error) {
      if (_current(operation)) setState(() => _sessionError = error.toString());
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
    final profile = runtime.profile;
    if (profile == null) return;
    assert(
      devLog(
        () =>
            'CamPort flow: opening gallery camera=${profile.displayName} id=${profile.id}',
      ),
    );
    unawaited(
      Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => GalleryScreen(
            adapter: runtime.galleryAdapter(profile.id),
            cameraName: profile.displayName,
            cameraId: profile.id,
            diskCache: runtime.thumbnailNamespace == null
                ? null
                : runtime.cache,
            cacheNamespace: runtime.thumbnailNamespace,
            onImport: (files, target) =>
                runtime.importFiles(profile.id, files, target: target),
            onImportForView: (files) =>
                runtime.importForPreview(profile.id, files),
            onReadSavedPhoto: runtime.readSavedPhoto,
            resolveDestination: runtime.importDestination,
            hasSharedStorage: runtime.hasSharedStorage,
            onOpenQueue: _openQueue,
            activity: runtime,
            isTransferring: () => runtime.queue.isRunning,
            isConnected: () =>
                runtime.connected && runtime.profile?.id == profile.id,
            connectionEpoch: () => runtime.connectionEpoch,
          ),
        ),
      ),
    );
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
        final busy = _submitting || runtime.connecting || qrStage != null;
        final routeFailure =
            !runtime.connected &&
            runtime.connectionStage == null &&
            runtime.error is CameraWifiUnavailableException;
        final reconnectFailure =
            _failureKind == null &&
            runtime.failedConnectionStage == CameraConnectionStage.connecting &&
            runtime.error != null;
        final failureKind = routeFailure
            ? _ConnectionFailureKind.wifi
            : reconnectFailure
            ? _ConnectionFailureKind.connection
            : _failureKind;
        final failureMessage = routeFailure || reconnectFailure
            ? runtime.error.toString()
            : _sessionError;
        return Scaffold(
          appBar: AppBar(title: const Text('连接相机')),
          body: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (runtime.connected)
                        _StatusCard(
                          runtime: runtime,
                          onDisconnect: _disconnect,
                          onCancelConnection: _cancelConnection,
                          onOpenGallery: _openGallery,
                          onOpenQueue: _openQueue,
                        )
                      else if (visibleStage != null && !routeFailure)
                        _ConnectionProgressCard(
                          stage: visibleStage,
                          attempt: qrStage == null
                              ? 1
                              : runtime.connectionAttempt,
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
                          onRetry:
                              routeFailure ||
                                  failureKind == _ConnectionFailureKind.identity
                              ? _scanQr
                              : _retryConnection,
                          onScan: _scanQr,
                          onOpenWifiSettings:
                              runtime.background.openWifiSettings,
                        )
                      else
                        _ScanSection(
                          submitting: busy,
                          onScan: _scanQr,
                          onSearch: _search,
                        ),
                      if (!runtime.connected &&
                          runtime.savedProfiles.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        _SavedCamerasSection(
                          profiles: runtime.savedProfiles,
                          busy: busy,
                          onConnect: _connectSaved,
                          onForget: _forgetProfile,
                        ),
                      ],
                      const SizedBox(height: 20),
                      _ManualSection(
                        hostController: _hostController,
                        portController: _portController,
                        hostError: _hostError,
                        portError: _portError,
                        submitting: busy,
                        onSubmit: _submit,
                        onOpenWifiSettings: runtime.background.openWifiSettings,
                      ),
                    ],
                  ),
                ),
              ),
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(
          Icons.photo_camera_outlined,
          size: 46,
          color: AppTheme.accent,
        ),
        const SizedBox(height: 22),
        Text('连接你的相机', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 6),
        Text('扫描相机屏幕上的二维码', style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: 20),
        SizedBox(
          width: double.infinity,
          height: 52,
          child: FilledButton.icon(
            key: const Key('scan-connect'),
            onPressed: submitting ? null : onScan,
            icon: const Icon(Icons.qr_code_scanner, size: 20),
            label: const Text('扫描相机二维码'),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: TextButton(
            onPressed: submitting ? null : onSearch,
            child: const Text('已经连接相机 Wi-Fi？  搜索相机'),
          ),
        ),
      ],
    );
  }
}

class _ConnectionProgressCard extends StatelessWidget {
  const _ConnectionProgressCard({
    required this.stage,
    required this.attempt,
    required this.onCancel,
  });

  final _ConnectionStage stage;
  final int attempt;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final activeStep = switch (stage) {
      _ConnectionStage.joiningWifi => 1,
      _ConnectionStage.searching => 2,
      _ConnectionStage.connecting => 3,
    };
    final title = switch (stage) {
      _ConnectionStage.joiningWifi => '正在连接相机 Wi-Fi',
      _ConnectionStage.searching => '正在查找相机',
      _ConnectionStage.connecting => '正在连接相机',
    };
    final subtitle = switch (stage) {
      _ConnectionStage.joiningWifi => '等待系统完成网络连接',
      _ConnectionStage.searching => '相机 Wi-Fi 已连接',
      _ConnectionStage.connecting => '已找到相机，正在读取相机信息',
    };
    const steps = ['读取二维码', '连接相机 Wi-Fi', '找到相机', '读取相机信息'];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.wifi, color: AppTheme.accent),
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
              child: TextButton(onPressed: onCancel, child: const Text('取消连接')),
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
    final color = complete || active
        ? AppTheme.accent
        : Theme.of(context).colorScheme.outlineVariant;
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
    required this.onRetry,
    required this.onScan,
    required this.onOpenWifiSettings,
  });

  final _ConnectionFailureKind kind;
  final String? message;
  final bool submitting;
  final VoidCallback onRetry;
  final VoidCallback onScan;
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
      _ConnectionFailureKind.wifi => '请允许系统连接相机网络，再重新扫码。',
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
            SizedBox(
              width: double.infinity,
              height: 50,
              child: FilledButton(
                onPressed: submitting ? null : onRetry,
                child: Text(
                  submitting
                      ? '正在连接…'
                      : kind == _ConnectionFailureKind.wifi
                      ? '重新扫码'
                      : kind == _ConnectionFailureKind.identity
                      ? '重新扫码'
                      : kind == _ConnectionFailureKind.handshake ||
                            kind == _ConnectionFailureKind.connection
                      ? '重试连接'
                      : '重新搜索',
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: submitting ? null : onScan,
                    child: const Text('重新扫码'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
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
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.photo_camera_outlined, color: AppTheme.accent),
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
                  TextButton(
                    onPressed: onCancelConnection,
                    child: const Text('取消连接'),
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
                  FilledButton(
                    onPressed: onOpenGallery,
                    child: const Text('浏览图库'),
                  ),
                  OutlinedButton(
                    onPressed: onOpenQueue,
                    child: const Text('导入队列'),
                  ),
                  TextButton(
                    onPressed: onDisconnect,
                    child: const Text('断开连接'),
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
    return Semantics(
      label: '相机已连接',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: AppTheme.raisedSurface,
          borderRadius: BorderRadius.circular(100),
          border: Border.all(color: AppTheme.line),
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
        SizedBox(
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
        if (runtime.endpoints.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final endpoint in runtime.endpoints)
            ListTile(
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
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                leading: const Icon(Icons.photo_camera_outlined),
                title: Text(saved.displayName),
                subtitle: Text(saved.connectionConfiguration['host'] ?? '地址未知'),
                trailing: IconButton(
                  tooltip: '忘记 ${saved.displayName}',
                  onPressed: busy ? null : () => onForget(saved),
                  icon: const Icon(Icons.delete_outline),
                ),
                onTap: busy ? null : () => onConnect(saved),
              ),
          ],
        ),
      ),
    );
  }
}

class _ManualSection extends StatelessWidget {
  const _ManualSection({
    required this.hostController,
    required this.portController,
    required this.hostError,
    required this.portError,
    required this.submitting,
    required this.onSubmit,
    required this.onOpenWifiSettings,
  });

  final TextEditingController hostController;
  final TextEditingController portController;
  final String? hostError;
  final String? portError;
  final bool submitting;
  final VoidCallback onSubmit;
  final VoidCallback onOpenWifiSettings;

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      key: const Key('manual-connection'),
      tilePadding: EdgeInsets.zero,
      title: const Text('其他连接方式'),
      childrenPadding: const EdgeInsets.only(bottom: 12),
      children: [
        TextField(
          key: const Key('camera-host'),
          controller: hostController,
          keyboardType: TextInputType.url,
          autocorrect: false,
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
          decoration: InputDecoration(labelText: '端口', errorText: portError),
        ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          height: 52,
          child: FilledButton(
            key: const Key('manual-connect'),
            onPressed: submitting ? null : onSubmit,
            child: Text(submitting ? '正在连接…' : '连接相机'),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          height: 52,
          child: OutlinedButton.icon(
            onPressed: onOpenWifiSettings,
            icon: const Icon(Icons.settings, size: 19),
            label: const Text('打开 Wi-Fi 设置'),
          ),
        ),
      ],
    );
  }
}
