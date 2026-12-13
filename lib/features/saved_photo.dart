import 'dart:io';
import 'dart:isolate';

import 'package:flutter/widgets.dart';

import '../data/png_orientation.dart';

class SavedPhoto extends StatefulWidget {
  const SavedPhoto(
    this.file, {
    required this.errorBuilder,
    this.cacheWidth,
    super.key,
  });

  final File file;
  final ImageErrorWidgetBuilder errorBuilder;
  final int? cacheWidth;

  @override
  State<SavedPhoto> createState() => _SavedPhotoState();
}

Future<DisplayPng> _readPng(File file) =>
    Isolate.run(() => splitPngOrientation(file.readAsBytesSync()));

class _SavedPhotoState extends State<SavedPhoto> {
  Future<DisplayPng>? _png;

  @override
  void didUpdateWidget(SavedPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.file.path != widget.file.path) _png = null;
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    if (!file.path.toLowerCase().endsWith('.png')) {
      return Image.file(
        file,
        fit: BoxFit.contain,
        cacheWidth: widget.cacheWidth,
        errorBuilder: widget.errorBuilder,
      );
    }
    return FutureBuilder<DisplayPng>(
      key: ValueKey(file.path),
      future: _png ??= _readPng(file),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return widget.errorBuilder(
            context,
            snapshot.error!,
            snapshot.stackTrace,
          );
        }
        final png = snapshot.data;
        if (png == null) return const SizedBox.shrink();
        final image = Image.memory(
          png.bytes,
          fit: BoxFit.contain,
          cacheWidth: widget.cacheWidth,
          errorBuilder: widget.errorBuilder,
        );
        final turns = switch (png.orientation) {
          3 || 4 => 2,
          5 || 6 => 1,
          7 || 8 => 3,
          _ => 0,
        };
        final rotated = RotatedBox(quarterTurns: turns, child: image);
        return switch (png.orientation) {
          2 || 4 || 5 || 7 => Transform.flip(flipX: true, child: rotated),
          _ => rotated,
        };
      },
    );
  }
}
