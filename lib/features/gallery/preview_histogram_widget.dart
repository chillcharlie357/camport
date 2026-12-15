import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'preview_histogram.dart';
import 'preview_service.dart';

const ValueKey<String> previewHistogramSectionKey = ValueKey(
  'photo-preview-histogram-section',
);
const ValueKey<String> previewHistogramChartKey = ValueKey(
  'photo-preview-histogram-chart',
);
const ValueKey<String> previewHistogramSourceKey = ValueKey(
  'photo-preview-histogram-source',
);

/// Names the current preview bytes, never a RAW sensor reading.
String previewHistogramSourceLabel(PreviewOrigin source) => switch (source) {
  PreviewOrigin.imported => '基于已导入原片预览',
  PreviewOrigin.cameraJpeg => '基于压缩预览',
  PreviewOrigin.largeThumbnail || PreviewOrigin.thumbnail => '基于相机缩略图',
  PreviewOrigin.embedded => '基于内嵌预览 · 非 RAW 原图',
  PreviewOrigin.pairedRaw => '基于同拍 RAW 内嵌预览',
};

/// Compact RGB histogram for the image currently shown in the preview canvas.
final class PreviewHistogramSection extends StatelessWidget {
  const PreviewHistogramSection({
    required this.histogram,
    required this.source,
    super.key,
  });

  final PreviewHistogram histogram;
  final PreviewOrigin source;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final labelStyle = theme.textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('RGB · 预览直方图', style: labelStyle),
        const SizedBox(height: 2),
        Text(
          previewHistogramSourceLabel(source),
          key: previewHistogramSourceKey,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: labelStyle,
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: ColoredBox(
            color: dark
                ? const Color(0xFF16191E)
                : scheme.surfaceContainerHighest,
            child: SizedBox(
              key: previewHistogramChartKey,
              height: 56,
              width: double.infinity,
              child: CustomPaint(
                painter: _PreviewHistogramPainter(
                  histogram: histogram,
                  gridColor: dark ? Colors.white24 : scheme.outlineVariant,
                  dark: dark,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

final class _PreviewHistogramPainter extends CustomPainter {
  const _PreviewHistogramPainter({
    required this.histogram,
    required this.gridColor,
    required this.dark,
  });

  final PreviewHistogram histogram;
  final Color gridColor;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final width = size.width;
    final height = size.height;
    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;
    for (var line = 1; line < 4; line++) {
      final x = width * line / 4;
      canvas.drawLine(Offset(x, 0), Offset(x, height), gridPaint);
    }
    canvas.drawLine(
      Offset(0, height - 0.5),
      Offset(width, height - 0.5),
      gridPaint,
    );
    final peak = histogram.peak;
    if (peak <= 0) return;
    final channels = <(List<int>, Color)>[
      (histogram.red, dark ? const Color(0xFFFF4849) : const Color(0xFFD32F2F)),
      (
        histogram.green,
        dark ? const Color(0xFF35EA91) : const Color(0xFF1B8A4B),
      ),
      (
        histogram.blue,
        dark ? const Color(0xFF449AFF) : const Color(0xFF1E64D6),
      ),
    ];
    final paint = Paint()
      ..style = PaintingStyle.fill
      ..color = const Color(0x00000000);
    final top = 2.0;
    final usable = math.max(0.0, height - top);
    for (final (bins, color) in channels) {
      paint.color = color.withValues(alpha: dark ? 0.62 : 0.55);
      final path = Path()..moveTo(0, height);
      for (var index = 0; index < bins.length; index++) {
        final normalized = math.sqrt(bins[index] / peak);
        final x = width * index / (bins.length - 1);
        path.lineTo(x, height - normalized * usable);
      }
      path
        ..lineTo(width, height)
        ..close();
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(covariant _PreviewHistogramPainter oldDelegate) =>
      !identical(oldDelegate.histogram, histogram) ||
      oldDelegate.gridColor != gridColor ||
      oldDelegate.dark != dark;
}
