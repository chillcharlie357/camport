import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../data/sony/sony_qr.dart';

/// Full-screen camera scanner that resolves the camera's Wi-Fi QR payload.
///
/// Pops with a [CameraWifiCredential] on success, or `null` when cancelled.
class QrScanScreen extends StatefulWidget {
  const QrScanScreen({super.key});

  @override
  State<QrScanScreen> createState() => _QrScanScreenState();
}

class _QrScanScreenState extends State<QrScanScreen> {
  final MobileScannerController _controller = MobileScannerController();
  String? _handled;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue;
      if (raw == null || raw.isEmpty) continue;
      if (_handled == raw) continue;
      _handled = raw;
      debugPrint(
        'CamPort QR raw(redacted): ${raw.replaceAll(RegExp(r'P:[^;:\\s]*'), 'P:***')}',
      );

      final credential = CameraQrDecoder.decode(raw);
      if (credential == null) {
        debugPrint('CamPort QR decode: null (len=${raw.length})');
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('无法识别；请对准相机屏幕上的连接二维码')));
        unawaited(
          Future<void>.delayed(const Duration(milliseconds: 1200), () {
            if (mounted) _handled = null;
          }),
        );
        continue;
      }
      debugPrint(
        'CamPort QR decode: ssid=${credential.ssid} sec=${credential.security}',
      );
      Navigator.of(context).pop(credential);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        title: const Text('扫码连接相机'),
      ),
      body: MobileScanner(
        controller: _controller,
        onDetect: _onDetect,
        errorBuilder: (context, error) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.no_photography_outlined,
                  color: Colors.white70,
                  size: 40,
                ),
                const SizedBox(height: 12),
                const Text(
                  '无法启动相机',
                  style: TextStyle(color: Colors.white, fontSize: 16),
                ),
                const SizedBox(height: 8),
                Text(
                  '请允许相机权限，或返回后手动输入相机 Wi-Fi 与 IP。',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white.withValues(alpha: 0.8)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
