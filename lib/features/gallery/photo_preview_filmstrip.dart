import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/local/gallery_preferences.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/ports/camera_adapter.dart';
import 'thumbnail_repository.dart';

const ValueKey<String> photoPreviewFilmstripKey = ValueKey(
  'photo-preview-filmstrip',
);

ValueKey<String> photoPreviewFilmstripTileKey(String fileId) =>
    ValueKey('photo-preview-filmstrip-tile-$fileId');

ValueKey<String> photoPreviewFilmstripCurrentKey(String fileId) =>
    ValueKey('photo-preview-filmstrip-current-$fileId');

ValueKey<String> photoPreviewFilmstripSelectedKey(String fileId) =>
    ValueKey('photo-preview-filmstrip-selected-$fileId');

ValueKey<String> photoPreviewFilmstripPartialKey(String fileId) =>
    ValueKey('photo-preview-filmstrip-partial-$fileId');

ValueKey<String> photoPreviewFilmstripSavedKey(String fileId) =>
    ValueKey('photo-preview-filmstrip-saved-$fileId');

Size photoPreviewFilmstripTileSize(
  FilmstripSize size, {
  required bool landscape,
}) => switch (size) {
  FilmstripSize.small => Size(landscape ? 49 : 40, 36),
  FilmstripSize.medium => Size(landscape ? 70 : 53, 49),
  FilmstripSize.large => Size(landscape ? 85 : 76, 68),
};

const double _horizontalPadding = 8;

final class _FilmstripMetrics {
  const _FilmstripMetrics({
    required this.tile,
    required this.gap,
    required this.padTop,
    required this.padBottom,
  });

  final Size tile;
  final double gap;
  final double padTop;
  final double padBottom;

  double get itemExtent => tile.width + gap;
  double get height => tile.height + padTop + padBottom;

  double leading(double viewportWidth, int count) => math.max(
    _horizontalPadding,
    (viewportWidth - count * itemExtent + gap) / 2,
  );
}

_FilmstripMetrics _metricsFor(FilmstripSize size, {required bool landscape}) {
  return _FilmstripMetrics(
    tile: photoPreviewFilmstripTileSize(size, landscape: landscape),
    gap: landscape ? 8 : 6,
    padTop: landscape ? 7 : 6,
    padBottom: landscape ? 19 : 12,
  );
}

/// Fixed-height horizontal strip of preview thumbnails.
///
/// The strip owns only a visible-neighborhood thumbnail demand. It never asks
/// for originals and never renders the shared thumbnail semantics label used by
/// the main preview canvas.
class PhotoPreviewFilmstrip extends StatefulWidget {
  const PhotoPreviewFilmstrip({
    required this.entries,
    required this.currentIndex,
    required this.size,
    required this.landscape,
    required this.thumbnails,
    required this.selectionFor,
    required this.isSaved,
    required this.onSelected,
    super.key,
  });

  final List<GalleryEntry> entries;
  final int currentIndex;
  final FilmstripSize size;
  final bool landscape;
  final ThumbnailRepository thumbnails;
  final bool? Function(GalleryEntry entry) selectionFor;
  final bool Function(GalleryEntry entry) isSaved;
  final ValueChanged<int> onSelected;

  @override
  State<PhotoPreviewFilmstrip> createState() => _PhotoPreviewFilmstripState();
}

