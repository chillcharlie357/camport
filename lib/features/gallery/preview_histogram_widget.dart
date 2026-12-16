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
  PreviewOrigin.embedded => '基于内嵌预览 · 非原片',
  PreviewOrigin.pairedRaw => '基于同拍 RAW 内嵌预览',
};

/// Compact RGB histogram for the image currently shown in the preview canvas.
final class PreviewHistogramSection extends StatelessWidget {
  const PreviewHistogramSection({
    required this.histogram,
    required this.source,
    required this.height,
    this.compact = false,
    this.caption,
    this.onTap,
    super.key,
  });

  final PreviewHistogram histogram;
  final PreviewOrigin source;
  final double height;
  final bool compact;
  final String? caption;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final labelStyle = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final sourceLabel = previewHistogramSourceLabel(source);
    final chart = ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: ColoredBox(
        color: const Color(0xFF16191E),
        child: SizedBox(
          key: previewHistogramChartKey,
          height: height,
          width: double.infinity,
          child: CustomPaint(
            painter: _PreviewHistogramPainter(histogram: histogram),
          ),
        ),
      ),
    );
    final content = compact
        ? chart
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              chart,
              SizedBox(height: height > 100 ? 20 : 7),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: Text('RGB · 预览直方图', style: labelStyle)),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      caption ?? sourceLabel,
                      textAlign: TextAlign.end,
                      style: labelStyle,
                    ),
                  ),
                ],
              ),
            ],
          );
    final accessibleContent = Semantics(
      key: previewHistogramSourceKey,
      image: true,
      button: onTap != null,
      label: 'RGB · 预览直方图',
      value: sourceLabel,
      hint: onTap == null ? null : '打开拍摄详情',
      onTap: onTap,
      excludeSemantics: true,
      child: content,
    );
    return onTap == null
        ? accessibleContent
        : InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: onTap,
            excludeFromSemantics: true,
            child: accessibleContent,
          );
  }
}

final class _PreviewHistogramPainter extends CustomPainter {
  const _PreviewHistogramPainter({required this.histogram});

  final PreviewHistogram histogram;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final width = size.width;
    final height = size.height;
    final gridPaint = Paint()
      ..color = const Color(0x26FFFFFF)
      ..strokeWidth = 0.75;
    for (var line = 1; line < 4; line++) {
      final x = width * line / 4;
      canvas.drawLine(Offset(x, 0), Offset(x, height), gridPaint);
    }
    final peak = histogram.peak;
    if (peak <= 0) return;
    final channels = <(List<int>, Color)>[
      (histogram.red, const Color(0xBDFF4849)),
      (histogram.green, const Color(0xAA35EA91)),
      (histogram.blue, const Color(0xCE449AFF)),
    ];
    final paint = Paint()
      ..style = PaintingStyle.fill
      ..blendMode = BlendMode.screen;
    final usable = height * 172 / 180;
    canvas.saveLayer(Offset.zero & size, Paint());
    for (final (bins, color) in channels) {
      paint.color = color;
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
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _PreviewHistogramPainter oldDelegate) =>
      !identical(oldDelegate.histogram, histogram);
}
