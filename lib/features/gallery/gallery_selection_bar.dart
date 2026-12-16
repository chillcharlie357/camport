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
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurface,
        ),
      ),
    );
    final clearButton = TextButton(
      onPressed: onClear,
      style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
      child: const Text('清除'),
    );
    final primaryStyle = theme.filledButtonTheme.style;
    final importButton = Tooltip(
      message: selectedCount == 0
          ? '先选择文件'
          : !canImport
          ? '相机未连接，恢复连接后才能导入'
          : isDemo
          ? '未连接相机，无法导入'
          : '将所选原始文件加入导入队列',
      child: FilledButton(
        onPressed: selectedCount == 0 || isDemo || !canImport ? null : onImport,
        style: (primaryStyle ?? const ButtonStyle()).copyWith(
          minimumSize: const WidgetStatePropertyAll(Size(0, 40)),
          padding: const WidgetStatePropertyAll(
            EdgeInsets.symmetric(horizontal: 18),
          ),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ),
        child: const Text('导入'),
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
          padding: MediaQuery.orientationOf(context) == Orientation.landscape
              ? const EdgeInsets.fromLTRB(18, 3, 18, 10)
              : const EdgeInsets.fromLTRB(16, 7, 16, 0),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final textSize = MediaQuery.textScalerOf(context).scale(14);
              if (constraints.maxWidth < textSize * 16) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    countLabel,
                    Wrap(
                      alignment: WrapAlignment.end,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      children: [
                        if (selectedCount > 0) clearButton,
                        importButton,
                      ],
                    ),
                  ],
                );
              }

              return Row(
                children: [
                  Expanded(child: countLabel),
                  if (selectedCount > 0) ...[
                    clearButton,
                    const SizedBox(width: 6),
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