class _PhotoPreviewFilmstripState extends State<PhotoPreviewFilmstrip> {
  late final ScrollController _scroll = ScrollController();
  bool _viewportSyncScheduled = false;
  String? _viewportSignature;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_scheduleViewportSync);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _revealCurrent();
      _syncViewport();
    });
  }

  @override
  void didUpdateWidget(covariant PhotoPreviewFilmstrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    final layoutChanged =
        oldWidget.size != widget.size ||
        oldWidget.landscape != widget.landscape ||
        !identical(oldWidget.entries, widget.entries) ||
        oldWidget.thumbnails != widget.thumbnails;
    if (layoutChanged) {
      _viewportSignature = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _revealCurrent();
        _syncViewport();
      });
    } else if (oldWidget.currentIndex != widget.currentIndex) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _revealCurrent();
      });
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_scheduleViewportSync);
    _scroll.dispose();
    super.dispose();
  }

  void _scheduleViewportSync() {
    if (_viewportSyncScheduled) return;
    _viewportSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _viewportSyncScheduled = false;
      if (!mounted) return;
      _syncViewport();
    });
  }

  void _revealCurrent() {
    if (!_scroll.hasClients || widget.entries.isEmpty) return;
    final position = _scroll.position;
    if (!position.hasViewportDimension || !position.hasContentDimensions) {
      return;
    }
    final metrics = _metricsFor(widget.size, landscape: widget.landscape);
    final count = widget.entries.length;
    final current = widget.currentIndex < 0
        ? 0
        : widget.currentIndex >= count
        ? count - 1
        : widget.currentIndex;
    final center =
        metrics.leading(position.viewportDimension, count) +
        current * metrics.itemExtent +
        metrics.tile.width / 2;
    final target = (center - position.viewportDimension / 2).clamp(
      0.0,
      position.maxScrollExtent,
    );
    if ((position.pixels - target).abs() < 0.5) return;
    _scroll.jumpTo(target);
  }

  void _syncViewport() {
    if (!_scroll.hasClients || widget.entries.isEmpty) return;
    final position = _scroll.position;
    if (!position.hasViewportDimension || !position.hasContentDimensions) {
      return;
    }
    final metrics = _metricsFor(widget.size, landscape: widget.landscape);
    final count = widget.entries.length;
    final leading = metrics.leading(position.viewportDimension, count);
    final start = math.max(0.0, position.pixels - leading);
    final end = position.pixels + position.viewportDimension - leading;
    final rawFirst = (start / metrics.itemExtent).floor();
    final first = rawFirst < 0 ? 0 : (rawFirst >= count ? count - 1 : rawFirst);
    final rawLast = (end / metrics.itemExtent).ceil() - 1;
    final last = rawLast < first
        ? first
        : (rawLast >= count ? count - 1 : rawLast);
    final signature = '$first:$last:$count';
    if (signature == _viewportSignature) return;
    _viewportSignature = signature;
    final visible = <CameraFile>[
      for (var index = first; index <= last; index++)
        widget.entries[index].representative,
    ];
    final prefetch = <CameraFile>[
      if (first > 0) widget.entries[first - 1].representative,
      if (last + 1 < count) widget.entries[last + 1].representative,
    ];
    widget.thumbnails.setViewport(visible: visible, prefetch: prefetch);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final metrics = _metricsFor(widget.size, landscape: widget.landscape);
    return Material(
      key: photoPreviewFilmstripKey,
      color: theme.scaffoldBackgroundColor,
      child: SizedBox(
        height: metrics.height,
        width: double.infinity,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final leading = metrics.leading(
              constraints.maxWidth,
              widget.entries.length,
            );
            return ListView.builder(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              physics: const ClampingScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                leading,
                metrics.padTop,
                math.max(0, leading - metrics.gap),
                metrics.padBottom,
              ),
              itemExtent: metrics.itemExtent,
              itemCount: widget.entries.length,
              itemBuilder: (context, index) => _tile(context, index, metrics),
            );
          },
        ),
      ),
    );
  }

  Widget _tile(BuildContext context, int index, _FilmstripMetrics metrics) {
    final entry = widget.entries[index];
    final file = entry.representative;
    final scheme = Theme.of(context).colorScheme;
    final current = index == widget.currentIndex;
    final selected = widget.selectionFor(entry);
    final saved = widget.isSaved(entry);
    final radius = BorderRadius.circular(5);
    final states = [
      if (current) '当前',
      if (selected == true) '已选',
      if (selected == null) '部分已选',
      if (saved) '已保存',
    ];
    return Align(
      alignment: Alignment.centerLeft,
      child: SizedBox(
        key: photoPreviewFilmstripTileKey(file.id),
        width: metrics.tile.width,
        height: metrics.tile.height,
        child: Semantics(
          button: true,
          selected: selected == true,
          label:
              '胶片带第 ${index + 1} 张 ${file.name}'
              '${states.isEmpty ? '' : ' ${states.join(' ')}'}',
          onTap: () => widget.onSelected(index),
          excludeSemantics: true,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => widget.onSelected(index),
            child: Stack(
              clipBehavior: Clip.none,
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: radius,
                  child: Opacity(
                    opacity: current ? 1 : 0.66,
                    child: _FilmstripThumbnail(
                      file: file,
                      repository: widget.thumbnails,
                    ),
                  ),
                ),
                if (current)
                  Positioned(
                    left: -4,
                    top: -4,
                    right: -4,
                    bottom: -4,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        key: photoPreviewFilmstripCurrentKey(file.id),
                        decoration: BoxDecoration(
                          border: Border.all(color: scheme.primary, width: 2),
                          borderRadius: BorderRadius.circular(9),
                        ),
                      ),
                    ),
                  ),
                if (selected == true)
                  Positioned(
                    top: 2,
                    right: 2,
                    child: _TileBadge(
                      key: photoPreviewFilmstripSelectedKey(file.id),
                      background: scheme.primary,
                      foreground: scheme.onPrimary,
                      icon: Icons.check,
                    ),
                  )
                else if (selected == null)
                  Positioned(
                    top: 2,
                    right: 2,
                    child: _TileBadge(
                      key: photoPreviewFilmstripPartialKey(file.id),
                      background: scheme.surfaceContainerHighest,
                      foreground: scheme.primary,
                      border: scheme.primary,
                      icon: Icons.remove,
                    ),
                  ),
                if (saved)
                  Positioned(
                    left: 2,
                    bottom: 2,
                    child: _TileBadge(
                      key: photoPreviewFilmstripSavedKey(file.id),
                      background: Colors.black54,
                      foreground: Colors.white,
                      icon: Icons.arrow_downward,
                      circle: false,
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

final class _FilmstripThumbnail extends StatelessWidget {
  const _FilmstripThumbnail({required this.file, required this.repository});

  final CameraFile file;
  final ThumbnailRepository repository;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedBuilder(
      animation: repository,
      builder: (context, _) {
        final bytes = repository.stateFor(file).bytes;
        if (bytes == null) return _placeholder(scheme);
        return Image(
          image: ResizeImage(
            MemoryImage(bytes),
            width: CameraAdapter.maxThumbnailEdge,
            height: CameraAdapter.maxThumbnailEdge,
            policy: ResizeImagePolicy.fit,
          ),
          fit: BoxFit.cover,
          gaplessPlayback: false,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => _placeholder(scheme),
        );
      },
    );
  }

  Widget _placeholder(ColorScheme scheme) => ColoredBox(
    color: scheme.surfaceContainerHighest,
    child: Center(
      child: Icon(
        Icons.image_outlined,
        size: 20,
        color: scheme.onSurfaceVariant,
      ),
    ),
  );
}

final class _TileBadge extends StatelessWidget {
  const _TileBadge({
    required this.background,
    required this.foreground,
    required this.icon,
    this.border,
    this.circle = true,
    super.key,
  });

  final Color background;
  final Color foreground;
  final IconData icon;
  final Color? border;
  final bool circle;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 15,
      height: 15,
      decoration: BoxDecoration(
        color: background,
        shape: circle ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: circle ? null : BorderRadius.circular(3),
        border: border == null ? null : Border.all(color: border!),
      ),
      alignment: Alignment.center,
      child: Icon(icon, size: 10, color: foreground),
    );
  }
}
