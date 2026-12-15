import 'package:flutter/material.dart';

import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import 'camera_thumbnail.dart';
import 'photo_preview_gestures.dart';
import 'thumbnail_repository.dart';

class CameraFileTile extends StatelessWidget {
  const CameraFileTile({
    required this.entry,
    required this.selection,
    required this.onTap,
    required this.onToggleSelection,
    required this.thumbnails,
    this.onVisibleFrame,
    super.key,
  });

  final GalleryEntry entry;
  final bool? selection;
  final VoidCallback onTap;
  final VoidCallback onToggleSelection;
  final ThumbnailRepository thumbnails;
  final ValueChanged<CameraFile>? onVisibleFrame;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final file = entry.representative;
    final selectionLabel = switch (selection) {
      true => '取消选择',
      false => '选择',
      null => '部分已选，选择全部',
    };
    final thumbnail = CameraThumbnail(
      file: file,
      repository: thumbnails,
      onVisibleFrame: onVisibleFrame,
      compact: true,
    );

    return Material(
      color: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: selection != false ? scheme.primary : scheme.outlineVariant,
          width: selection != false ? 1.5 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Semantics(
        label: '预览 ${file.name}，${entry.formatLabel}',
        child: InkWell(
          key: ValueKey('preview-${entry.members.first.id}'),
          onTap: onTap,
          onLongPress: onToggleSelection,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (photoPreviewMotionDisabled(context))
                      thumbnail
                    else
                      AnimatedBuilder(
                        animation: thumbnails,
                        child: thumbnail,
                        builder: (context, child) =>
                            thumbnails.stateFor(file).bytes == null
                            ? child!
                            : Hero(
                                tag: photoPreviewHeroTag(file.id),
                                child: child!,
                              ),
                      ),
                    Positioned(
                      right: 0,
                      top: 0,
                      child: Semantics(
                        label:
                            '$selectionLabel ${file.name}，${entry.members.length} 个文件',
                        child: Tooltip(
                          message: selectionLabel,
                          child: SizedBox(
                            key: ValueKey('select-${entry.members.first.id}'),
                            width: 48,
                            height: 48,
                            child: Checkbox(
                              value: selection,
                              tristate: true,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.padded,
                              onChanged: (_) => onToggleSelection(),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 9, 10, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      file.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      entry.formatLabel,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${(entry.byteLength / (1024 * 1024)).toStringAsFixed(1)} MB · ${entry.members.length} 个文件',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                    if (selection == null)
                      Text(
                        '部分已选',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.primary,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
