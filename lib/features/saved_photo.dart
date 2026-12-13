import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../data/png_orientation.dart';

class SavedPhoto extends StatefulWidget {
  const SavedPhoto.file(
    this.file, {
    required this.errorBuilder,
    this.cacheWidth,
    super.key,
  })  : bytes = null,
        filename = null;

  const SavedPhoto.bytes(
    Uint8List this.bytes, {
    required this.filename,
    required this.errorBuilder,
    this.cacheWidth,
    super.key,
  }) : file = null;

  final File? file;
  final Uint8List? bytes;
  final String? filename;
  final ImageErrorWidgetBuilder errorBuilder;
  final int? cacheWidth;

  @override
  State<SavedPhoto> createState() => _SavedPhotoState();
}

Future<DisplayPng> _readPng(Uint8List bytes) =>
    Isolate.run(() => splitPngOrientation(bytes));

class _SavedPhotoState extends State<SavedPhoto> {
  Future<DisplayPng>? _png;

  @override
  void didUpdateWidget(SavedPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_identity(oldWidget) != _identity(widget)) _png = null;
  }

  String? _identity(SavedPhoto widget) =>
      widget.file?.path ?? widget.filename;

  @override
  Widget build(BuildContext context) {
    final name = widget.file?.path ?? widget.filename ?? '';
    if (!name.toLowerCase().endsWith('.png')) {
      final bytes = widget.bytes;
      if (bytes != null) {
        return Image.memory(
          bytes,
          fit: BoxFit.contain,
          cacheWidth: widget.cacheWidth,
          errorBuilder: widget.errorBuilder,
        );
      }
      return Image.file(
        widget.file!,
        fit: BoxFit.contain,
        cacheWidth: widget.cacheWidth,
        errorBuilder: widget.errorBuilder,
      );
    }
    return FutureBuilder<DisplayPng>(
      key: ValueKey(name),
      future: _png ??=
          _readPng(widget.bytes ?? widget.file!.readAsBytesSync()),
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
