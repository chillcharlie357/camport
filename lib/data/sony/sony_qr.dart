/// Wi-Fi credentials decoded from a camera QR code.
///
/// [security] is `WPA`, `WEP`, or `nopass`. Only the credential store may
/// persist the decoded credentials.
final class CameraWifiCredential {
  const CameraWifiCredential({
    required this.ssid,
    required this.password,
    required this.security,
    this.hidden = false,
  });

  final String ssid;
  final String password;
  final String security;
  final bool hidden;

  bool get isOpen => security == 'nopass';
}

/// Decodes the QR payloads Sony cameras show for "Send to Smartphone", plus
/// the standard `WIFI:` payload used by some other cameras.
///
/// Sony's proprietary payload is colon-delimited with single-letter field
/// markers. The actual network SSID is rebuilt as `DIRECT-<prefix>:<name>`,
/// which is why this decoder exists instead of passing the raw QR text along.
final class CameraQrDecoder {
  CameraQrDecoder._();

  static CameraWifiCredential? decode(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;
    return _decodeSony(text) ?? _decodeStandardWifi(text);
  }

  static CameraWifiCredential? _decodeSony(String text) {
    final version = RegExp(r'^W(\d+):').firstMatch(text);
    if (version == null) return null;
    final versionNumber = int.tryParse(version.group(1)!);
    if (versionNumber == null || versionNumber < 1) return null;

    // Sony "Send to Smartphone" payloads are semicolon-delimited `KEY:VALUE`
    // pairs after the `W<n>:` prefix, e.g. `W1:S:7H;P:12345678;C:ZV-E10;`.
    // The Wi-Fi SSID is rebuilt as `DIRECT-<S>:<C>`.
    final fields = <String, String>{};
    for (final part in _splitWifiFields(text.substring(version.end))) {
      final colon = part.indexOf(':');
      if (colon <= 0 || colon + 1 >= part.length) continue;
      final key = part.substring(0, colon);
      final value = _unescape(part.substring(colon + 1));
      if (value.isNotEmpty) fields[key] = value;
    }

    final prefix = fields['S'];
    final name = fields['C'];
    final password = fields['P'];
    if (prefix == null ||
        prefix.isEmpty ||
        name == null ||
        name.isEmpty ||
        password == null ||
        password.isEmpty) {
      return null;
    }
    return CameraWifiCredential(
      ssid: 'DIRECT-$prefix:$name',
      password: password,
      security: 'WPA',
    );
  }

  static CameraWifiCredential? _decodeStandardWifi(String text) {
    if (!text.startsWith('WIFI:')) return null;
    String? ssid;
    String? password;
    var security = 'nopass';
    var hidden = false;
    for (final part in _splitWifiFields(text.substring(5))) {
      if (part.length < 2) continue;
      final key = part[0];
      final value = _unescape(part.substring(2));
      switch (key) {
        case 'S':
          ssid = value;
        case 'T':
          security = value == 'WPA' || value == 'WEP' ? value : 'nopass';
        case 'P':
          password = value;
        case 'H':
          final normalized = value.trim().toLowerCase();
          hidden = normalized == 'true' || normalized == '1';
      }
    }
    if (ssid == null || ssid.isEmpty) return null;
    if (security != 'nopass' && (password == null || password.isEmpty)) {
      return null;
    }
    return CameraWifiCredential(
      ssid: ssid,
      password: password ?? '',
      security: security,
      hidden: hidden,
    );
  }

  static List<String> _splitWifiFields(String text) {
    final fields = <String>[];
    final buffer = StringBuffer();
    var i = 0;
    while (i < text.length) {
      final char = text[i];
      if (char == r'\' && i + 1 < text.length) {
        buffer.write(char);
        buffer.write(text[i + 1]);
        i += 2;
      } else if (char == ';') {
        fields.add(buffer.toString());
        buffer.clear();
        i++;
      } else {
        buffer.write(char);
        i++;
      }
    }
    fields.add(buffer.toString());
    return fields;
  }

  static String _unescape(String value) {
    return value
        .replaceAll(r'\\', r'\')
        .replaceAll(r'\;', ';')
        .replaceAll(r'\,', ',')
        .replaceAll(r'\:', ':');
  }
}
