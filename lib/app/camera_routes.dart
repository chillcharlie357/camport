import 'dart:async';

import 'package:flutter/material.dart';

import '../features/gallery/camera_calendar_controller.dart';
import '../features/gallery/camera_calendar_screen.dart';
import '../features/import_queue/import_queue_screen.dart';
import 'app_runtime.dart';

/// Opens the real camera calendar for a connected or cached camera.
Future<void> openCameraCalendar(
  BuildContext context,
  AppRuntime runtime,
  String cameraId, {
  bool cachedOnly = false,
}) {
  final profile = runtime.savedProfiles
      .where((p) => p.id == cameraId)
      .firstOrNull;
  final adapter = runtime.galleryAdapter(cameraId);
  final calendar = cachedOnly
      ? CameraCalendarController(
          adapter: adapter,
          cameraId: cameraId,
          store: runtime.metadataStore,
          cachedOnly: true,
        )
      : runtime.calendarController(cameraId);
  final namespace = cachedOnly ? null : runtime.thumbnailNamespace;
  final routeToken = cachedOnly ? null : runtime.acquireCameraRoute();
  try {
    return Navigator.of(context)
        .push<void>(
          MaterialPageRoute<void>(
            builder: (calendarContext) => CameraCalendarScreen(
              calendar: calendar,
              adapter: adapter,
              cameraName: profile?.displayName,
              cameraId: cameraId,
              diskCache: namespace == null ? null : runtime.cache,
              cacheNamespace: namespace,
              onImport: (files, target) =>
                  runtime.importFiles(cameraId, files, target: target),
              onImportForView: (files) =>
                  runtime.importForPreview(cameraId, files),
              onRetryDownload: (file, job) =>
                  runtime.retryPreviewDownload(cameraId, file, job),
              onReadSavedPhoto: runtime.readSavedPhoto,
              importedJobs: () => runtime.queue.jobs,
              readImportedPhoto: runtime.readLocalPhoto,
              resolveDestination: runtime.importDestination,
              hasSharedStorage: runtime.hasSharedStorage,
              onOpenQueue: () => openImportQueue(calendarContext, runtime),
              activity: runtime,
              isTransferring: () => runtime.queue.isRunning,
              isConnected: () =>
                  !cachedOnly &&
                  runtime.connected &&
                  runtime.profile?.id == cameraId,
              connectionEpoch: () => runtime.connectionEpoch,
              networkNotice: () => runtime.cameraNetworkNotice,
              reconnectStatus: () => (
                pending: runtime.autoReconnectPending,
                inFlight: runtime.autoReconnectInFlight,
                exhausted: runtime.autoReconnectExhausted,
                error: runtime.autoReconnectError,
                retries: runtime.autoReconnectRetries,
                maxRetries: runtime.autoReconnectMaxRetries,
              ),
              onRetryReconnect: () => unawaited(runtime.retryReconnect()),
              disposeCalendar: cachedOnly,
            ),
          ),
        )
        .whenComplete(() {
          if (routeToken != null) runtime.releaseCameraRoute(routeToken);
        });
  } catch (_) {
    if (routeToken != null) runtime.releaseCameraRoute(routeToken);
    rethrow;
  }
}

Future<void> openImportQueue(BuildContext context, AppRuntime runtime) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => ImportQueueScreen(runtime: runtime),
    ),
  );
}
