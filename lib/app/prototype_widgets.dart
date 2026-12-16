import 'dart:math' as math;

import 'package:flutter/material.dart';

const _svgPaths = <String, String>{
  'options': 'M3 7h3m6 0h9M3 17h9m6 0h3M12 7a3 3 0 1 1-6 0 3 3 0 0 1 6 0M18 17a3 3 0 1 1-6 0 3 3 0 0 1 6 0',
  'saved': 'M6 4h12l3 5v11H3V9zM3 9h18M9 14l2 2 4-4',
  'back': 'M15 5l-7 7 7 7',
  'download': 'M12 3v12m-5-5 5 5 5-5M4 15v4q0 2 2 2h12q2 0 2-2v-4',
  'done': 'M4 12l5 5 11-11',
  'more': 'M5 12h.1M12 12h.1M19 12h.1',
  'info': 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0M12 11v5M12 7.5v.1',
  'check': 'M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0',
  'close': 'M6 6l12 12M18 6 6 18',
  'spin': 'M12 2a10 10 0 1 1-10 10',
  'cam': 'M3 6h4l2-3h6l2 3h4q1 0 1 1v12H2V7zM16 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0',
  'qr': 'M3 8V3h5m8 0h5v5M3 16v5h5m8 0h5v-5M7 7h3v3H7zM14 7h3v3h-3zM7 14h3v3H7zM14 14h1v1h-1zM17 17h.1',
  'wifi': 'M2 8q10-9 20 0M5 12q7-7 14 0M8 16q4-4 8 0M12 20h.1',
  'list': 'M9 6h12M9 12h12M9 18h12M3 6h1M3 12h1M3 18h1',
  'sync': 'M21 10a9 9 0 0 0-16-4L3 9m0-6v6h6m-6 5a9 9 0 0 0 16 4l2-3m0 6v-6h-6',
  'gallery': 'M3 3h7v7H3zM14 3h7v7h-7zM3 14h7v7H3zM14 14h7v7h-7z',
  'folder': 'M2 6v13h20V7H11L9 4H2z',
  'calendar': 'M3 5h18v16H3zM3 10h18M8 3v4m8-4v4M8 15h2m4 0h2',
  'pause': 'M8 5v14m8-14v14',
  'play': 'M6 4l13 8-13 8z',
  'minus': 'M5 12h14',
};

class PrototypePalette {
  const PrototypePalette({
    required this.dark,
    required this.background,
    required this.surface,
    required this.foreground,
    required this.dim,
    required this.line,
    required this.accent,
    required this.subtle,
    required this.primaryButton,
    required this.onPrimaryButton,
    required this.danger,
  });

  static const light = PrototypePalette(
    dark: false,
    background: Color(0xFFF3F5F7),
    surface: Color(0xFFFFFFFF),
    foreground: Color(0xFF1B2630),
    dim: Color(0xFF606D7C),
    line: Color(0xFFDDE2E8),
    accent: Color(0xFF32658E),
    subtle: Color(0xFFE7EFF6),
    primaryButton: Color(0xFF345F84),
    onPrimaryButton: Color(0xFFFFFFFF),
    danger: Color(0xFFB03932),
  );

  static const darkPalette = PrototypePalette(
    dark: true,
    background: Color(0xFF10151B),
    surface: Color(0xFF1D242C),
    foreground: Color(0xFFF3F5F7),
    dim: Color(0xFFA2A7AF),
    line: Color(0x21FFFFFF),
    accent: Color(0xFFA5D4FF),
    subtle: Color(0xFF213549),
    primaryButton: Color(0xFF345F84),
    onPrimaryButton: Color(0xFFFFFFFF),
    danger: Color(0xFFFF9996),
  );

  final bool dark;
  final Color background;
  final Color surface;
  final Color foreground;
  final Color dim;
  final Color line;
  final Color accent;
  final Color subtle;
  final Color primaryButton;
  final Color onPrimaryButton;
  final Color danger;
}

extension PrototypeContext on BuildContext {
  PrototypePalette get prototype => Theme.of(this).brightness == Brightness.dark
      ? PrototypePalette.darkPalette
      : PrototypePalette.light;
}

class PrototypeIcon extends StatelessWidget {
  const PrototypeIcon(
    this.name, {
    this.size = 23,
    this.width,
    this.height,
    this.color,
    super.key,
  });

  final String name;
  final double size;
  final double? width;
  final double? height;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final resolvedColor =
        color ?? IconTheme.of(context).color ?? context.prototype.foreground;
    final boxWidth = width ?? height ?? size;
    final boxHeight = height ?? width ?? size;
    return SizedBox(
      width: boxWidth,
      height: boxHeight,
      child: CustomPaint(
        painter: _PrototypeIconPainter(name: name, color: resolvedColor),
      ),
    );
  }
}

class _PrototypeIconPainter extends CustomPainter {
  const _PrototypeIconPainter({required this.name, required this.color});

  final String name;
  final Color color;

  static final Map<String, Path> _cache = <String, Path>{};

