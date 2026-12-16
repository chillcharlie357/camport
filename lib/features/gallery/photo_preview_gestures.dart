import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../domain/models/camera_file.dart';

/// T07 opens the shooting-details sheet from the fit-scale up-swipe gesture.
typedef PhotoPreviewDetailsCallback = void Function(CameraFile file);

const Duration photoPreviewRouteDuration = Duration(milliseconds: 240);
const Duration photoPreviewZoomDuration = Duration(milliseconds: 220);
const Duration photoPreviewPageDuration = Duration(milliseconds: 220);
const Duration photoPreviewImageTransitionDuration = Duration(
  milliseconds: 180,
);
const Duration photoPreviewDismissDuration = Duration(milliseconds: 200);

const double photoPreviewMaxZoom = 4.0;
const double photoPreviewDoubleTapZoom = 2.0;
const double photoPreviewDismissDistance = 72.0;
const double photoPreviewDismissVelocity = 700.0;
const double photoPreviewDetailsDistance = 56.0;
const double photoPreviewDetailsVelocity = 650.0;

ValueKey<String> photoPreviewHeroTag(String fileId) =>
    ValueKey<String>('photo-preview-hero-$fileId');

bool photoPreviewMotionDisabled(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context);

Duration photoPreviewMotionDuration(BuildContext context, Duration duration) =>
    photoPreviewMotionDisabled(context) ? Duration.zero : duration;

/// Matrix for a double-tap zoom that keeps the tapped viewport point fixed.
Matrix4 photoPreviewZoomMatrix({
  required Offset focalPoint,
  required Size viewport,
  double scale = photoPreviewDoubleTapZoom,
  double maxScale = photoPreviewMaxZoom,
}) {
  final upper = maxScale.clamp(1.0, photoPreviewMaxZoom).toDouble();
  final clampedScale = scale.clamp(1.0, upper).toDouble();
  if (clampedScale <= 1.0001) return Matrix4.identity();
  final minX = viewport.width * (1 - clampedScale);
  final minY = viewport.height * (1 - clampedScale);
  final tx = (focalPoint.dx * (1 - clampedScale)).clamp(minX, 0.0).toDouble();
  final ty = (focalPoint.dy * (1 - clampedScale)).clamp(minY, 0.0).toDouble();
  return Matrix4.diagonal3Values(clampedScale, clampedScale, 1)
    ..setTranslationRaw(tx, ty, 0);
}

/// Largest meaningful zoom for an image at its current fit scale.
///
/// A decoded thumbnail or preview cannot gain detail beyond its own pixels,
/// so the fixed 4x cap is reduced when the image has fewer pixels than the
/// viewport. Unknown dimensions keep the fixed cap while data is loading.
double photoPreviewZoomLimit({
  required Size viewport,
  int? imageWidth,
  int? imageHeight,
}) {
  if (imageWidth == null ||
      imageHeight == null ||
      imageWidth <= 0 ||
      imageHeight <= 0 ||
      viewport.width <= 0 ||
      viewport.height <= 0) {
    return photoPreviewMaxZoom;
  }
  final fitScale = math.min(
    viewport.width / imageWidth,
    viewport.height / imageHeight,
  );
  if (!fitScale.isFinite || fitScale <= 0) return photoPreviewMaxZoom;
  return (1 / fitScale).clamp(1.0, photoPreviewMaxZoom).toDouble();
}

double photoPreviewDoubleTapScale({
  required Size viewport,
  int? imageWidth,
  int? imageHeight,
}) {
  final limit = photoPreviewZoomLimit(
    viewport: viewport,
    imageWidth: imageWidth,
    imageHeight: imageHeight,
  );
  return math.min(photoPreviewDoubleTapZoom, limit);
}

/// Keeps a zoomed image inside the viewport after rotation.
Matrix4 photoPreviewClampMatrix(
  Matrix4 matrix,
  Size viewport, {
  double maxScale = photoPreviewMaxZoom,
}) {
  var scale = matrix.getMaxScaleOnAxis();
  if (scale <= 1.0001) return Matrix4.identity();
  var result = matrix;
  final upper = maxScale.clamp(1.0, photoPreviewMaxZoom).toDouble();
  if (scale > upper + 0.0001) {
    final center = viewport.center(Offset.zero);
    final adjust = Matrix4.identity()
      ..translateByDouble(center.dx, center.dy, 0, 1)
      ..scaleByDouble(upper / scale, upper / scale, 1, 1)
      ..translateByDouble(-center.dx, -center.dy, 0, 1);
    result = adjust * matrix;
    scale = result.getMaxScaleOnAxis();
  }
  final translation = result.getTranslation();
  final minX = viewport.width * (1 - scale);
  final minY = viewport.height * (1 - scale);
  final tx = translation.x.clamp(minX, 0.0).toDouble();
  final ty = translation.y.clamp(minY, 0.0).toDouble();
  if ((tx - translation.x).abs() < 0.01 && (ty - translation.y).abs() < 0.01) {
    return result;
  }
  return result.clone()..setTranslationRaw(tx, ty, 0);
}

