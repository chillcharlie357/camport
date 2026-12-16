import '../models/camera_file.dart';
import '../models/camera_profile.dart';
import 'camera_adapter.dart';

/// The PTP session is reachable, but the camera has not exposed any storage.
/// Callers may retry once after the camera finishes entering transfer mode.
final class CameraStorageUnavailableException implements Exception {
  const CameraStorageUnavailableException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The expected camera Wi-Fi route is unavailable or the phone selected a
/// different network. The UI should ask for a fresh QR join before retrying.
final class CameraWifiUnavailableException implements Exception {
  const CameraWifiUnavailableException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The camera Wi-Fi cannot be joined automatically on this platform (for
/// example WEP networks on Android). The user must re-scan or join manually.
final class CameraWifiUnsupportedException implements Exception {
  const CameraWifiUnsupportedException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The saved camera has no usable Wi-Fi credential, so CamPort cannot request
/// its network. The user must re-scan the QR code or connect manually.
final class CameraCredentialUnavailableException implements Exception {
  const CameraCredentialUnavailableException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The camera that answered the connection is not the saved camera. The
/// gallery and transfer tasks for the saved camera must never be reused.
final class CameraIdentityMismatchException implements Exception {
  const CameraIdentityMismatchException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// A connected camera has its own protocol, source identity, and lifecycle.
/// The gallery and transfer queue operate through this boundary regardless of
/// camera brand. An implementation must reject downloads if the source changed.
abstract interface class CameraSession implements CameraAdapter {
  bool get connected;
  CameraProfile? get profile;
  String? get cacheNamespace;
  Future<CameraFile> describeFile(String fileId);
  void expectFile(String fileId, {String? sourceVersion, int? byteLength});
  Future<void> close();
}

/// Optional capability for sessions that can report an unintentional loss of
/// their underlying camera connection (for example camera sleep). Intentional
/// [CameraSession.close] calls must never invoke the handler.
abstract interface class CameraSessionLossListener {
  void setSessionLossHandler(void Function(Object error)? handler);
}
