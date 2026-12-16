import 'package:flutter/material.dart';

import '../../app/prototype_widgets.dart';

import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/models/photo_exif_metadata.dart';

const ValueKey<String> photoDetailsPanelKey = ValueKey('photo-details-panel');
const ValueKey<String> photoDetailsScrollKey = ValueKey('photo-details-scroll');
const ValueKey<String> photoDetailsCloseKey = ValueKey('photo-details-close');
const ValueKey<String> photoExposureSummaryKey = ValueKey(
  'photo-exposure-summary',
);
const ValueKey<String> photoPreviewDetailsButtonKey = ValueKey(
  'photo-preview-details-button',
);

enum PhotoDetailsSaveState { idle, saving, queued, saved, failed }

final class PhotoDetailRow {
  const PhotoDetailRow(this.label, this.value);

  final String label;
  final String value;
}

final class PhotoDetailsGroup {
  PhotoDetailsGroup({required this.title, required List<PhotoDetailRow> rows})
    : rows = List.unmodifiable(rows);

  final String title;
  final List<PhotoDetailRow> rows;
}

final class PhotoDetailsData {
  const PhotoDetailsData({
    required this.file,
    this.metadata,
    this.saveState = PhotoDetailsSaveState.idle,
    this.saveError,
    this.savedPath,
  });

  final CameraFile file;
  final PhotoExifMetadata? metadata;
  final PhotoDetailsSaveState saveState;
  final String? saveError;
  final String? savedPath;
}

/// Builds only the visible detail groups for the current original.
///
/// Missing EXIF fields stay hidden instead of falling back to preview data or
/// another member. The saved path is shown only after a verified save.
List<PhotoDetailsGroup> buildPhotoDetailsGroups(PhotoDetailsData data) {
  final metadata = data.metadata;
  final capturedAt = metadata?.capturedAt ?? data.file.capturedAt;
  final cameraRows = <PhotoDetailRow>[
    if (capturedAt != null)
      PhotoDetailRow('拍摄时间', formatPhotoDetailTime(capturedAt)),
    if (metadata?.cameraBodyLabel case final body?)
      PhotoDetailRow('相机型号', body),
    if (metadata?.lensLabel case final lens?) PhotoDetailRow('镜头', lens),
  ];

  final exposureRows = <PhotoDetailRow>[
    if (metadata?.exposureModeLabel case final mode?)
      PhotoDetailRow('曝光模式', mode),
    if (metadata?.exposureCompensationLabel case final compensation?)
      PhotoDetailRow('曝光补偿', compensation),
    if (metadata?.meteringModeLabel case final metering?)
      PhotoDetailRow('测光模式', metering),
    if (metadata?.whiteBalanceLabel case final whiteBalance?)
      PhotoDetailRow('白平衡', whiteBalance),
    if (metadata?.flashLabel case final flash?) PhotoDetailRow('闪光灯', flash),
  ];

  final originalRows = <PhotoDetailRow>[
    PhotoDetailRow('文件格式', _originalFormatLabel(data.file)),
    if (_byteSizeLabel(data.file.byteLength) case final size?)
      PhotoDetailRow('文件大小', size),
    if (metadata?.resolutionLabel case final resolution?)
      PhotoDetailRow('原片分辨率', resolution),
    if (metadata?.pixelCountLabel case final pixels?)
      PhotoDetailRow('像素数', pixels),
    if (metadata?.aspectRatioLabel case final ratio?)
      PhotoDetailRow('宽高比', ratio),
    if (photoDetailsCardDirectory(data.file) case final directory?)
      PhotoDetailRow('存储卡目录', directory),
    PhotoDetailRow('原片状态', _saveStatusLabel(data)),
    if (_verifiedSavedPath(data) case final savedPath?)
      PhotoDetailRow('保存位置', savedPath),
  ];

  final locationRows = <PhotoDetailRow>[
    if (metadata?.gpsLabel case final gps?) PhotoDetailRow('GPS 坐标', gps),
  ];

  return [
    if (cameraRows.isNotEmpty)
      PhotoDetailsGroup(title: '相机与镜头', rows: cameraRows),
    if (exposureRows.isNotEmpty)
      PhotoDetailsGroup(title: '曝光与色彩', rows: exposureRows),
    if (originalRows.isNotEmpty)
      PhotoDetailsGroup(title: '原片信息', rows: originalRows),
    if (locationRows.isNotEmpty)
      PhotoDetailsGroup(title: '拍摄位置', rows: locationRows),
  ];
}

String formatPhotoDetailTime(DateTime date) {
  String twoDigits(int value) => value.toString().padLeft(2, '0');
  return '${date.year.toString().padLeft(4, '0')}-${twoDigits(date.month)}-'
      '${twoDigits(date.day)} ${twoDigits(date.hour)}:${twoDigits(date.minute)}';
}

/// Returns the card directory only when it is a real path, not an internal
/// camera/storage identifier such as `00000001/00010002`.
String? photoDetailsCardDirectory(CameraFile file) {
  final raw = file.directory?.trim();
  if (raw == null || raw.isEmpty) return null;
  final segments = [
    for (final segment in raw.split('/'))
      if (segment.trim().isNotEmpty && segment.trim() != '.') segment.trim(),
  ];
  if (segments.isEmpty) return null;
  final opaqueSegment = RegExp(r'^[0-9a-fA-F]{6,}$');
  if (segments.any(opaqueSegment.hasMatch)) return null;
  return segments.join('/');
}

