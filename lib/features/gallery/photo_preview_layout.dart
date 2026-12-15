import 'package:flutter/material.dart';

import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';

const Color photoPreviewCanvasColor = Color(0xFF000000);
const ValueKey<String> photoPreviewCanvasSurfaceKey = ValueKey(
  'photo-preview-canvas-surface',
);
const ValueKey<String> photoPreviewInfoPanelKey = ValueKey(
  'photo-preview-info-panel',
);
const ValueKey<String> photoPreviewMetadataKey = ValueKey(
  'photo-preview-metadata',
);
const ValueKey<String> photoPreviewSourceKey = ValueKey('photo-preview-source');
const ValueKey<String> photoPreviewDownloadKey = ValueKey(
  'photo-preview-download',
);
const ValueKey<String> photoPreviewDownloadStatusKey = ValueKey(
  'photo-preview-download-status',
);
const ValueKey<String> photoPreviewRetryKey = ValueKey('photo-preview-retry');

ValueKey<String> photoPreviewFormatTabKey(String fileId) =>
    ValueKey('photo-preview-format-tab-$fileId');

String photoPreviewCaptureTimeLabel(CameraFile file) {
  final date = file.capturedAt;
  if (date == null) return '未知拍摄时间';
  String twoDigits(int value) => value.toString().padLeft(2, '0');
  return '${date.year.toString().padLeft(4, '0')}-${twoDigits(date.month)}-${twoDigits(date.day)} ${twoDigits(date.hour)}:${twoDigits(date.minute)}';
}

bool isPhotoPreviewLandscape(BoxConstraints constraints) =>
    constraints.maxWidth > constraints.maxHeight && constraints.maxWidth >= 600;

/// Fixed black stage that keeps the full photo visible in every app theme.
final class PhotoPreviewCanvas extends StatelessWidget {
  const PhotoPreviewCanvas({
    required this.child,
    this.overlay = const <Widget>[],
    super.key,
  });

  final Widget child;

  /// Controls drawn over the photo without changing the canvas color.
  final List<Widget> overlay;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      key: photoPreviewCanvasSurfaceKey,
      color: photoPreviewCanvasColor,
      child: Stack(fit: StackFit.expand, children: [child, ...overlay]),
    );
  }
}

/// Theme-aware panel below the photo in portrait and to its right in landscape.
final class PhotoPreviewInfoPanel extends StatelessWidget {
  const PhotoPreviewInfoPanel({
    required this.child,
    this.padding = const EdgeInsets.fromLTRB(18, 14, 18, 12),
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(padding: padding, child: child),
      ),
    );
  }
}

final class PhotoPreviewLayout extends StatelessWidget {
  const PhotoPreviewLayout({
    required this.canvas,
    this.panel,
    this.filmstrip,
    super.key,
  });

  final Widget canvas;
  final Widget? panel;

  /// Reserved slot for the configurable filmstrip in T06.
  final Widget? filmstrip;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (isPhotoPreviewLandscape(constraints)) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: canvas),
                    ?filmstrip,
                  ],
                ),
              ),
              if (panel case final panelWidget?)
                ConstrainedBox(
                  constraints: BoxConstraints.tightFor(
                    width: constraints.maxWidth * .4,
                  ),
                  child: panelWidget,
                ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: canvas),
            ?filmstrip,
            if (panel case final panelWidget?)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight * .45,
                ),
                child: panelWidget,
              ),
          ],
        );
      },
    );
  }
}

/// Current file metadata that always tracks the selected member.
final class PhotoPreviewMetadata extends StatelessWidget {
  const PhotoPreviewMetadata({
    required this.fileName,
    required this.position,
    required this.total,
    required this.captureTime,
    required this.format,
    required this.size,
    required this.previewSource,
    super.key,
  });

  final String fileName;
  final int position;
  final int total;
  final String captureTime;
  final String format;
  final String size;
  final String previewSource;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      key: photoPreviewMetadataKey,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                fileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: scheme.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              '$position / $total',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '$captureTime · $format · $size',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          previewSource,
          key: photoPreviewSourceKey,
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface),
        ),
      ],
    );
  }
}

final class PhotoPreviewFormatTab extends StatelessWidget {
  const PhotoPreviewFormatTab({
    required this.member,
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final CameraFile member;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: '${cameraFormatLabel(member.format)} ${member.name}',
      onTap: selected ? null : onTap,
      excludeSemantics: true,
      child: TextButton(
        onPressed: selected ? null : onTap,
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 44),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          foregroundColor: selected ? scheme.primary : scheme.onSurfaceVariant,
          disabledForegroundColor: scheme.primary,
          shape: const RoundedRectangleBorder(),
          textStyle: TextStyle(
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            letterSpacing: 0.2,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label),
            const SizedBox(height: 4),
            Container(
              width: 24,
              height: 2,
              color: selected ? scheme.primary : Colors.transparent,
            ),
          ],
        ),
      ),
    );
  }
}

/// Lightweight format tabs for merged entries; hidden for single-format cards.
final class PhotoPreviewFormatTabs extends StatelessWidget {
  const PhotoPreviewFormatTabs({
    required this.members,
    required this.current,
    required this.onSelected,
    super.key,
  });

  final List<CameraFile> members;
  final CameraFile current;
  final ValueChanged<CameraFile> onSelected;

  @override
  Widget build(BuildContext context) {
    if (members.length <= 1) return const SizedBox.shrink();
    final formatCounts = <CameraFileFormat, int>{};
    for (final member in members) {
      formatCounts.update(
        member.format,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    return Wrap(
      spacing: 4,
      children: [
        for (final member in members)
          PhotoPreviewFormatTab(
            key: photoPreviewFormatTabKey(member.id),
            member: member,
            label: formatCounts[member.format]! > 1
                ? '${cameraFormatLabel(member.format)} · ${member.name}'
                : cameraFormatLabel(member.format),
            selected: member.id == current.id,
            onTap: member.id == current.id ? null : () => onSelected(member),
          ),
      ],
    );
  }
}