  @override
  void paint(Canvas canvas, Size size) {
    final scale = math.min(size.width, size.height) / 24;
    if (scale <= 0) return;
    final source = _svgPaths[name];
    if (source == null) return;
    final path = _cache.putIfAbsent(source, () => _parseSvgPath(source));
    final offset = Offset(
      (size.width - 24 * scale) / 2,
      (size.height - 24 * scale) / 2,
    );
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = name == 'more' ? 3.5 : 1.75
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.scale(scale);
    canvas.drawPath(path, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PrototypeIconPainter oldDelegate) =>
      oldDelegate.name != name || oldDelegate.color != color;
}

final _svgToken = RegExp(
  r'[MmLlHhVvQqAaCcSsTtZz]|[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?',
);

bool _isSvgCommand(String token) =>
    RegExp(r'^[MmLlHhVvQqAaCcSsTtZz]$').hasMatch(token);

Path _parseSvgPath(String source) {
  final tokens = _svgToken
      .allMatches(source)
      .map((match) => match.group(0)!)
      .toList(growable: false);
  final path = Path();
  var index = 0;
  var command = '';
  var currentX = 0.0;
  var currentY = 0.0;
  var subpathX = 0.0;
  var subpathY = 0.0;
  double? lastControlX;
  double? lastControlY;

  List<double>? readNumbers(int count) {
    if (index + count > tokens.length) return null;
    final values = <double>[];
    for (var offset = 0; offset < count; offset++) {
      final value = double.tryParse(tokens[index + offset]);
      if (value == null) return null;
      values.add(value);
    }
    return values;
  }

  while (index < tokens.length) {
    final token = tokens[index];
    if (_isSvgCommand(token)) {
      command = token;
      index++;
      if (command == 'Z' || command == 'z') {
        path.close();
        currentX = subpathX;
        currentY = subpathY;
        lastControlX = null;
        lastControlY = null;
        command = '';
        continue;
      }
    }
    if (command.isEmpty) {
      index++;
      continue;
    }

    final lower = command.toLowerCase();
    final relative = command == lower;
    final count = switch (lower) {
      'm' || 'l' || 't' => 2,
      'h' || 'v' => 1,
      'q' || 's' => 4,
      'c' => 6,
      'a' => 7,
      _ => 0,
    };
    final values = readNumbers(count);
    if (values == null) {
      command = '';
      index++;
      continue;
    }
    index += count;

    switch (lower) {
      case 'm':
        final x = values[0] + (relative ? currentX : 0);
        final y = values[1] + (relative ? currentY : 0);
        path.moveTo(x, y);
        currentX = x;
        currentY = y;
        subpathX = x;
        subpathY = y;
        command = relative ? 'l' : 'L';
        lastControlX = null;
        lastControlY = null;
      case 'l':
        final x = values[0] + (relative ? currentX : 0);
        final y = values[1] + (relative ? currentY : 0);
        path.lineTo(x, y);
        currentX = x;
        currentY = y;
        lastControlX = null;
        lastControlY = null;
      case 'h':
        final x = values[0] + (relative ? currentX : 0);
        path.lineTo(x, currentY);
        currentX = x;
        lastControlX = null;
        lastControlY = null;
      case 'v':
        final y = values[0] + (relative ? currentY : 0);
        path.lineTo(currentX, y);
        currentY = y;
        lastControlX = null;
        lastControlY = null;
      case 'q':
        final controlX = values[0] + (relative ? currentX : 0);
        final controlY = values[1] + (relative ? currentY : 0);
        final x = values[2] + (relative ? currentX : 0);
        final y = values[3] + (relative ? currentY : 0);
        path.quadraticBezierTo(controlX, controlY, x, y);
        lastControlX = controlX;
        lastControlY = controlY;
        currentX = x;
        currentY = y;
      case 't':
        final controlX = lastControlX == null
            ? currentX
            : currentX * 2 - lastControlX;
        final controlY = lastControlY == null
            ? currentY
            : currentY * 2 - lastControlY;
        final x = values[0] + (relative ? currentX : 0);
        final y = values[1] + (relative ? currentY : 0);
        path.quadraticBezierTo(controlX, controlY, x, y);
        lastControlX = controlX;
        lastControlY = controlY;
        currentX = x;
        currentY = y;
      case 'c':
        final control1X = values[0] + (relative ? currentX : 0);
        final control1Y = values[1] + (relative ? currentY : 0);
        final control2X = values[2] + (relative ? currentX : 0);
        final control2Y = values[3] + (relative ? currentY : 0);
        final x = values[4] + (relative ? currentX : 0);
        final y = values[5] + (relative ? currentY : 0);
        path.cubicTo(control1X, control1Y, control2X, control2Y, x, y);
        lastControlX = control2X;
        lastControlY = control2Y;
        currentX = x;
        currentY = y;
      case 's':
        final control1X = lastControlX == null
            ? currentX
            : currentX * 2 - lastControlX;
        final control1Y = lastControlY == null
            ? currentY
            : currentY * 2 - lastControlY;
        final control2X = values[0] + (relative ? currentX : 0);
        final control2Y = values[1] + (relative ? currentY : 0);
        final x = values[2] + (relative ? currentX : 0);
        final y = values[3] + (relative ? currentY : 0);
        path.cubicTo(control1X, control1Y, control2X, control2Y, x, y);
        lastControlX = control2X;
        lastControlY = control2Y;
        currentX = x;
        currentY = y;
      case 'a':
        final x = values[5] + (relative ? currentX : 0);
        final y = values[6] + (relative ? currentY : 0);
        _appendArc(
          path,
          currentX,
          currentY,
          values[0],
          values[1],
          values[2],
          values[3] != 0,
          values[4] != 0,
          x,
          y,
        );
        currentX = x;
        currentY = y;
        lastControlX = null;
        lastControlY = null;
    }
  }
  return path;
}

void _appendArc(
  Path path,
  double fromX,
  double fromY,
  double radiusX,
  double radiusY,
  double xAxisRotation,
  bool largeArc,
  bool sweep,
  double toX,
  double toY,
) {
  if (radiusX == 0 || radiusY == 0) {
    path.lineTo(toX, toY);
    return;
  }
  var rx = radiusX.abs();
  var ry = radiusY.abs();
  final phi = xAxisRotation * math.pi / 180;
  final cosPhi = math.cos(phi);
  final sinPhi = math.sin(phi);
  final dx = (fromX - toX) / 2;
  final dy = (fromY - toY) / 2;
  final x1p = cosPhi * dx + sinPhi * dy;
  final y1p = -sinPhi * dx + cosPhi * dy;
  final lambda = x1p * x1p / (rx * rx) + y1p * y1p / (ry * ry);
  if (lambda > 1) {
    final factor = math.sqrt(lambda);
    rx *= factor;
    ry *= factor;
  }
  final numerator =
      rx * rx * ry * ry - rx * rx * y1p * y1p - ry * ry * x1p * x1p;
  final denominator = rx * rx * y1p * y1p + ry * ry * x1p * x1p;
  var coefficient = denominator == 0
      ? 0.0
      : math.sqrt(math.max(0, numerator / denominator));
  if (largeArc == sweep) coefficient = -coefficient;
  final centerXp = coefficient * rx * y1p / ry;
  final centerYp = -coefficient * ry * x1p / rx;
  final centerX = cosPhi * centerXp - sinPhi * centerYp + (fromX + toX) / 2;
  final centerY = sinPhi * centerXp + cosPhi * centerYp + (fromY + toY) / 2;

  double vectorAngle(double ux, double uy, double vx, double vy) {
    final dot = ux * vx + uy * vy;
    final length = math.sqrt((ux * ux + uy * uy) * (vx * vx + vy * vy));
    final cosine = length == 0 ? 1.0 : (dot / length).clamp(-1.0, 1.0);
    final sign = ux * vy - uy * vx < 0 ? -1.0 : 1.0;
    return sign * math.acos(cosine);
  }

  final ux = (x1p - centerXp) / rx;
  final uy = (y1p - centerYp) / ry;
  final vx = (-x1p - centerXp) / rx;
  final vy = (-y1p - centerYp) / ry;
  final startAngle = vectorAngle(1, 0, ux, uy);
  var sweepAngle = vectorAngle(ux, uy, vx, vy);
  if (!sweep && sweepAngle > 0) sweepAngle -= 2 * math.pi;
  if (sweep && sweepAngle < 0) sweepAngle += 2 * math.pi;
  final segments = math.max(1, (sweepAngle.abs() / (math.pi / 2)).ceil());
  final segmentAngle = sweepAngle / segments;

  double ellipseX(double angle) =>
      centerX + rx * math.cos(angle) * cosPhi - ry * math.sin(angle) * sinPhi;
  double ellipseY(double angle) =>
      centerY + rx * math.cos(angle) * sinPhi + ry * math.sin(angle) * cosPhi;
  double derivativeX(double angle) =>
      -rx * math.sin(angle) * cosPhi - ry * math.cos(angle) * sinPhi;
  double derivativeY(double angle) =>
      -rx * math.sin(angle) * sinPhi + ry * math.cos(angle) * cosPhi;

  for (var segment = 0; segment < segments; segment++) {
    final start = startAngle + segment * segmentAngle;
    final end = start + segmentAngle;
    final alpha = 4 / 3 * math.tan(segmentAngle / 4);
    path.cubicTo(
      ellipseX(start) + alpha * derivativeX(start),
      ellipseY(start) + alpha * derivativeY(start),
      ellipseX(end) - alpha * derivativeX(end),
      ellipseY(end) - alpha * derivativeY(end),
      ellipseX(end),
      ellipseY(end),
    );
  }
}

class PrototypeCard extends StatelessWidget {
  const PrototypeCard({
    required this.child,
    this.padding = const EdgeInsets.all(15),
    this.margin = const EdgeInsets.only(bottom: 14),
    this.color,
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;
  final Color? color;

  @override
  Widget build(BuildContext context) => Container(
    margin: margin,
    padding: padding,
    decoration: BoxDecoration(
      color: color ?? context.prototype.surface,
      borderRadius: BorderRadius.circular(17),
    ),
    child: child,
  );
}
