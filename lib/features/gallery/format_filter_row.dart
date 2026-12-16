import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../app/prototype_widgets.dart';
import '../../data/local/gallery_preferences.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import 'camera_calendar_controller.dart';
import 'gallery_controller.dart';

bool galleryLandscape(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  return size.width >= 520 && size.width > size.height;
}

class GalleryOverflowMenu extends StatelessWidget {
  const GalleryOverflowMenu({
    required this.controller,
    this.allowReload = false,
    this.isDemo = true,
    this.onClearCache,
    this.showFilmstripSettings = false,
    this.onDisplaySettings,
    super.key,
  });

  final GalleryController controller;
  final bool allowReload;
  final bool isDemo;
  final Future<void> Function()? onClearCache;
  final bool showFilmstripSettings;
  final VoidCallback? onDisplaySettings;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: '更多',
      icon: const PrototypeIcon('more'),
      constraints: const BoxConstraints(minWidth: 180),
      onSelected: (action) async {
        if (action == 'reload') {
          controller.loadFiles();
          return;
        }
        if (action == 'cache') {
          try {
            await onClearCache?.call();
            if (context.mounted) {
              ScaffoldMessenger.of(
                context,
              ).showSnackBar(const SnackBar(content: Text('缩略图缓存已清理，导入原片保留')));
            }
          } catch (_) {
            if (context.mounted) {
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('缓存清理失败，请稍后重试')));
            }
          }
          return;
        }
        if (onDisplaySettings case final settings?) {
          settings();
        } else {
          showGalleryDisplaySheet(
            context,
            controller: controller,
            showFilmstripSettings: showFilmstripSettings,
          );
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'display', child: Text('筛选与显示')),
        if (allowReload)
          PopupMenuItem(
            value: 'reload',
            enabled: !controller.isLoading,
            child: const Text('重新载入相机文件'),
          ),
        if (onClearCache != null)
          const PopupMenuItem(value: 'cache', child: Text('清理缩略图缓存')),
      ],
    );
  }
}

Future<void> showGalleryDisplaySheet(
  BuildContext context, {
  GalleryController? controller,
  CameraCalendarController? calendar,
  GalleryPreferences? preferences,
  ValueChanged<CameraFileFormat?>? onFormatChanged,
  ValueChanged<Brightness>? onAppearanceChanged,
  bool showFilmstripSettings = false,
}) {
  assert(controller != null || (calendar != null && preferences != null));
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    enableDrag: !galleryLandscape(context),
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: .33),
    constraints: const BoxConstraints(maxWidth: double.infinity),
    builder: (context) => GalleryDisplaySheet(
      controller: controller,
      calendar: calendar,
      preferences: preferences,
      onFormatChanged: onFormatChanged,
      onAppearanceChanged: onAppearanceChanged,
      showFilmstripSettings: showFilmstripSettings,
    ),
  );
}

class GalleryFormatChips extends StatelessWidget {
  const GalleryFormatChips({
    required this.filters,
    required this.activeFormat,
    required this.onChanged,
    super.key,
  });

  final List<GalleryFormatFilter> filters;
  final CameraFileFormat? activeFormat;
  final ValueChanged<CameraFileFormat?> onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    return Wrap(
      spacing: 5,
      runSpacing: 4,
      children: [
        for (final format in [
          null,
          CameraFileFormat.jpeg,
          CameraFileFormat.raw,
          CameraFileFormat.png,
          CameraFileFormat.mp4,
          for (final filter in filters)
            if (filter.format == CameraFileFormat.avchd ||
                filter.format == CameraFileFormat.other)
              filter.format,
        ])
          Semantics(
            selected: format == activeFormat,
            hint:
                '${filters.where((filter) => filter.format == format).firstOrNull?.count ?? 0} 个文件',
            child: TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 5,
                ),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                backgroundColor: format == activeFormat
                    ? palette.primaryButton
                    : palette.surface,
                foregroundColor: format == activeFormat
                    ? palette.onPrimaryButton
                    : palette.dim,
                textStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(9),
                ),
              ),
              onPressed: () => onChanged(format),
              child: Text(format == null ? '全部' : cameraFormatLabel(format)),
            ),
          ),
      ],
    );
  }
}