bool photoPreviewMatrixDiffers(Matrix4 a, Matrix4 b, {double epsilon = 0.001}) {
  for (var index = 0; index < 16; index++) {
    if ((a.storage[index] - b.storage[index]).abs() > epsilon) return true;
  }
  return false;
}

double photoPreviewFollowVerticalOffset(double current, double delta) =>
    current + delta;

enum PhotoPreviewVerticalGesture { cancel, showDetails, dismiss }

PhotoPreviewVerticalGesture resolvePhotoPreviewVerticalGesture({
  required double offset,
  required double velocity,
}) {
  if (offset >= photoPreviewDismissDistance &&
      velocity > -photoPreviewDismissVelocity) {
    return PhotoPreviewVerticalGesture.dismiss;
  }
  if (velocity >= photoPreviewDismissVelocity && offset > 12) {
    return PhotoPreviewVerticalGesture.dismiss;
  }
  if (-offset >= photoPreviewDetailsDistance &&
      velocity < photoPreviewDetailsVelocity) {
    return PhotoPreviewVerticalGesture.showDetails;
  }
  if (velocity <= -photoPreviewDetailsVelocity && offset < -12) {
    return PhotoPreviewVerticalGesture.showDetails;
  }
  return PhotoPreviewVerticalGesture.cancel;
}

SpringSimulation photoPreviewSpringBack({
  required double start,
  double velocity = 0,
}) => SpringSimulation(
  SpringDescription.withDampingRatio(mass: 1, stiffness: 320, ratio: 0.9),
  start,
  0,
  velocity.clamp(-2000.0, 2000.0).toDouble(),
);

PageRoute<void> photoPreviewRoute({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  final motionDisabled = photoPreviewMotionDisabled(context);
  final duration = motionDisabled ? Duration.zero : photoPreviewRouteDuration;
  return PageRouteBuilder<void>(
    transitionDuration: duration,
    reverseTransitionDuration: duration,
    pageBuilder: (context, animation, secondaryAnimation) => builder(context),
    transitionsBuilder: (context, animation, secondaryAnimation, child) {
      if (motionDisabled) return child;
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
        reverseCurve: Curves.easeInCubic,
      );
      return FadeTransition(opacity: curved, child: child);
    },
  );
}

/// Crossfades a newly decoded preview frame over its thumbnail fallback.
class PhotoPreviewFrameFade extends StatefulWidget {
  const PhotoPreviewFrameFade({
    required this.child,
    required this.duration,
    this.fallback,
    super.key,
  });

  final Widget child;
  final Widget? fallback;
  final Duration duration;

  @override
  State<PhotoPreviewFrameFade> createState() => _PhotoPreviewFrameFadeState();
}

class _PhotoPreviewFrameFadeState extends State<PhotoPreviewFrameFade>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration);
    _start();
  }

  @override
  void didUpdateWidget(covariant PhotoPreviewFrameFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.duration != widget.duration) {
      _controller.duration = widget.duration;
      if (widget.duration == Duration.zero) {
        _controller.value = 1;
      }
    }
    if (oldWidget.fallback == null &&
        widget.fallback != null &&
        !_controller.isAnimating &&
        _controller.value < 1) {
      _start();
    }
  }

  void _start() {
    if (widget.fallback == null || widget.duration == Duration.zero) {
      _controller.value = 1;
      return;
    }
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fallback = widget.fallback;
    if (fallback == null || widget.duration == Duration.zero) {
      return widget.child;
    }
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child,
      builder: (context, child) {
        final opacity = Curves.easeOut.transform(_controller.value);
        return Stack(
          fit: StackFit.expand,
          children: [
            ExcludeSemantics(
              child: Opacity(opacity: 1 - opacity, child: fallback),
            ),
            Opacity(opacity: opacity, child: child),
          ],
        );
      },
    );
  }
}
