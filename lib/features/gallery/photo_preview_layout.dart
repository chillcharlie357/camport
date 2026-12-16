import 'package:flutter/material.dart';

import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import 'gallery_selection.dart';

const Color photoPreviewCanvasColor = Color(0xFF08090A);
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
  return '${date.year.toString().padLeft(4, '0')}.${twoDigits(date.month)}.${twoDigits(date.day)}  ${twoDigits(date.hour)}:${twoDigits(date.minute)}';
}

bool isPhotoPreviewLandscape(BoxConstraints constraints) =>
    constraints.maxWidth > constraints.maxHeight && constraints.maxWidth >= 520;

double photoPreviewSideWidth(double width) =>
    (width * 252 / 806).clamp(244.0, 360.0);

/// Fixed black stage that keeps the full photo visible in every app theme.
final class PhotoPreviewCanvas extends StatelessWidget {
  const PhotoPreviewCanvas({
    required this.child,
    this.overlay = const <Widget>[],
    this.immersive = false,
    super.key,
  });

  final Widget child;
  final bool immersive;

  /// Controls drawn over the photo without changing the canvas color.
  final List<Widget> overlay;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      key: photoPreviewCanvasSurfaceKey,
      color: immersive ? Colors.black : photoPreviewCanvasColor,
      child: Stack(fit: StackFit.expand, children: [child, ...overlay]),
    );
  }
}

/// Theme-aware panel below the photo in portrait and to its right in landscape.
final class PhotoPreviewInfoPanel extends StatelessWidget {
  const PhotoPreviewInfoPanel({
    required this.child,
    this.header,
    this.footer,
    this.landscape = false,
    super.key,
  });

  final Widget child;
  final Widget? header;
  final Widget? footer;
  final bool landscape;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final content = SingleChildScrollView(
      primary: false,
      padding: landscape
          ? const EdgeInsets.fromLTRB(18, 0, 18, 8)
          : const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: child,
    );
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: landscape
              ? Border(left: BorderSide(color: scheme.outlineVariant))
              : null,
        ),
        child: landscape
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ?header,
                  Expanded(child: content),
                  ?footer,
                ],
              )
            : content,
      ),
    );
  }
}

final class PhotoPreviewLayout extends StatelessWidget {
  const PhotoPreviewLayout({
    required this.canvas,
    required this.landscape,
    this.header,
    this.panel,
    this.filmstrip,
    this.footer,
    super.key,
  });

  final Widget canvas;
  final bool landscape;
  final Widget? header;
  final Widget? panel;
  final Widget? filmstrip;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (landscape) {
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
                    width: photoPreviewSideWidth(constraints.maxWidth),
                  ),
                  child: panelWidget,
                ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ?header,
            Expanded(child: canvas),
            if (panel case final panelWidget?)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight * .45,
                ),
                child: panelWidget,
              ),
            ?filmstrip,
            ?footer,
          ],
        );
      },
    );
  }
}

final class PhotoPreviewTitle extends StatelessWidget {
  const PhotoPreviewTitle({
    required this.fileName,
    this.position,
    this.landscape = false,
    super.key,
  });

  final String fileName;
  final String? position;
  final bool landscape;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          fileName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleMedium?.copyWith(
            color: scheme.onSurface,
            fontSize: landscape ? 13 : null,
            height: 1.15,
          ),
        ),
        if (position case final count?)
          Text(
            count,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.2,
            ),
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
          minimumSize: const Size(58, 44),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          foregroundColor: selected ? scheme.primary : scheme.onSurfaceVariant,
          disabledForegroundColor: scheme.primary,
          shape: const RoundedRectangleBorder(),
          textStyle: TextStyle(fontWeight: FontWeight.w600),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: IntrinsicHeight(
            child: Stack(
              alignment: Alignment.center,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(label),
                ),
                if (selected)
                  Positioned(
                    bottom: 3,
                    child: SizedBox(
                      width: 32,
                      height: 2,
                      child: ColoredBox(color: scheme.primary),
                    ),
                  ),
              ],
            ),
          ),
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

final class PhotoPreviewSelectionFooter extends StatelessWidget {
  const PhotoPreviewSelectionFooter({
    required this.selection,
    required this.entry,
    required this.landscape,
    super.key,
  });

  final GallerySelection selection;
  final GalleryEntry? entry;
  final bool landscape;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final current = entry;
    return Material(
      color: theme.scaffoldBackgroundColor,
      child: Container(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: scheme.outlineVariant)),
        ),
        padding: EdgeInsets.fromLTRB(landscape ? 0 : 21, 4, 12, 5),
        child: ListenableBuilder(
          listenable: selection,
          builder: (context, _) {
            final state = current == null
                ? false
                : selection.selectionFor(current);
            return Row(
              children: [
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      '已选 ${selection.count} 个文件',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurface,
                      ),
                    ),
                  ),
                ),
                if (!selection.isEmpty)
                  TextButton(
                    onPressed: selection.clear,
                    child: const Text('清除'),
                  ),
                if (current != null)
                  Tooltip(
                    message: switch (state) {
                      true => '取消选择',
                      null => '部分已选，选择全部',
                      false => '选择',
                    },
                    child: Checkbox(
                      key: const ValueKey('preview-selection'),
                      semanticLabel: '当前卡片，${current.members.length} 个文件',
                      value: state,
                      tristate: true,
                      shape: const CircleBorder(),
                      side: BorderSide(color: scheme.onSurface, width: 1.6),
                      onChanged: (_) => selection.toggleEntry(current),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
