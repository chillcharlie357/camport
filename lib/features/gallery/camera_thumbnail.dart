import 'package:flutter/material.dart';

import '../../domain/models/camera_file.dart';
import '../../domain/ports/camera_adapter.dart';
import 'thumbnail_repository.dart';

/// Rendering never starts a request. The viewport or explicit preview owns it.
class CameraThumbnail extends StatelessWidget {
  const CameraThumbnail({
    required this.file,
    required this.repository,
    this.compact = false,
    this.darkBackground = false,
    this.onVisibleFrame,
    super.key,
  });

  final CameraFile file;
  final ThumbnailRepository repository;
  final bool compact;
  final bool darkBackground;
  final ValueChanged<CameraFile>? onVisibleFrame;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: repository,
    builder: (context, _) {
      final state = repository.stateFor(file);
      final bytes = state.bytes;
      final colors = Theme.of(context).colorScheme;
      final placeholderColor = darkBackground
          ? Colors.white70
          : colors.onSurfaceVariant;
      return ColoredBox(
        color: darkBackground
            ? Colors.transparent
            : colors.surfaceContainerHighest,
        child: bytes != null
            ? Image(
                image: ResizeImage(
                  MemoryImage(bytes),
                  width: CameraAdapter.maxThumbnailEdge,
                  height: CameraAdapter.maxThumbnailEdge,
                  policy: ResizeImagePolicy.fit,
                ),
                fit: BoxFit.contain,
                gaplessPlayback: false,
                frameBuilder: (context, child, frame, synchronous) {
                  if (frame != null && onVisibleFrame != null) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (context.mounted &&
                          ModalRoute.isCurrentOf(context) == true) {
                        onVisibleFrame!(file);
                      }
                    });
                  }
                  return child;
                },
                semanticLabel: '${file.name} 缩略图',
                errorBuilder: (_, _, _) =>
                    _placeholder(retry: true, color: placeholderColor),
              )
            : _placeholder(
                retry: state.status == ThumbnailStatus.error,
                color: placeholderColor,
              ),
      );
    },
  );

  Widget _placeholder({required bool retry, required Color color}) => Center(
    child: retry
        ? IconButton(
            tooltip: '重试缩略图',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: () => repository.retry(file),
            icon: Icon(Icons.refresh, color: color),
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Icon(Icons.image_outlined, size: 32, color: color),
              ),
              if (!compact) ...[
                const SizedBox(height: 12),
                Text(
                  '暂无缩略图',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: color),
                ),
              ],
            ],
          ),
  );
}
