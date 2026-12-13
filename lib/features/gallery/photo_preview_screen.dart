import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/ports/raw_preview_source.dart';
import '../saved_photo.dart';
import 'gallery_controller.dart';
import 'format_filter_row.dart';
import 'camera_thumbnail.dart';
import 'thumbnail_repository.dart';

class PhotoPreviewScreen extends StatefulWidget {
  const PhotoPreviewScreen({
    required this.entry,
    required this.controller,
    required this.thumbnails,
    this.rawPreviews,
    this.isDemo = true,
    this.onImport,
    super.key,
  });
  final GalleryEntry entry;
  final GalleryController controller;
  final ThumbnailRepository thumbnails;
  final RawPreviewSource? rawPreviews;
  final bool isDemo;
  final Future<String?> Function(List<CameraFile>)? onImport;

  @override
  State<PhotoPreviewScreen> createState() => _PhotoPreviewScreenState();
}

class _PhotoPreviewScreenState extends State<PhotoPreviewScreen> {
  late String _memberId = widget.entry.representative.id;
  RawPreview? _rawPreview;
  bool _rawPreviewLoading = false;
  int _previewGeneration = 0;
  String? _savedPath;
  String? _saveError;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _loadPreview(widget.entry.representative);
      }
    });
  }

  Future<void> _loadPreview(CameraFile file) async {
    final thumbnail = widget.thumbnails.loadForPreview(file);
    final generation = ++_previewGeneration;
    setState(() {
      _rawPreview = null;
      _rawPreviewLoading =
          file.format == CameraFileFormat.raw && widget.rawPreviews != null;
    });
    if (!_rawPreviewLoading) return;
    await thumbnail;
    if (!mounted || generation != _previewGeneration) return;
    RawPreview? preview;
    try {
      preview = await widget.rawPreviews!.loadRawPreview(file);
    } catch (_) {
      // A failed optional preview must not block the cached thumbnail or import.
    }
    if (!mounted || generation != _previewGeneration) return;
    setState(() {
      _rawPreview = preview?.bytes.isNotEmpty == true ? preview : null;
      _rawPreviewLoading = false;
    });
  }

  Widget _image(CameraFile file) {
    final saved = _savedPath;
    if (saved != null) {
      return SavedPhoto(
        File(saved),
        key: const ValueKey('saved-original-image'),
        errorBuilder: (_, _, _) => _fallbackImage(file),
      );
    }
    return _fallbackImage(file);
  }

  Widget _fallbackImage(CameraFile file) {
    final thumbnail = CameraThumbnail(
      file: file,
      repository: widget.thumbnails,
    );
    final preview = _rawPreview;
    if (preview == null) return thumbnail;
    return Image.memory(
      preview.bytes,
      key: const ValueKey('raw-preview-image'),
      fit: BoxFit.contain,
      semanticLabel: preview.quality == RawPreviewQuality.embeddedPreview
          ? '${file.name} 内嵌预览'
          : '${file.name} 缩略图',
      errorBuilder: (_, _, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(_rawPreview, preview)) {
            setState(() => _rawPreview = null);
          }
        });
        return thumbnail;
      },
    );
  }

  bool _hasViewableMember(List<CameraFile> members) => members.any(
    (file) =>
        file.format == CameraFileFormat.jpeg ||
        file.format == CameraFileFormat.png,
  );

  Future<void> _saveOriginal(List<CameraFile> members) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    try {
      final path = await widget.onImport!(members);
      if (!mounted) return;
      setState(() {
        _saving = false;
        // Only viewable formats render as a full-resolution image.
        if (_hasViewableMember(members) && path != null) _savedPath = path;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _saveError = '$error';
      });
    }
  }

  String _qualityLabel(CameraFile file) {
    if (file.format != CameraFileFormat.raw) return '缩略图预览';
    if (_rawPreview != null) {
      return switch (_rawPreview!.quality) {
        RawPreviewQuality.embeddedPreview => '内嵌预览 · 非 RAW 原图',
        RawPreviewQuality.thumbnail => '缩略图预览 · 画质有限',
      };
    }
    if (_rawPreviewLoading) return '正在获取相机预览';
    final thumbnail = widget.thumbnails.stateFor(file);
    if (thumbnail.status == ThumbnailStatus.unavailable ||
        thumbnail.status == ThumbnailStatus.error) {
      return '相机未提供可用预览 · 可手动导入 RAW 原片';
    }
    if (thumbnail.status != ThumbnailStatus.ready) return '正在加载缩略图';
    return '缩略图预览 · 画质有限';
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final members = widget.controller.membersFor(widget.entry);
        final file = members.firstWhere(
          (f) => f.id == _memberId,
          orElse: () => widget.entry.representative,
        );
        return Scaffold(
          appBar: AppBar(
            title: Text(widget.entry.isPhotoEntry ? '照片预览' : '文件预览'),
            actions: [
              GalleryOverflowMenu(
                controller: widget.controller,
                isDemo: widget.isDemo,
              ),
            ],
          ),
          body: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 900),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AspectRatio(aspectRatio: 3 / 2, child: _image(file)),
                      const SizedBox(height: 8),
                      AnimatedBuilder(
                        animation: widget.thumbnails,
                        builder: (context, _) => Text(_qualityLabel(file)),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        file.name,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '${cameraFormatLabel(file.format)} · ${(file.byteLength / (1024 * 1024)).toStringAsFixed(1)} MB',
                      ),
                      const SizedBox(height: 24),
                      Text(
                        '原始文件 · ${members.length} 个',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final member in members)
                            OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(48, 48),
                                backgroundColor: member.id == file.id
                                    ? AppTheme.raisedSurface
                                    : null,
                                side: BorderSide(
                                  color: member.id == file.id
                                      ? AppTheme.accent
                                      : AppTheme.line,
                                ),
                              ),
                              onPressed: () {
                                setState(() => _memberId = member.id);
                                _loadPreview(member);
                              },
                              child: Text(
                                member.name,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                      ),
                      if (widget.controller.persistenceError != null)
                        TextButton(
                          onPressed: widget.controller.preferences.retry,
                          style: TextButton.styleFrom(
                            minimumSize: const Size(48, 48),
                          ),
                          child: const Text('显示设置保存失败，点击重试'),
                        ),
                      if (widget.onImport != null) ...[
                        const SizedBox(height: 24),
                        FilledButton.icon(
                          onPressed: _saving
                              ? null
                              : () => _saveOriginal(members),
                          icon: _saving
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.file_download_outlined),
                          label: Text(
                            _saving
                                ? '正在传输原片…'
                                : _hasViewableMember(members)
                                ? '查看并保存原图'
                                : '导入此 ${cameraFormatLabel(file.format)} 文件',
                          ),
                        ),
                        if (members.length > 1)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              '将保存 ${members.length} 个文件，先完成可查看的 JPEG/PNG，RAW 继续在队列传输。',
                              style: Theme.of(context).textTheme.bodySmall,
                            ),
                          ),
                        if (_saveError != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              '保存失败：$_saveError',
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                            ),
                          ),
                      ],
                      const SizedBox(height: 24),
                      Text(widget.isDemo ? '未连接相机，无法导入原片。' : '只有选择导入时才传输原片。'),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