String _originalFormatLabel(CameraFile file) {
  final label = cameraFormatLabel(file.format);
  if (file.format != CameraFileFormat.raw) return label;
  final extension = file.extension.trim().toUpperCase();
  return extension.isEmpty ? label : '$label（$extension）';
}

String? _byteSizeLabel(int bytes) {
  if (bytes <= 0) return null;
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '$bytes B';
}

String _saveStatusLabel(PhotoDetailsData data) {
  return switch (data.saveState) {
    PhotoDetailsSaveState.idle => '未下载',
    PhotoDetailsSaveState.saving => '正在传输原片…',
    PhotoDetailsSaveState.queued => '已加入导入队列 · 继续传输中',
    PhotoDetailsSaveState.saved => '已保存原片',
    PhotoDetailsSaveState.failed =>
      '导入失败：${data.saveError?.trim().isNotEmpty == true ? data.saveError!.trim() : '未知错误'}',
  };
}

String? _verifiedSavedPath(PhotoDetailsData data) {
  if (data.saveState != PhotoDetailsSaveState.saved) return null;
  final path = data.savedPath?.trim();
  if (path == null || path.isEmpty) return null;
  return path;
}

/// Compact shooting parameters on the first screen and at the top of details.
final class PhotoExposureSummary extends StatelessWidget {
  const PhotoExposureSummary({
    required this.metadata,
    this.onTap,
    this.details = false,
    super.key,
  });

  final PhotoExifMetadata? metadata;
  final VoidCallback? onTap;
  final bool details;

  @override
  Widget build(BuildContext context) {
    final labels = metadata?.exposureSummaryLabels ?? const <String>[];
    if (labels.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final visual = ExcludeSemantics(
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        runSpacing: 4,
        children: [
          for (var index = 0; index < labels.length; index++) ...[
            if (index > 0)
              Container(width: 1, height: 11, color: scheme.outlineVariant),
            Text(
              labels[index],
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurface,
                fontSize: details ? 16 : 15,
                height: 1.2,
                fontWeight: FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      ),
    );
    if (onTap == null) {
      return Semantics(
        container: true,
        label: labels.join('，'),
        excludeSemantics: true,
        child: visual,
      );
    }
    return MergeSemantics(
      child: Semantics(
        button: true,
        label: '查看拍摄详情',
        value: labels.join('，'),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: visual,
          ),
        ),
      ),
    );
  }
}

/// Portrait bottom sheet or landscape right pane with the current file's
/// shooting, original-file, save, and optional location details.
final class PhotoDetailsPanel extends StatelessWidget {
  const PhotoDetailsPanel({
    required this.data,
    required this.onClose,
    this.histogram,
    this.landscape = false,
    this.borderRadius = const BorderRadius.vertical(top: Radius.circular(16)),
    super.key,
  });

  final PhotoDetailsData data;
  final VoidCallback onClose;
  final Widget? histogram;
  final bool landscape;
  final BorderRadiusGeometry borderRadius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final groups = buildPhotoDetailsGroups(data);
    final summaryLabels = data.metadata?.exposureSummaryLabels ?? const [];
    final inset = landscape ? 18.0 : 20.0;
    return Material(
      key: photoDetailsPanelKey,
      color: scheme.surface,
      borderRadius: borderRadius,
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: landscape,
        left: false,
        right: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(inset, 8, inset - 10, 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Semantics(
                          header: true,
                          child: Text(
                            '拍摄详情',
                            style: theme.textTheme.titleMedium?.copyWith(
                              color: scheme.onSurface,
                              height: 1.2,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          data.file.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            height: 1.2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: photoDetailsCloseKey,
                    tooltip: '关闭拍摄详情',
                    onPressed: onClose,
                    constraints: const BoxConstraints.tightFor(
                      width: 44,
                      height: 44,
                    ),
                    style: IconButton.styleFrom(
                      foregroundColor: scheme.onSurfaceVariant,
                    ),
                    icon: PrototypeIcon('close', color: scheme.onSurface),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: inset),
              child: Divider(
                height: 1,
                thickness: 1,
                color: scheme.outlineVariant,
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                key: photoDetailsScrollKey,
                padding: EdgeInsets.fromLTRB(inset, 14, inset, 22),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (summaryLabels.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: PhotoExposureSummary(
                          metadata: data.metadata,
                          details: true,
                        ),
                      ),
                    if (histogram case final chart?)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: chart,
                      ),
                    for (var index = 0; index < groups.length; index++)
                      ..._groupWidgets(
                        context,
                        groups[index],
                        isLast: index == groups.length - 1,
                      ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _groupWidgets(
    BuildContext context,
    PhotoDetailsGroup group, {
    required bool isLast,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return [
      Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 6),
        child: Semantics(
          header: true,
          child: Text(
            group.title,
            style: theme.textTheme.labelLarge?.copyWith(
              color: scheme.primary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
      for (final row in group.rows)
        Semantics(
          container: true,
          label: '${row.label}：${row.value}',
          excludeSemantics: true,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 85,
                  child: Text(
                    row.label,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    row.value,
                    textAlign: TextAlign.right,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurface,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      if (!isLast)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Divider(height: 1, thickness: 1, color: scheme.outlineVariant),
        ),
    ];
  }
}
