import 'package:flutter/services.dart';

import '../domain/ports/camera_credential_store.dart';

final class MethodChannelCameraCredentialStore
    implements CameraCredentialStore {
  const MethodChannelCameraCredentialStore();

  static const _channel = MethodChannel('camport/camera_credentials');

  Future<T?> _invoke<T>(
    String method,
    String profileId, [
    String? secret,
  ]) async {
    try {
      return await _channel.invokeMethod<T>(method, {
        'profileId': profileId,
        'secret': ?secret,
      });
    } catch (_) {
      throw StateError('无法访问相机凭证库');
    }
  }

  @override
  Future<void> saveSecret(String profileId, String secret) =>
      _invoke<void>('saveSecret', profileId, secret);

  @override
  Future<String?> readSecret(String profileId) =>
      _invoke<String>('readSecret', profileId);

  @override
  Future<void> deleteSecret(String profileId) =>
      _invoke<void>('deleteSecret', profileId);
}
