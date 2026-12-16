import 'package:flutter/material.dart';

import '../../app/prototype_widgets.dart';
import '../../data/local/gallery_preferences.dart';
import 'gallery_controller.dart';

class PhotoPreviewSettings extends StatelessWidget {
  const PhotoPreviewSettings({
    required this.controller,
    required this.brightness,
    required this.onBrightnessChanged,
    required this.onClose,
    required this.onOpenGallerySettings,
    required this.landscape,
    super.key,
  });

  final GalleryController controller;
  final Brightness brightness;
  final ValueChanged<Brightness> onBrightnessChanged;
  final VoidCallback onClose;
  final VoidCallback onOpenGallerySettings;
  final bool landscape;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      borderRadius: landscape
          ? const BorderRadius.horizontal(left: Radius.circular(16))
          : const BorderRadius.vertical(top: Radius.circular(22)),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: landscape,
        left: false,
        right: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(22, 10, 22, 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text('显示设置', style: theme.textTheme.titleMedium),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭设置',
                    onPressed: onClose,
                    icon: PrototypeIcon(
                      'close',
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ],
              ),
              SwitchListTile(
                key: const ValueKey('filmstrip-visible-switch'),
                contentPadding: EdgeInsets.zero,
                title: const Text('显示胶片带'),
                value: controller.filmstripVisible,
                onChanged: controller.setFilmstripVisible,
              ),
              _options(
                context,
                children: [
                  for (final (size, label) in const [
                    (FilmstripSize.small, '小'),
                    (FilmstripSize.medium, '中'),
                    (FilmstripSize.large, '大'),
                  ])
                    _option(
                      context,
                      key: ValueKey('filmstrip-size-${size.name}'),
                      label: label,
                      selected: size == controller.filmstripSize,
                      onTap: controller.filmstripVisible
                          ? () => controller.setFilmstripSize(size)
                          : null,
                    ),
                ],
              ),
              SwitchListTile(
                key: const ValueKey('histogram-visible-switch'),
                contentPadding: EdgeInsets.zero,
                title: const Text('显示预览直方图'),
                value: controller.histogramVisible,
                onChanged: controller.setHistogramVisible,
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text('外观', style: theme.textTheme.bodyMedium),
              ),
              _options(
                context,
                children: [
                  for (final (value, label) in const [
                    (Brightness.dark, '暗色'),
                    (Brightness.light, '亮色'),
                  ])
                    _option(
                      context,
                      label: label,
                      selected: brightness == value,
                      onTap: () => onBrightnessChanged(value),
                    ),
                ],
              ),
              if (controller.persistenceError != null)
                TextButton(
                  key: const ValueKey('filmstrip-retry-save'),
                  onPressed: controller.preferences.retry,
                  child: const Text('显示设置保存失败，点击重试'),
                ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: onOpenGallerySettings,
                  child: const Text('筛选与显示'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _options(BuildContext context, {required List<Widget> children}) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.outlineVariant,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          children: [for (final child in children) Expanded(child: child)],
        ),
      ),
    );
  }

  Widget _option(
    BuildContext context, {
    Key? key,
    required String label,
    required bool selected,
    required VoidCallback? onTap,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      selected: selected,
      child: TextButton(
        key: key,
        onPressed: onTap,
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 44),
          foregroundColor: selected ? scheme.primary : scheme.onSurface,
          backgroundColor: selected ? scheme.surface : null,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
          textStyle: theme.textTheme.bodyMedium?.copyWith(
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        child: Text(label),
      ),
    );
  }
}
