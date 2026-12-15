/// Shooting and original-file metadata parsed from the current original's
/// JPEG/TIFF EXIF header. Every field is optional; missing or corrupt values
/// stay null so the preview can hide them instead of guessing.
final class PhotoExifMetadata {
  const PhotoExifMetadata({
    this.cameraMake,
    this.cameraModel,
    this.lensModel,
    this.capturedAt,
    this.orientation,
    this.focalLengthMm,
    this.apertureNumber,
    this.exposureTimeSeconds,
    this.iso,
    this.exposureMode,
    this.exposureCompensationEv,
    this.meteringMode,
    this.whiteBalance,
    this.flash,
    this.pixelWidth,
    this.pixelHeight,
    this.latitude,
    this.longitude,
  });

  final String? cameraMake;
  final String? cameraModel;
  final String? lensModel;
  final DateTime? capturedAt;
  final int? orientation;
  final double? focalLengthMm;
  final double? apertureNumber;
  final double? exposureTimeSeconds;
  final int? iso;
  final int? exposureMode;
  final double? exposureCompensationEv;
  final int? meteringMode;
  final int? whiteBalance;
  final int? flash;
  final int? pixelWidth;
  final int? pixelHeight;
  final double? latitude;
  final double? longitude;

  String? get cameraBodyLabel {
    final make = cameraMake?.trim();
    final model = cameraModel?.trim();
    if (make == null || make.isEmpty) {
      return model == null || model.isEmpty ? null : model;
    }
    if (model == null || model.isEmpty) return make;
    return model.toLowerCase().startsWith(make.toLowerCase())
        ? model
        : '$make $model';
  }

  String? get lensLabel {
    final model = lensModel?.trim();
    return model == null || model.isEmpty ? null : model;
  }

  String? get focalLengthLabel {
    final value = focalLengthMm;
    if (value == null || !value.isFinite || value <= 0) return null;
    return '${_formatNumber(value)} mm';
  }

  String? get apertureLabel {
    final value = apertureNumber;
    if (value == null || !value.isFinite || value <= 0) return null;
    return 'ƒ/${_formatNumber(value)}';
  }

  String? get exposureTimeLabel {
    final seconds = exposureTimeSeconds;
    if (seconds == null || !seconds.isFinite || seconds <= 0) return null;
    if (seconds < 1) {
      final reciprocal = 1 / seconds;
      if (reciprocal >= 2) return '1/${reciprocal.round()} s';
    }
    return '${_formatNumber(seconds)} s';
  }

  String? get isoLabel {
    final value = iso;
    if (value == null || value <= 0) return null;
    return 'ISO $value';
  }

  List<String> get exposureSummaryLabels => [
    ?focalLengthLabel,
    ?apertureLabel,
    ?exposureTimeLabel,
    ?isoLabel,
  ];

  String? get exposureCompensationLabel {
    final value = exposureCompensationEv;
    if (value == null || !value.isFinite) return null;
    if (value.abs() < 0.05) return '0 EV';
    final tenths = (value * 10).round();
    final magnitude = (tenths.abs() / 10).toStringAsFixed(1);
    return '${tenths < 0 ? '−' : '+'}$magnitude EV';
  }

  String? get exposureModeLabel => switch (exposureMode) {
    1 => '手动',
    2 => '程序自动',
    3 => '光圈优先',
    4 => '快门优先',
    5 => '创意程序',
    6 => '运动模式',
    7 => '人像模式',
    8 => '风景模式',
    _ => null,
  };

  String? get meteringModeLabel => switch (meteringMode) {
    1 => '平均测光',
    2 => '中央重点测光',
    3 => '点测光',
    4 => '多点测光',
    5 => '多重测光',
    6 => '局部测光',
    _ => null,
  };

  String? get whiteBalanceLabel => switch (whiteBalance) {
    0 => '自动',
    1 => '手动',
    _ => null,
  };

  String? get flashLabel {
    final value = flash;
    if (value == null) return null;
    if (value == 0) return '未闪光';
    if (value == 0x20) return '无闪光功能';
    final fired = value & 0x01 == 0x01;
    final mode = (value >> 3) & 0x03;
    if (mode == 0x02) return '关闭闪光';
    if (mode == 0x03) return fired ? '自动闪光' : '未闪光';
    return fired ? '闪光' : null;
  }

  String? get resolutionLabel {
    final width = pixelWidth;
    final height = pixelHeight;
    if (width == null || height == null || width <= 0 || height <= 0) {
      return null;
    }
    return '$width × $height';
  }

  String? get pixelCountLabel {
    final width = pixelWidth;
    final height = pixelHeight;
    if (width == null || height == null || width <= 0 || height <= 0) {
      return null;
    }
    final pixels = width * height;
    final wan = pixels / 10000;
    if (wan >= 100) return '${wan.round()} 万像素';
    if (wan >= 1) return '${_formatNumber(wan)} 万像素';
    return '$pixels 像素';
  }

  String? get aspectRatioLabel {
    final width = pixelWidth;
    final height = pixelHeight;
    if (width == null || height == null || width <= 0 || height <= 0) {
      return null;
    }
    final divisor = _gcd(width, height);
    return '${width ~/ divisor} : ${height ~/ divisor}';
  }

  String? get gpsLabel {
    final lat = latitude;
    final lon = longitude;
    if (lat == null ||
        lon == null ||
        !lat.isFinite ||
        !lon.isFinite ||
        lat < -90 ||
        lat > 90 ||
        lon < -180 ||
        lon > 180) {
      return null;
    }
    return '${lat.abs().toStringAsFixed(4)}° ${lat < 0 ? 'S' : 'N'}, '
        '${lon.abs().toStringAsFixed(4)}° ${lon < 0 ? 'W' : 'E'}';
  }
}

String _formatNumber(double value, {int decimals = 1}) {
  final fixed = value.toStringAsFixed(decimals);
  return fixed.replaceFirst(RegExp(r'\.?0+$'), '');
}

int _gcd(int a, int b) {
  var x = a.abs();
  var y = b.abs();
  while (y != 0) {
    final remainder = x % y;
    x = y;
    y = remainder;
  }
  return x == 0 ? 1 : x;
}
