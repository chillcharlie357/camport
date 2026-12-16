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
    this.fit = BoxFit.contain,
    this.excludeFromSemantics = false,
    this.allowRetry = true,
    this.onVisibleFrame,
    super.key,
  });

  final CameraFile file;
  final ThumbnailRepository repository;
  final bool compact;
  final bool darkBackground;
  final BoxFit fit;
  final bool excludeFromSemantics;
  final bool allowRetry;
  final ValueChanged<CameraFile>? onVisibleFrame;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: repository,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final placeholderColor = darkBackground
          ? Colors.white70
          : scheme.onSurfaceVariant;
      final state = repository.stateFor(file);
      final bytes = state.bytes;
      return ColoredBox(
        color: darkBackground
            ? Colors.transparent
            : scheme.surfaceContainerHighest,
        child: bytes != null
            ? Image(
                image: ResizeImage(
                  MemoryImage(bytes),
                  width: CameraAdapter.maxThumbnailEdge,
                  height: CameraAdapter.maxThumbnailEdge,
                  policy: ResizeImagePolicy.fit,
                ),
                fit: fit,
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
                excludeFromSemantics: excludeFromSemantics,
                errorBuilder: (_, _, _) =>
                    _placeholder(retry: allowRetry, color: placeholderColor),
              )
            : _placeholder(
                retry: allowRetry && state.status == ThumbnailStatus.error,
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
