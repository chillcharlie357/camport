import 'package:flutter/material.dart';

import '../../app/app_theme.dart';

class GallerySelectionBar extends StatelessWidget {
  const GallerySelectionBar({
    required this.selectedCount,
    required this.isDemo,
    required this.onClear,
    required this.onImport,
    super.key,
  });

  final int selectedCount;
  final bool isDemo;
  final VoidCallback onClear;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final countLabel = Semantics(
      liveRegion: true,
      label: '已选择 $selectedCount 个文件',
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
          : isDemo
          ? '未连接相机，无法导入'
          : '将所选原始文件加入导入队列',
      child: FilledButton.icon(
        onPressed: selectedCount == 0 ? null : onImport,
        icon: const Icon(Icons.file_download_outlined, size: 19),
        label: const Text('导入'),
        style: FilledButton.styleFrom(
          minimumSize: const Size(112, 52),
          padding: const EdgeInsets.symmetric(horizontal: 12),
        ),
      ),
    );

    return Container(
      decoration: const BoxDecoration(
        color: AppTheme.canvas,
        border: Border(top: BorderSide(color: AppTheme.line)),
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
