import 'package:camport/data/sony/sony_qr.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('CameraQrDecoder', () {
    test('decodes Sony Send-to-Smartphone payload into DIRECT SSID', () {
      final credential = CameraQrDecoder.decode('W1:S:7H;P:12345678;C:ZV-E10;');
      expect(credential, isNotNull);
      expect(credential!.ssid, 'DIRECT-7H:ZV-E10');
      expect(credential.password, '12345678');
      expect(credential.security, 'WPA');
      expect(credential.isOpen, isFalse);
    });

    test('keeps Sony payload with extra trailing fields', () {
      final credential = CameraQrDecoder.decode(
        'W1:S:ABCD;P:abcd1234;C:Alpha;M:ignore;',
      );
      expect(credential, isNotNull);
      expect(credential!.ssid, 'DIRECT-ABCD:Alpha');
      expect(credential.password, 'abcd1234');
      expect(credential.security, 'WPA');
    });

    test('decodes standard WIFI WPA payload', () {
      final credential = CameraQrDecoder.decode(
        'WIFI:S:MyCamera;T:WPA;P:secret1;;',
      );
      expect(credential, isNotNull);
      expect(credential!.ssid, 'MyCamera');
      expect(credential.password, 'secret1');
      expect(credential.security, 'WPA');
    });

    test('decodes standard WIFI open network', () {
      final credential = CameraQrDecoder.decode('WIFI:S:MyCamera;T:nopass;;');
      expect(credential, isNotNull);
      expect(credential!.ssid, 'MyCamera');
      expect(credential.security, 'nopass');
      expect(credential.isOpen, isTrue);
    });

    test('unescapes standard WIFI special characters', () {
      final credential = CameraQrDecoder.decode(
        r'WIFI:S:My\;Camera;T:WPA;P:p\:a\:ss;;',
      );
      expect(credential, isNotNull);
      expect(credential!.ssid, 'My;Camera');
      expect(credential.password, 'p:a:ss');
    });

    test('rejects empty, malformed, and passwordless-WPA payloads', () {
      expect(CameraQrDecoder.decode(''), isNull);
      expect(CameraQrDecoder.decode('   '), isNull);
      expect(CameraQrDecoder.decode('not-a-qr'), isNull);
      expect(CameraQrDecoder.decode('W1:S:7H;P:;C:Name;'), isNull);
      expect(CameraQrDecoder.decode('WIFI:S:Name;T:WPA;;'), isNull);
    });
  });
}