class GalleryDisplaySheet extends StatefulWidget {
  const GalleryDisplaySheet({
    this.controller,
    this.calendar,
    this.preferences,
    this.onFormatChanged,
    this.onAppearanceChanged,
    this.showFilmstripSettings = false,
    super.key,
  });

  final GalleryController? controller;
  final CameraCalendarController? calendar;
  final GalleryPreferences? preferences;
  final ValueChanged<CameraFileFormat?>? onFormatChanged;
  final ValueChanged<Brightness>? onAppearanceChanged;
  final bool showFilmstripSettings;

  @override
  State<GalleryDisplaySheet> createState() => _GalleryDisplaySheetState();
}

class _GalleryDisplaySheetState extends State<GalleryDisplaySheet> {
  Brightness? _appearance;

  @override
  Widget build(BuildContext context) {
    final theme = switch (_appearance) {
      Brightness.dark => AppTheme.dark,
      Brightness.light => AppTheme.light,
      null => Theme.of(context),
    };
    final wide = galleryLandscape(context);
    final controller = widget.controller;
    final calendar = widget.calendar;
    final preferences = controller?.preferences ?? widget.preferences!;
    return Theme(
      data: theme,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final panel = Material(
            color: context.prototype.surface,
            borderRadius: wide
                ? const BorderRadius.horizontal(left: Radius.circular(16))
                : const BorderRadius.vertical(top: Radius.circular(22)),
            clipBehavior: Clip.antiAlias,
            child: SafeArea(
              top: false,
              left: false,
              child: ListenableBuilder(
                listenable: Listenable.merge([
                  controller,
                  calendar,
                  preferences,
                ]),
                builder: (context, _) {
                  final options = {20, 50, 100, preferences.pageSize}.toList()
                    ..sort();
                  return SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(
                      wide ? 18 : 22,
                      wide ? 4 : 8,
                      wide ? 18 : 22,
                      26,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                '筛选与显示',
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontSize: 17,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: '关闭筛选',
                              onPressed: () => Navigator.of(context).pop(),
                              icon: const PrototypeIcon('close'),
                            ),
                          ],
                        ),
                        if (controller != null &&
                            (controller.hasMore || controller.isLoading))
                          Text(
                            controller.scanStatus,
                            style: theme.textTheme.bodySmall,
                          ),
                        const _SettingsLabel('文件格式'),
                        GalleryFormatChips(
                          filters: controller?.filters ?? calendar!.filters,
                          activeFormat: controller == null
                              ? calendar!.activeFormat
                              : controller.activeFormat,
                          onChanged:
                              widget.onFormatChanged ??
                              controller?.selectFormat ??
                              calendar!.selectFormat,
                        ),
                        const SizedBox(height: 6),
                        _SettingsSwitch(
                          label: '合并显示同名文件',
                          value: preferences.mergeRawJpeg,
                          onChanged: preferences.setMergeRawJpeg,
                        ),
                        Text(
                          '同名 RAW 与 JPEG/PNG 合并成一项，已选文件保留。',
                          style: theme.textTheme.bodySmall,
                        ),
                        if (controller != null && widget.showFilmstripSettings)
                          ..._filmstripSettings(controller),
                        const _SettingsLabel('拍摄时间'),
                        _SettingsSegments(
                          value: preferences.timeOrder,
                          options: const {
                            GalleryTimeOrder.newestFirst: '最新优先',
                            GalleryTimeOrder.oldestFirst: '最早优先',
                          },
                          onChanged:
                              controller?.setTimeOrder ??
                              preferences.setTimeOrder,
                        ),
                        const _SettingsLabel('每页载入数量'),
                        _SettingsSegments(
                          value: preferences.pageSize,
                          options: {for (final size in options) size: '$size'},
                          onChanged: preferences.setPageSize,
                        ),
                        if (widget.onAppearanceChanged
                            case final changeAppearance?) ...[
                          const _SettingsLabel('外观'),
                          _SettingsSegments(
                            value: theme.brightness,
                            options: const {
                              Brightness.dark: '暗色',
                              Brightness.light: '亮色',
                            },
                            onChanged: (value) {
                              setState(() => _appearance = value);
                              changeAppearance(value);
                            },
                          ),
                        ],
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('完成'),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          );
          if (!wide) {
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: constraints.maxHeight * .9,
              ),
              child: panel,
            );
          }
          return SizedBox(
            height: constraints.maxHeight,
            child: Stack(
              children: [
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => Navigator.of(context).pop(),
                    excludeFromSemantics: true,
                  ),
                ),
                Positioned(
                  top: 0,
                  right: 0,
                  bottom: 0,
                  width: 350,
                  child: panel,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  List<Widget> _filmstripSettings(GalleryController controller) => [
    const Divider(),
    SwitchListTile(
      key: const ValueKey('filmstrip-visible-switch'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      title: const Text('显示胶片带'),
      subtitle: const Text('在预览中快速切换相邻照片'),
      value: controller.filmstripVisible,
      onChanged: controller.setFilmstripVisible,
    ),
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          const Expanded(child: Text('胶片带大小')),
          for (final option in const [
            (FilmstripSize.small, '小', 'filmstrip-size-small'),
            (FilmstripSize.medium, '中', 'filmstrip-size-medium'),
            (FilmstripSize.large, '大', 'filmstrip-size-large'),
          ])
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: OutlinedButton(
                key: ValueKey(option.$3),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: controller.filmstripVisible
                    ? () => controller.setFilmstripSize(option.$1)
                    : null,
                child: Text(option.$2),
              ),
            ),
        ],
      ),
    ),
    SwitchListTile(
      key: const ValueKey('histogram-visible-switch'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      title: const Text('显示预览直方图'),
      subtitle: const Text('基于当前预览图像，不代表 RAW 传感器数据'),
      value: controller.histogramVisible,
      onChanged: controller.setHistogramVisible,
    ),
    if (controller.persistenceError != null)
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: TextButton(
          key: const ValueKey('filmstrip-retry-save'),
          onPressed: controller.preferences.retry,
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          child: const Text('显示设置保存失败，点击重试'),
        ),
      ),
  ];
}

