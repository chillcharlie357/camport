import 'package:flutter/material.dart';

import '../../app/prototype_widgets.dart';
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
    this.saved = false,
    this.onVisibleFrame,
    super.key,
  });

  final GalleryEntry entry;
  final bool? selection;
  final VoidCallback onTap;
  final VoidCallback onToggleSelection;
  final ThumbnailRepository thumbnails;
  final bool saved;
  final ValueChanged<CameraFile>? onVisibleFrame;

  @override
  Widget build(BuildContext context) {
    final file = entry.representative;
    final selectionLabel = switch (selection) {
      true => '取消选择',
      false => '选择',
      null => '部分已选，选择全部',
    };
    final video =
        file.format == CameraFileFormat.mp4 ||
        file.format == CameraFileFormat.avchd;
    final duration = file.duration;
    final format =
        entry.members.length > 1 &&
            entry.members.any(
              (member) => member.format == CameraFileFormat.jpeg,
            )
        ? 'RAW + JPG'
        : entry.formatLabel;
    final label = video && duration != null
        ? '${duration.inMinutes.toString().padLeft(2, '0')}:${(duration.inSeconds % 60).toString().padLeft(2, '0')}'
        : format;
    final thumbnail = CameraThumbnail(
      file: file,
      repository: thumbnails,
      onVisibleFrame: onVisibleFrame,
      compact: true,
      fit: BoxFit.cover,
      excludeFromSemantics: true,
      allowRetry: false,
    );

    return Material(
      color: Theme.of(context).colorScheme.surface,
      borderRadius: BorderRadius.circular(6),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Semantics(
            button: true,
            label:
                '预览 ${file.name}，${entry.formatLabel}${saved ? '，已保存原片' : ''}',
            child: InkWell(
              key: ValueKey('preview-${entry.members.first.id}'),
              onTap: onTap,
              onLongPress: onToggleSelection,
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
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: const [.6, 1],
                            colors: [
                              Colors.transparent,
                              Colors.black.withValues(alpha: .55),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Positioned(
                    left: 7,
                    right: 7,
                    bottom: 6,
                    child: IgnorePointer(
                      child: ExcludeSemantics(
                        child: Row(
                          children: [
                            if (saved) ...[
                              const PrototypeIcon(
                                'download',
                                size: 12,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 4),
                            ],
                            if (video) ...[
                              const Icon(
                                Icons.play_arrow,
                                size: 12,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 4),
                            ],
                            Flexible(
                              child: Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: .3,
                                  height: 1,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (selection != false)
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: const Color(0xFF649ACF), width: 3),
                ),
              ),
            ),
          Positioned(
            top: 0,
            right: 0,
            child: Semantics(
              checked: selection ?? false,
              mixed: selection == null,
              label: '$selectionLabel ${file.name}，${entry.members.length} 个文件',
              child: IconButton(
                key: ValueKey('select-${entry.members.first.id}'),
                tooltip: selectionLabel,
                onPressed: onToggleSelection,
                icon: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selection == false
                        ? Colors.black.withValues(alpha: .2)
                        : const Color(0xFF286495),
                    boxShadow: const [
                      BoxShadow(
                        color: Colors.black54,
                        blurRadius: 4,
                        offset: Offset(0, 1),
                      ),
                    ],
                  ),
                  child: SizedBox.square(
                    dimension: 22,
                    child: Center(
                      child: PrototypeIcon(
                        switch (selection) {
                          true => 'done',
                          null => 'minus',
                          false => 'check',
                        },
                        size: selection == false ? 23 : 19,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
