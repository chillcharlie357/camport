import 'package:flutter/material.dart';

import '../../domain/models/gallery_entry.dart';
import 'gallery_selection.dart';

class GallerySelectionBar extends StatelessWidget {
  const GallerySelectionBar({
    required this.selectedCount,
    required this.isDemo,
    required this.onClear,
    required this.onImport,
    this.canImport = true,
    super.key,
  });

  final int selectedCount;
  final bool isDemo;
  final bool canImport;
  final VoidCallback onClear;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final countLabel = Semantics(
      liveRegion: true,
      child: Text(
        '已选 $selectedCount 个文件',
        style: Theme.of(context).textTheme.titleMedium,
      ),
    );
    final clearButton = TextButton(
      onPressed: onClear,
      style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
      child: const Text('清除'),
    );
    final importButton = Tooltip(
      message: selectedCount == 0
          ? '先选择文件'
          : !canImport
          ? '相机未连接，恢复连接后才能导入'
          : isDemo
          ? '未连接相机，无法导入'
          : '将所选原始文件加入导入队列',
      child: FilledButton.icon(
        onPressed: selectedCount == 0 || isDemo || !canImport ? null : onImport,
        icon: const Icon(Icons.file_download_outlined, size: 19),
        label: const Text('导入'),
        style: FilledButton.styleFrom(
          minimumSize: const Size(112, 52),
          padding: const EdgeInsets.symmetric(horizontal: 12),
        ),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: theme.scaffoldBackgroundColor,
        border: Border(
          top: BorderSide(color: theme.colorScheme.outlineVariant),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final largeText =
                  MediaQuery.textScalerOf(context).scale(16) >= 20;
              final useStackedLayout = constraints.maxWidth < 440 || largeText;

              if (useStackedLayout) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Align(alignment: Alignment.centerLeft, child: countLabel),
                    if (selectedCount > 0)
                      Align(
                        alignment: Alignment.centerRight,
                        child: clearButton,
                      ),
                    const SizedBox(height: 8),
                    SizedBox(width: double.infinity, child: importButton),
                  ],
                );
              }

              return Row(
                children: [
                  Expanded(child: countLabel),
                  if (selectedCount > 0) ...[
                    clearButton,
                    const SizedBox(width: 8),
                  ],
                  importButton,
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class GallerySelectionSummary extends StatelessWidget {
  const GallerySelectionSummary({
    required this.selection,
    required this.entry,
    super.key,
  });

  final GallerySelection selection;
  final GalleryEntry? entry;

  @override
  Widget build(BuildContext context) {
    final current = entry;
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.symmetric(horizontal: 12),
        child: ListenableBuilder(
          listenable: selection,
          builder: (context, _) {
            final state = current == null
                ? false
                : selection.selectionFor(current);
            final count = selection.count;
            return Row(
              children: [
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
                      onChanged: (_) => selection.toggleEntry(current),
                    ),
                  ),
                const SizedBox(width: 4),
                Expanded(
                  child: Semantics(
                    liveRegion: true,
                    child: Text(
                      '已选 $count 个文件',
                      style: Theme.of(context).textTheme.titleSmall,
                    ),
                  ),
                ),
                if (count > 0)
                  TextButton(
                    onPressed: selection.clear,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: const Text('清除'),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
