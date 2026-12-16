import 'dart:async';

import 'package:flutter/services.dart';

enum BackgroundTransferEvent {
  pauseRequested,
  resumeRequested,
  budgetExpired,
  networkLost,
}

/// Protects the existing Dart transfer runner; never starts or queues downloads.
///
/// Use one bridge per channel. The application runner must listen to [events],
/// persist/pause work on interruption, and call [stop] in its finally block.
class TransferBackground {
  TransferBackground({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('camport/transfer_background') {
    _channel.setMethodCallHandler(_handleCall);
  }

  static final instance = TransferBackground();

  final MethodChannel _channel;
  final _events = StreamController<BackgroundTransferEvent>.broadcast();
  final _networkRoutes = StreamController<Map<String, Object?>>.broadcast();
  final _networkLosses = StreamController<int>.broadcast();
  bool _disposed = false;

  Stream<BackgroundTransferEvent> get events => _events.stream;
  Stream<Map<String, Object?>> get networkRoutes => _networkRoutes.stream;
  Stream<int> get networkLosses => _networkLosses.stream;

  /// Android's notification visibility after start. Other platforms may omit it.
  bool? get notificationsEnabled => _notificationsEnabled;
  bool? _notificationsEnabled;
  String? get notificationStatus => _notificationStatus;
  String? _notificationStatus;
  String? get statusMessage => _statusMessage;
  String? _statusMessage;

  Future<void> start({required int pendingFiles}) async {
    if (pendingFiles <= 0) {
      throw ArgumentError.value(
        pendingFiles,
        'pendingFiles',
        'Must be positive',
      );
    }
    _notificationsEnabled = null;
    _notificationStatus = null;
    _statusMessage = null;
    final result = await _invoke<Object?>('start', {
      'pendingFiles': pendingFiles,
    });
    if (result is Map) {
      _notificationsEnabled = result['notificationsEnabled'] as bool?;
      _notificationStatus = result['notificationStatus'] as String?;
      _statusMessage = result['message'] as String?;
    }
  }

  Future<void> update({
    required String filename,
    required int bytes,
    int? total,
  }) async {
    if (filename.trim().isEmpty || bytes < 0 || (total != null && total < 0)) {
      throw ArgumentError(
        'A filename and nonnegative byte counts are required',
      );
    }
    await _invoke<void>('update', {
      'filename': filename,
      'bytes': bytes,
      'total': total,
    });
  }

  Future<void> stop() => _invoke<void>('stop');

  /// Pins future process sockets/DNS to the current Wi-Fi, including camera APs
  /// without internet. Call before opening the PTP/IP session and check connected.
  /// An optional host is the IPv4 gateway, not proof of a compatible camera.
  String? _expectedHost;
  String? _expectedSsid;
  bool _expectedHidden = false;

  /// Supplies the camera identity the next [prepareNetwork] call must match.
  /// The native layer refuses to bind an unrelated Wi-Fi.
  void configureCameraNetwork({
    String? expectedHost,
    String? expectedSsid,
    bool expectedHidden = false,
  }) {
    _expectedHost = expectedHost;
    _expectedSsid = expectedSsid;
    _expectedHidden = expectedHidden;
  }

  Future<Map<String, Object?>> prepareNetwork() async {
    final result = await _invoke<Object?>('prepareNetwork', {
      'expectedHost': ?_expectedHost,
      'expectedSsid': ?_expectedSsid,
      'expectedHidden': _expectedHidden,
    });
    return _parseNetworkResult(
      result,
      'Invalid background transfer network response',
    );
  }

  /// Records which foreground camera pages currently need the camera route.
  /// Platforms that do not isolate the route may ignore this signal.
  ///
  /// When activating an already-known route, Android may return the resulting
  /// route description (or `null` when there is nothing to rebind).
  Future<Map<String, Object?>?> setCameraRouteActive(bool active) async {
    try {
      final result = await _invoke<Object?>('setCameraRouteActive', {
        'active': active,
        if (active) ...{
          'expectedHost': ?_expectedHost,
          'expectedSsid': ?_expectedSsid,
          'expectedHidden': _expectedHidden,
        },
      });
      if (result is Map) {
        return _parseNetworkResult(
          result,
          'Invalid setCameraRouteActive response',
        );
      }
      return null;
    } on UnsupportedError {
      return null;
    }
  }

  /// Disconnect only after the runner has stopped; Android rejects active work.
  Future<void> releaseNetwork() {
    _expectedHost = null;
    _expectedSsid = null;
    _expectedHidden = false;
    return _invoke<void>('releaseNetwork');
  }

  Future<bool> localOnlyConcurrencySupported() async {
    try {
      return await _invoke<bool>('localOnlyConcurrencySupported') ?? false;
    } on UnsupportedError {
      return false;
    }
  }

  Future<void> openWifiSettings() => _invoke<void>('openWifiSettings');

  /// Joins a camera Wi-Fi network from QR credentials, on platforms that
  /// support app-driven connection (Android). Other platforms report a clear
  /// message pointing the user to manual Wi-Fi setup.
  ///
  /// [security] is `WPA`, `WEP`, or `nopass`.
  Future<Map<String, Object?>> joinCameraWifi({
    required String ssid,
    required String password,
    required String security,
    bool hidden = false,
  }) async {
    if (ssid.trim().isEmpty) {
      throw ArgumentError('SSID must not be empty');
    }
    if (security != 'nopass' && password.isEmpty) {
      throw ArgumentError('Password must not be empty');
    }
    final result = await _invoke<Object?>('joinCameraWifi', {
      'ssid': ssid,
      'password': password,
      'security': security,
      'hidden': hidden,
    });
    return _parseNetworkResult(result, 'Invalid joinCameraWifi response');
  }

  Map<String, Object?> _parseNetworkResult(Object? result, String message) {
    if (result is! Map || result['connected'] is! bool) {
      throw FormatException(message);
    }
    if (result['message'] != null && result['message'] is! String) {
      throw FormatException(message);
    }
    if (result['host'] != null && result['host'] is! String) {
      throw FormatException(message);
    }
    for (final key in const [
      'originalWifiRetained',
      'localOnlyConcurrency',
      'fallback',
      'internetAvailable',
      'restoreFailed',
    ]) {
      final value = result[key];
      if (value != null && value is! bool) throw FormatException(message);
    }
    for (final key in const ['routeMode', 'reason']) {
      final value = result[key];
      if (value != null && value is! String) throw FormatException(message);
    }
    final routeToken = result['routeToken'];
    if (routeToken != null && (routeToken is! int || routeToken < 0)) {
      throw FormatException(message);
    }
    return Map<String, Object?>.from(result);
  }

  Future<T?> _invoke<T>(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    if (_disposed) throw StateError('TransferBackground has been disposed');
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      throw UnsupportedError(
        'Background transfer protection is not available on this platform '
        '(camport/transfer_background.$method).',
      );
    }
  }

  Future<void> _handleCall(MethodCall call) async {
    if (call.method == 'networkStatus') {
      final route = _parseNetworkResult(
        call.arguments,
        'Invalid background transfer network status',
      );
      if (!_disposed) _networkRoutes.add(route);
      return;
    }
    if (call.method != 'event') {
      throw MissingPluginException(
        'Unknown background transfer callback: ${call.method}',
      );
    }
    if (call.arguments case final Map<Object?, Object?> payload) {
      if (payload['event'] == 'networkLost') {
        final token = payload['routeToken'];
        if (token == null) {
          if (!_disposed) {
            _events.add(BackgroundTransferEvent.networkLost);
          }
        } else if (token is! int || token < 0) {
          throw const FormatException(
            'Invalid background transfer network loss',
          );
        } else if (!_disposed) {
          _networkLosses.add(token);
        }
      }
      return;
    }
    for (final event in BackgroundTransferEvent.values) {
      if (call.arguments == event.name) {
        if (!_disposed) _events.add(event);
        return;
      }
    }
  }

  /// Detaches the bridge, not the native transfer. Stop the runner first.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _channel.setMethodCallHandler(null);
    await _events.close();
    await _networkRoutes.close();
    await _networkLosses.close();
  }
}
