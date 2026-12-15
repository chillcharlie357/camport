import 'package:flutter/material.dart';

import '../../data/local/shared_storage.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';

final class GalleryImportChoice {
  const GalleryImportChoice(this.kind);

  final String kind;
}

Future<GalleryImportChoice?> showGalleryImportDialog(
  BuildContext context, {
  required List<CameraFile> files,
  required bool hasSharedStorage,
}) {
  final counts = <CameraFileFormat, int>{};
  for (final file in files) {
    counts.update(file.format, (value) => value + 1, ifAbsent: () => 1);
  }
  return showDialog<GalleryImportChoice>(
    context: context,
    builder: (_) => _ImportDialog(
      files: files,
      counts: counts,
      hasSharedStorage: hasSharedStorage,
    ),
  );
}

class _ImportDialog extends StatefulWidget {
  const _ImportDialog({
    required this.files,
    required this.counts,
    required this.hasSharedStorage,
  });

  final List<CameraFile> files;
  final Map<CameraFileFormat, int> counts;
  final bool hasSharedStorage;

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  String _kind = SharedStorageImportDestination.pictures;

  @override
  Widget build(BuildContext context) {
    final summary = widget.counts.entries
        .map((item) => '${cameraFormatLabel(item.key)} ${item.value} 个')
        .join(' · ');
    return AlertDialog(
      title: Text('导入 ${widget.files.length} 个原始文件？'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(summary),
          if (widget.hasSharedStorage) ...[
            const SizedBox(height: 16),
            Text('保存位置', style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(
                  value: SharedStorageImportDestination.pictures,
                  label: Text('Pictures'),
                  icon: Icon(Icons.photo_library_outlined, size: 18),
                ),
                ButtonSegment(
                  value: SharedStorageImportDestination.downloads,
                  label: Text('Downloads'),
                  icon: Icon(Icons.download_outlined, size: 18),
                ),
              ],
              selected: {_kind},
              onSelectionChanged: (selection) =>
                  setState(() => _kind = selection.first),
            ),
            const SizedBox(height: 8),
            Text(
              _kind == SharedStorageImportDestination.pictures
                  ? 'Pictures/CamPort · 相册显示 JPEG/PNG，RAW 等存入 Downloads/CamPort'
                  : 'Downloads/CamPort · 文件管理器可找到，RAW 可能不在相册预览',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.of(context).pop(GalleryImportChoice(_kind)),
          child: const Text('加入导入队列'),
        ),
      ],
    );
  }
}
