import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../app/app_theme.dart';
import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart';
import '../../domain/ports/raw_preview_source.dart';
import '../../data/dev_log.dart';
import '../saved_photo.dart';
import 'camera_thumbnail.dart';
import 'format_filter_row.dart';
import 'gallery_controller.dart';
import 'preview_import_result.dart';
import 'thumbnail_repository.dart';

class PhotoPreviewScreen extends StatefulWidget {
  const PhotoPreviewScreen({
    required this.entry,
    required this.controller,
    required this.thumbnails,
    this.rawPreviews,
    this.isDemo = true,
    this.onImport,
    this.readSavedPhoto,
    super.key,
  });
  final GalleryEntry entry;
  final GalleryController controller;
  final ThumbnailRepository thumbnails;
  final RawPreviewSource? rawPreviews;
  final bool isDemo;
  final Future<PreviewImportResult> Function(List<CameraFile>)? onImport;
  final Future<Uint8List> Function(String path)? readSavedPhoto;

  @override
  State<PhotoPreviewScreen> createState() => _PhotoPreviewScreenState();
}

class _PhotoPreviewScreenState extends State<PhotoPreviewScreen> {
  static const _viewerBackground = Color(0xFF15181B);

  late final PageController _pageController;
  late List<GalleryEntry> _entries;
  late int _currentIndex;
  late String _memberId;
  final _zoom = TransformationController();
  bool _zoomed = false;

  RawPreview? _rawPreview;
  bool _rawPreviewLoading = false;
  int _previewGeneration = 0;
  final Map<String, _MemberSaveState> _saveStates = {};

