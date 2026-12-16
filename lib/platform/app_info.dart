import 'package:flutter/services.dart';

final class AppInfo {
  const AppInfo();

  static const _channel = MethodChannel('camport/app_info');

  Future<String> version() async {
    final raw = await _channel.invokeMethod<String>('version');
    final version = raw?.trim();
    if (version == null || version.isEmpty) {
      throw const FormatException('App version unavailable');
    }
    return version;
  }
}
