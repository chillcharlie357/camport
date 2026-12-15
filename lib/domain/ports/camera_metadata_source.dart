import '../models/camera_file.dart';

/// One metadata-only refresh result.
///
/// [files] is the full set for a completed refresh. A progress callback may
/// carry a partial set while [complete] is false; callers must never persist or
/// replace a complete snapshot with that partial result.
final class CameraMetadataRefresh {
  CameraMetadataRefresh({
    required List<CameraFile> files,
    Set<String> removedIds = const {},
    Set<String> addedIds = const {},
    this.complete = true,
    this.usedFullScan = false,
    this.handleStabilityVerified = false,
    this.sourceSignature,
  }) : files = List<CameraFile>.unmodifiable(files),
       removedIds = Set<String>.unmodifiable(removedIds),
       addedIds = Set<String>.unmodifiable(addedIds);

  final List<CameraFile> files;
  final Set<String> removedIds;
  final Set<String> addedIds;
  final bool complete;

  /// True when cached metadata could not be trusted and every object was read.
  final bool usedFullScan;

  /// False when handle reuse/change could not be checked against the cache.
  final bool handleStabilityVerified;

  /// Opaque storage-layout fingerprint to persist with this complete result.
  final String? sourceSignature;
}

typedef CameraMetadataProgress = void Function(CameraMetadataRefresh progress);

abstract interface class CameraMetadataIdentity {
  String? get metadataSignature;
  Object? get metadataSession;
}

/// Optional live state exposed while a metadata scan is competing for PTP.
abstract interface class CameraMetadataActivity {
  bool get metadataScanActive;
}

/// Camera adapters that can refresh a complete metadata set without fetching
/// image bytes. Implementations should prefer a handle diff over a full rescan.
abstract interface class CameraMetadataSource {
  Future<CameraMetadataRefresh> refreshMetadata({
    required Map<String, CameraFile> cached,
    String? cachedSignature,
    bool forceFull = false,
    CameraMetadataProgress? onProgress,
  });
}
