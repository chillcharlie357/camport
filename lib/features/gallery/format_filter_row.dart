import 'package:flutter/material.dart';

import '../../data/local/gallery_preferences.dart';
import 'gallery_controller.dart';

class GalleryOverflowMenu extends StatelessWidget {
  const GalleryOverflowMenu({
    required this.controller,
    this.allowReload = false,
    this.isDemo = true,
    this.onClearCache,
    this.showFilmstripSettings = false,
    super.key,
  });
  final GalleryController controller;
  final bool allowReload;
  final bool isDemo;
  final Future<void> Function()? onClearCache;
  final bool showFilmstripSettings;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<String>(
      tooltip: '更多',
      icon: const Icon(Icons.more_horiz),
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
        showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .85,
            maxWidth: 560,
          ),
          builder: (_) => GalleryDisplaySheet(
            controller: controller,
            showFilmstripSettings: showFilmstripSettings,
          ),
        );
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'display', height: 48, child: Text('筛选与显示')),
        if (allowReload)
          PopupMenuItem(
            value: 'reload',
            height: 48,
            enabled: !controller.isLoading,
            child: const Text('重新载入相机文件'),
          ),
        if (onClearCache != null)
          const PopupMenuItem(
            value: 'cache',
            height: 48,
            child: Text('清理缩略图缓存'),
          ),
      ],
    );
  }
}

/// Formats are intentionally presented only inside More → 筛选与显示.
class GalleryDisplaySheet extends StatelessWidget {
  const GalleryDisplaySheet({
    required this.controller,
    this.showFilmstripSettings = false,
    super.key,
  });
  final GalleryController controller;
  final bool showFilmstripSettings;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '筛选与显示',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭筛选',
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (controller.hasMore || controller.isLoading)
                Text(controller.scanStatus),
              const Text('文件格式'),
              const SizedBox(height: 8),
              for (final filter in controller.filters)
                ListTile(
                  minTileHeight: 48,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  title: Text(filter.label),
                  subtitle: Text('${filter.count} 个文件'),
                  selected: filter.format == controller.activeFormat,
                  trailing: filter.format == controller.activeFormat
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => controller.selectFormat(filter.format),
                ),
              const Divider(),
              SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                title: const Text('合并显示同名文件'),
                subtitle: const Text('同名 RAW 与 JPG/JPEG/PNG 合为一项'),
                value: controller.mergeRawJpeg,
                onChanged: controller.setMergeRawJpeg,
              ),
              if (showFilmstripSettings) ...[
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
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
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
                      style: TextButton.styleFrom(
                        minimumSize: const Size(48, 48),
                      ),
                      child: const Text('显示设置保存失败，点击重试'),
                    ),
                  ),
              ],
              const Divider(),
              const Text('拍摄时间'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final order in GalleryTimeOrder.values)
                    ChoiceChip(
                      label: Text(
                        order == GalleryTimeOrder.newestFirst ? '最新优先' : '最早优先',
                      ),
                      selected: controller.timeOrder == order,
                      onSelected: (_) => controller.setTimeOrder(order),
                    ),
                ],
              ),
              const Divider(),
              ListTile(
                minTileHeight: 48,
                contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                title: const Text('每页载入数量'),
                subtitle: const Text('图库每次从相机读取的元信息条数'),
                trailing: DropdownButton<int>(
                  value: controller.pageSize,
                  items: [
                    for (final size in [10, 20, 40, 100])
                      DropdownMenuItem(value: size, child: Text('$size')),
                  ],
                  onChanged: (size) {
                    if (size != null) controller.setPageSize(size);
                  },
                ),
              ),
              const SizedBox(height: 12),
              const Text('格式先筛选原文件，再合并显示。切换显示方式会保留已选文件。'),
            ],
          ),
        ),
      ),
    );
  }
}