  @override
  void initState() {
    super.initState();
    _zoom.addListener(_zoomChanged);
    _memberId = widget.entry.representative.id;
    _entries = widget.controller.visibleEntries;
    _currentIndex = _indexOfMember();
    _pageController = PageController(
      initialPage: _currentIndex,
      keepPage: false,
    );
    widget.controller.addListener(_syncEntries);
    if (_entries.isNotEmpty) _loadPreview(_currentFile);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_syncEntries);
    _pageController.dispose();
    _zoom.dispose();
    super.dispose();
  }

  GalleryEntry get _currentEntry => _entries[_currentIndex];

  int _indexOfMember() {
    final index = _entries.indexWhere(
      (entry) => entry.members.any((member) => member.id == _memberId),
    );
    return index < 0 ? 0 : index;
  }

  void _syncEntries() {
    final entries = widget.controller.visibleEntries;
    if (identical(entries, _entries)) return;
    final wasEmpty = _entries.isEmpty;
    final previousIndex = _currentIndex;
    setState(() {
      _entries = entries;
      _currentIndex = _indexOfMember();
    });
    if (entries.isEmpty) {
      _previewGeneration++;
      return;
    }
    final file = _currentFile;
    if (wasEmpty || file.id != _memberId) _loadPreview(file);
    if (wasEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients) {
          _pageController.jumpToPage(_currentIndex);
        }
      });
    } else if (_currentIndex != previousIndex && _pageController.hasClients) {
      _pageController.jumpToPage(_currentIndex);
    }
  }

  CameraFile get _currentFile => _currentEntry.members.firstWhere(
    (file) => file.id == _memberId,
    orElse: () => _currentEntry.representative,
  );

  void _zoomChanged() {
    final zoomed = _zoom.value.getMaxScaleOnAxis() > 1.001;
    if (_zoomed != zoomed) setState(() => _zoomed = zoomed);
  }

  Future<void> _loadPreview(CameraFile file) async {
    _zoom.value = Matrix4.identity();
    final diagnostic = DiagnosticContext(
      operationId: DiagnosticIds.create('preview'),
    );
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.previewRequested,
          context: diagnostic,
          fields: {
            'file_id': file.id,
            'file_format': file.format.name,
            'quality': 'thumbnail',
          },
        ),
      ),
    );
    final thumbnail = widget.thumbnails.loadForPreview(file);
    final generation = ++_previewGeneration;
    setState(() {
      _memberId = file.id;
      _rawPreview = null;
      _rawPreviewLoading =
          file.format == CameraFileFormat.raw && widget.rawPreviews != null;
    });
    final thumbnailBytes = await thumbnail;
    if (!mounted || generation != _previewGeneration) return;
    if (!_rawPreviewLoading) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: thumbnailBytes == null
                ? DiagnosticEvents.previewFailed
                : DiagnosticEvents.previewLoaded,
            status: thumbnailBytes == null
                ? DiagnosticStatus.error
                : DiagnosticStatus.ok,
            level: thumbnailBytes == null
                ? DiagnosticLogLevel.warning
                : DiagnosticLogLevel.info,
            context: diagnostic,
            fields: {
              'file_id': file.id,
              'file_format': file.format.name,
              'quality': 'thumbnail',
              if (thumbnailBytes != null) 'bytes': thumbnailBytes.lengthInBytes,
            },
          ),
          verboseOnly: true,
        ),
      );
      return;
    }
    RawPreview? preview;
    Object? previewError;
    StackTrace? previewStack;
    try {
      preview = await widget.rawPreviews!.loadRawPreview(file);
    } catch (error, stack) {
      previewError = error;
      previewStack = stack;
      // A failed optional preview must not block the cached thumbnail or import.
    }
    if (!mounted || generation != _previewGeneration) return;
    setState(() {
      _rawPreview = preview?.bytes.isNotEmpty == true ? preview : null;
      _rawPreviewLoading = false;
    });
    final loaded = preview?.bytes.isNotEmpty == true;
    assert(
      devLog(
        () => DiagnosticEvent(
          event: loaded
              ? DiagnosticEvents.previewLoaded
              : DiagnosticEvents.previewFailed,
          status: loaded ? DiagnosticStatus.ok : DiagnosticStatus.error,
          level: loaded ? DiagnosticLogLevel.info : DiagnosticLogLevel.warning,
          context: diagnostic,
          fields: {
            'file_id': file.id,
            'file_format': file.format.name,
            'quality': preview?.quality.name ?? 'thumbnail',
            if (preview != null) 'bytes': preview.bytes.lengthInBytes,
          },
          error: previewError == null
              ? null
              : DiagnosticError.from(
                  previewError,
                  previewStack,
                  stage: 'raw_preview',
                ),
        ),
        verboseOnly: true,
      ),
    );
  }

  void _onPageChanged(int index) {
    if (index == _currentIndex || index >= _entries.length) return;
    _currentIndex = index;
    _loadPreview(_currentEntry.representative);
  }

  void _goTo(int index) {
    if (index < 0 || index >= _entries.length) return;
    _pageController.animateToPage(
      index,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeInOut,
    );
  }

  void _toggleZoom(Size size) {
    _zoom.value = _zoomed
        ? Matrix4.identity()
        : (Matrix4.diagonal3Values(2, 2, 1)
            ..setTranslationRaw(-size.width / 2, -size.height / 2, 0));
  }

  Widget _image(CameraFile file) {
    final state = _saveStates[file.id];
    final saved = state?.path;
    if (_isViewable(file) &&
        state?.status == _SaveStatus.saved &&
        saved != null) {
      return _SavedOriginal(
        key: ValueKey(file.id),
        path: saved,
        read: widget.readSavedPhoto,
        fallback: _fallbackImage(file),
      );
    }
    return _fallbackImage(file);
  }

  Widget _thumbnail(CameraFile file) => CameraThumbnail(
    file: file,
    repository: widget.thumbnails,
    darkBackground: true,
  );

  Widget _fallbackImage(CameraFile file) {
    final thumbnail = _thumbnail(file);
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

  bool _isViewable(CameraFile file) =>
      file.format == CameraFileFormat.jpeg ||
      file.format == CameraFileFormat.png;

  bool _hasViewableMember(List<CameraFile> members) => members.any(_isViewable);

  Future<void> _saveOriginal(List<CameraFile> members) async {
    if (members.any(
      (file) => _saveStates[file.id]?.status == _SaveStatus.saving,
    )) {
      return;
    }
    for (final file in members) {
      (_saveStates[file.id] ??= _MemberSaveState())
        ..status = _SaveStatus.saving
        ..error = null;
    }
    setState(() {});
    try {
      final result = await widget.onImport!(members);
      if (!mounted) return;
      _applyImportResult(members, result);
    } catch (error) {
      if (!mounted) return;
      for (final file in members) {
        (_saveStates[file.id] ??= _MemberSaveState())
          ..status = _SaveStatus.failed
          ..path = null
          ..error = '$error';
      }
    }
    setState(() {});
  }

  void _applyImportResult(
    List<CameraFile> members,
    PreviewImportResult result,
  ) {
    for (final file in members) {
      final state = _saveStates[file.id] ??= _MemberSaveState();
      if (result.completed.containsKey(file.id)) {
        state
          ..status = _SaveStatus.saved
          ..path = result.completed[file.id]
          ..error = null;
      } else if (result.failed.containsKey(file.id)) {
        state
          ..status = _SaveStatus.failed
          ..path = null
          ..error = result.failed[file.id];
      } else {
        state
          ..status = _SaveStatus.queued
          ..error = null;
      }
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

  String _sizeLabel(int byteLength) =>
      '${(byteLength / (1024 * 1024)).toStringAsFixed(1)} MB';

  int _totalBytes(List<CameraFile> members) =>
      members.fold(0, (sum, file) => sum + file.byteLength);

  bool _isSaving(List<CameraFile> members) =>
      members.any((file) => _saveStates[file.id]?.status == _SaveStatus.saving);

  String _saveStatusLabel(CameraFile file) {
    final state = _saveStates[file.id];
    if (state == null || state.status == _SaveStatus.idle) return '';
    return switch (state.status) {
      _SaveStatus.saving => '正在传输原片…',
      _SaveStatus.saved => '已保存原片',
      _SaveStatus.queued => '已加入导入队列 · 继续传输中',
      _SaveStatus.failed => '导入失败：${state.error ?? '未知错误'}',
      _SaveStatus.idle => '',
    };
  }

  String _memberStatusSuffix(CameraFile file) {
    final state = _saveStates[file.id];
    if (state == null || state.status == _SaveStatus.idle) return '';
    return switch (state.status) {
      _SaveStatus.saving => ' · 传输中',
      _SaveStatus.saved => ' · 已保存',
      _SaveStatus.queued => ' · 排队中',
      _SaveStatus.failed => ' · 失败',
      _SaveStatus.idle => '',
    };
  }

  Widget _page(int index) {
    if (index != _currentIndex) {
      return _thumbnail(_entries[index].representative);
    }
    final file = _currentFile;
    return InteractiveViewer(
      key: ValueKey(file.id),
      transformationController: _zoom,
      maxScale: 4,
      child: SizedBox.expand(child: _image(file)),
    );
  }

  Widget _edgeButton({required bool previous}) {
    return Align(
      alignment: previous ? Alignment.centerLeft : Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: IconButton(
          tooltip: previous ? '上一张' : '下一张',
          onPressed: () => _goTo(_currentIndex + (previous ? -1 : 1)),
          style: IconButton.styleFrom(
            minimumSize: const Size.square(48),
            backgroundColor: Colors.black45,
            foregroundColor: Colors.white,
          ),
          icon: Icon(previous ? Icons.chevron_left : Icons.chevron_right),
        ),
      ),
    );
  }

  Widget _viewer(BuildContext context, BoxConstraints constraints) {
    return Stack(
      children: [
        Positioned.fill(
          child: PageView.builder(
            controller: _pageController,
            physics: _zoomed
                ? const NeverScrollableScrollPhysics()
                : const ClampingScrollPhysics(),
            itemCount: _entries.length,
            onPageChanged: _onPageChanged,
            itemBuilder: (context, index) => _page(index),
          ),
        ),
        Align(
          alignment: Alignment.topCenter,
          child: IgnorePointer(
            child: Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: Colors.black45,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(
                '${_currentIndex + 1} / ${_entries.length}',
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          ),
        ),
        if (_currentIndex > 0) _edgeButton(previous: true),
        if (_currentIndex < _entries.length - 1) _edgeButton(previous: false),
        Positioned(
          right: 13,
          bottom: 13,
          child: IconButton(
            tooltip: _zoomed ? '缩小查看' : '放大查看',
            onPressed: () => _toggleZoom(constraints.biggest),
            style: IconButton.styleFrom(
              minimumSize: const Size.square(48),
              backgroundColor: Colors.black45,
              foregroundColor: Colors.white,
              side: const BorderSide(color: Colors.white30),
            ),
            icon: Icon(_zoomed ? Icons.zoom_out : Icons.zoom_in),
          ),
        ),
      ],
    );
  }

  Widget _infoPanel(CameraFile file, List<CameraFile> members) {
    return AnimatedBuilder(
      animation: widget.thumbnails,
      builder: (context, _) => Container(
        color: AppTheme.canvas,
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  file.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(color: AppTheme.text),
                ),
                const SizedBox(height: 4),
                Text(
                  '${cameraDateKey(file) ?? '未知日期'} · ${cameraFormatLabel(file.format)} · ${_sizeLabel(file.byteLength)}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                Text(_qualityLabel(file)),
                if (_saveStatusLabel(file).isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    _saveStatusLabel(file),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (members.length > 1) ...[
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final member in members)
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(48, 48),
                            alignment: Alignment.centerLeft,
                            disabledForegroundColor: AppTheme.accent,
                            backgroundColor: member.id == file.id
                                ? AppTheme.raisedSurface
                                : null,
                            side: BorderSide(
                              color: member.id == file.id
                                  ? AppTheme.accent
                                  : AppTheme.line,
                            ),
                          ),
                          onPressed: member.id == file.id
                              ? null
                              : () => _loadPreview(member),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                member.name,
                                overflow: TextOverflow.ellipsis,
                              ),
                              Text(
                                '${cameraFormatLabel(member.format)} · ${_sizeLabel(member.byteLength)}${_memberStatusSuffix(member)}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              if (_saveStates[member.id]?.path != null)
                                Text(
                                  '保存位置：${_saveStates[member.id]!.path}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
                if (widget.controller.persistenceError != null)
                  TextButton(
                    onPressed: widget.controller.preferences.retry,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    child: const Text('显示设置保存失败，点击重试'),
                  ),
                if (widget.onImport != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    '将保存 ${members.length} 个文件 · 合计 ${_sizeLabel(_totalBytes(members))}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: _isSaving(members)
                        ? null
                        : () => _saveOriginal(members),
                    icon: _isSaving(members)
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.file_download_outlined),
                    label: Text(
                      _isSaving(members)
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
                ],
                const SizedBox(height: 8),
                Text(
                  widget.isDemo ? '未连接相机，无法导入原片。' : '只有选择导入时才传输原片。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _body(BuildContext context, BoxConstraints constraints) {
    if (_entries.isEmpty) {
      return const Center(
        child: Text('没有符合筛选条件的文件', style: TextStyle(color: Colors.white)),
      );
    }
    final wide =
        constraints.maxWidth > constraints.maxHeight &&
        constraints.maxWidth >= 600;
    return Flex(
      direction: wide ? Axis.horizontal : Axis.vertical,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: LayoutBuilder(builder: _viewer)),
        ConstrainedBox(
          constraints: wide
              ? BoxConstraints.tightFor(width: constraints.maxWidth * .4)
              : BoxConstraints(maxHeight: constraints.maxHeight * .45),
          child: _infoPanel(_currentFile, _currentEntry.members),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = _entries.isEmpty || !_currentEntry.isPhotoEntry
        ? '文件预览'
        : _currentFile.name.replaceFirst(RegExp(r'\.[^.]+$'), '');
    return Scaffold(
      backgroundColor: _viewerBackground,
      appBar: AppBar(
        backgroundColor: _viewerBackground,
        foregroundColor: Colors.white,
        title: Text(title, overflow: TextOverflow.ellipsis),
        actions: [
          GalleryOverflowMenu(
            controller: widget.controller,
            isDemo: widget.isDemo,
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: LayoutBuilder(builder: _body),
      ),
    );
  }
}

enum _SaveStatus { idle, saving, queued, saved, failed }

final class _MemberSaveState {
  _SaveStatus status = _SaveStatus.idle;
  String? path;
  String? error;
}

class _SavedOriginal extends StatefulWidget {
  const _SavedOriginal({
    required this.path,
    required this.read,
    required this.fallback,
    super.key,
  });

  final String path;
  final Future<Uint8List> Function(String path)? read;
  final Widget fallback;

  @override
  State<_SavedOriginal> createState() => _SavedOriginalState();
}

class _SavedOriginalState extends State<_SavedOriginal> {
  Future<Uint8List>? _bytes;

  @override
  void didUpdateWidget(_SavedOriginal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path) _bytes = null;
  }

  @override
  Widget build(BuildContext context) {
    final read = widget.read;
    if (read == null) {
      return SavedPhoto.file(
        File(widget.path),
        key: const ValueKey('saved-original-image'),
        errorBuilder: (_, _, _) => widget.fallback,
      );
    }
    return FutureBuilder<Uint8List>(
      key: const ValueKey('saved-original-image'),
      future: _bytes ??= read(widget.path),
      builder: (context, snapshot) {
        if (snapshot.hasError || !snapshot.hasData) {
          return widget.fallback;
        }
        return SavedPhoto.bytes(
          snapshot.data!,
          filename: widget.path,
          errorBuilder: (_, _, _) => widget.fallback,
        );
      },
    );
  }
}