class _SettingsLabel extends StatelessWidget {
  const _SettingsLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8, bottom: 5),
    child: Text(
      label,
      style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 13),
    ),
  );
}

class _SettingsSwitch extends StatelessWidget {
  const _SettingsSwitch({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    return Semantics(
      toggled: value,
      child: TextButton(
        style: TextButton.styleFrom(
          foregroundColor: palette.foreground,
          minimumSize: const Size(0, 42),
          padding: const EdgeInsets.symmetric(vertical: 5),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        onPressed: () => onChanged(!value),
        child: Row(
          children: [
            Expanded(child: Text(label)),
            const SizedBox(width: 10),
            AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              width: 38,
              height: 23,
              alignment: value
                  ? AlignmentDirectional.centerEnd
                  : AlignmentDirectional.centerStart,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: value ? palette.primaryButton : palette.subtle,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: value ? palette.primaryButton : palette.line,
                ),
              ),
              child: const DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                ),
                child: SizedBox.square(dimension: 15),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SettingsSegments<T> extends StatelessWidget {
  const _SettingsSegments({
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = context.prototype;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: palette.subtle,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          children: [
            for (final option in options.entries)
              Expanded(
                child: Semantics(
                  selected: option.key == value,
                  child: TextButton(
                    onPressed: () => onChanged(option.key),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 3,
                        vertical: 5,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: option.key == value
                          ? palette.accent
                          : palette.foreground,
                      backgroundColor: option.key == value
                          ? palette.surface
                          : Colors.transparent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                      textStyle: TextStyle(
                        fontSize: 13,
                        fontWeight: option.key == value
                            ? FontWeight.w600
                            : FontWeight.w400,
                      ),
                    ),
                    child: Text(option.value, textAlign: TextAlign.center),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
