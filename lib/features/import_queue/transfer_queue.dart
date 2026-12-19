import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../../domain/models/camera_file.dart';
import '../../domain/models/gallery_entry.dart' show isPhoto, photoIdentity;
import '../../domain/models/transfer_job.dart';
import '../../domain/models/transfer_progress.dart';
import '../../domain/ports/camera_adapter.dart';
import '../../domain/ports/import_destination.dart';
import '../../data/dev_log.dart';
import '../../data/local/thumbnail_disk_cache.dart';

final class TransferQueueAddResult {
  const TransferQueueAddResult({
    required this.added,
    required this.reused,
    required this.jobs,
    required this.byFileId,
  });

  /// Newly created jobs that will be downloaded by the queue.
  final List<TransferJob> added;

  /// Existing matching jobs, either still in-flight or completed and verified.
  final List<TransferJob> reused;

  /// Jobs in the caller's selection order, including newly added and reused.
  final List<TransferJob> jobs;

  /// Caller-supplied file id → the job that represents that physical source.
  ///
  /// A completed job may carry the camera handle from an earlier session while
  /// the current camera returns a new handle for the same verified source.
  final Map<String, TransferJob> byFileId;

  static const empty = TransferQueueAddResult(
    added: [],
    reused: [],
    jobs: [],
    byFileId: {},
  );

  bool get isEmpty => jobs.isEmpty;
}

final class TemporaryTransferSummary {
  const TemporaryTransferSummary({
    required this.totalBytes,
    required this.cleanableBytes,
    required this.protectedBytes,
    required this.trackedFileCount,
    required this.cleanableJobCount,
    required this.orphanFileCount,
    required this.orphanBytes,
    this.cleanupScope,
  });

  static const empty = TemporaryTransferSummary(
    totalBytes: 0,
    cleanableBytes: 0,
    protectedBytes: 0,
    trackedFileCount: 0,
    cleanableJobCount: 0,
    orphanFileCount: 0,
    orphanBytes: 0,
  );

  final int totalBytes;
  final int cleanableBytes;
  final int protectedBytes;
  final int trackedFileCount;
  final int cleanableJobCount;
  final int orphanFileCount;
  final int orphanBytes;
  final TemporaryCleanupScope? cleanupScope;

  bool get hasFiles => trackedFileCount > 0 || orphanFileCount > 0;
  bool get hasCleanable => cleanableJobCount > 0 || orphanFileCount > 0;
}

final class TemporaryCleanupScope {
  const TemporaryCleanupScope._({
    required this._jobPartials,
    required this._orphanPartials,
  });

  final Map<String, String> _jobPartials;
  final Set<String> _orphanPartials;
}

final class TemporaryCleanupResult {
  const TemporaryCleanupResult({
    required this.removedFiles,
    required this.removedJobPartials,
    required this.removedOrphans,
    required this.freedBytes,
    required this.failures,
  });

  final int removedFiles;
  final int removedJobPartials;
  final int removedOrphans;
  final int freedBytes;
  final List<String> failures;

  bool get hasFailures => failures.isNotEmpty;
  String? get errorMessage =>
      failures.isEmpty ? null : '部分临时文件无法清理：${failures.join('；')}';
}

bool transferJobIsActive(TransferJob job) =>
    job.state.isInFlight || job.state == TransferState.interrupted;

/// Whether [job] belongs to the same physical source file and import target.
///
/// Reuse stays target-aware: the same camera file imported into another target
/// is a distinct import. Completed jobs match by durable source identity even
/// when the camera assigns a new handle after reconnecting.
bool transferJobMatchesSource(
  TransferJob job, {
  required String? cameraId,
  required CameraFile file,
  required Directory destination,
  required String targetKind,
  required String targetId,
}) {
  if ((cameraId != null && job.cameraId != cameraId) ||
      job.targetKind != targetKind ||
      job.targetId != targetId ||
      job.sourceVersion != file.thumbnailKey ||
      job.totalBytes != file.byteLength ||
      job.sourceCapturedAt?.toUtc() != file.capturedAt?.toUtc() ||
      File(job.destinationPath).parent.absolute.path !=
          destination.absolute.path) {
    return false;
  }
  if (job.state != TransferState.completed) {
    return transferJobIsActive(job) &&
        job.cameraFileId == file.id &&
        (job.sourceName == null || job.sourceName == file.name) &&
        (job.sourceDirectory == null || job.sourceDirectory == file.directory);
  }
  // A completed job is only reused when every source identity field matches
  // and the camera supplied a non-empty source version. Local checksums can
  // only prove local bytes, not that the camera file was not rewritten.
  return job.sourceVersion != null &&
      job.sourceVersion!.isNotEmpty &&
      job.sourceName == file.name &&
      job.sourceDirectory == file.directory;
}

/// Synchronous summary predicate matching the queue's reuse decision. The
/// queue still re-verifies published bytes before actually reusing a completed
/// job.
bool transferJobCoversSource(
  TransferJob job, {
  required String? cameraId,
  required CameraFile file,
  required Directory destination,
  required String targetKind,
  required String targetId,
}) =>
    transferJobMatchesSource(
      job,
      cameraId: cameraId,
      file: file,
      destination: destination,
      targetKind: targetKind,
      targetId: targetId,
    ) &&
    (job.state != TransferState.completed ||
        job.verification != PublicationStatus.unknown);

/// A single-owner durable queue. Use one instance per dedicated state directory.
///
/// [add] and [retry] only save intent. [start]/[resume] run serially until idle.
/// Each download resolves an adapter anew; the resolver must validate the source
/// identity (including version/length/capture time) before returning it.
final class TransferQueue extends ChangeNotifier {
  TransferQueue({
    required this.directory,
    required this.resolveAdapter,
    this.resolveDestination,
    this.onStart,
    this.onStop,
    this.onProgress,
    DateTime Function()? now,
  }) : _now = now ?? _utcNow {
    ready = _load();
  }

  static const temporaryRetention = Duration(days: 7);

  static DateTime _utcNow() => DateTime.now().toUtc();

  final Directory directory;
  final Future<CameraAdapter> Function(TransferJob) resolveAdapter;
  final ImportDestination Function(TransferJob)? resolveDestination;
  final Future<void> Function(int pending)? onStart;
  final Future<void> Function()? onStop;
  final Future<void> Function(TransferJob)? onProgress;
  final DateTime Function() _now;
  late final Future<void> ready;
  final List<TransferJob> _jobs = [];
  Future<void> _writes = Future<void>.value();
  Future<void>? _runner;
  Future<void>? _closing;
  _Attempt? _active;
  final List<_JobRunRequest> _jobRequests = [];
  final Set<String> _pausedJobs = {};
  bool _wanted = false;
  bool _closed = false;
  bool _running = false;
  String? _recoveryWarning;
  String? _temporaryCleanupWarning;

  List<TransferJob> get jobs => List.unmodifiable(_jobs);
  bool get isRunning => _running;

  /// A backup was used; corrupt files are retained for diagnosis. If all copies
  /// are corrupt, [ready] throws instead of silently starting an empty queue.
  String? get recoveryWarning => _recoveryWarning;
  String? get temporaryCleanupWarning => _temporaryCleanupWarning;

  File get _state => File('${directory.path}/queue.json');
  File get _backup => File('${directory.path}/queue.json.bak');

  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _writes.then((_) => action());
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  void _checkOpen() {
    if (_closed) throw StateError('TransferQueue is closed');
  }

  void _notify() {
    if (!_closed) notifyListeners();
  }

  TransferJob _job(String id) => _jobs.firstWhere(
    (j) => j.id == id,
    orElse: () => throw ArgumentError.value(id, 'jobId', 'Unknown transfer'),
  );

  void _replace(TransferJob job) {
    _jobs[_jobs.indexWhere((j) => j.id == job.id)] = job;
  }

  ImportDestination _target(TransferJob job) {
    final target = job.targetKind == 'appPrivate'
        ? PrivateImportDestination(Directory(job.targetId))
        : resolveDestination?.call(job) ??
              (throw StateError('无法访问保存目标：${job.targetKind}'));
    if (target.kind != job.targetKind ||
        target.identity != job.targetId ||
        target.directory.absolute.path !=
            File(job.destinationPath).parent.absolute.path) {
      throw StateError('Import target no longer matches saved job');
    }
    return target;
  }

  // Keep private renames on the same volume. Other targets must never
  // expose a partially downloaded original in their final directory.
  String _stagingDirectory(String kind, String destinationPath) =>
      kind == 'appPrivate'
      ? File(destinationPath).parent.path
      : '${directory.absolute.path}/staging';

  String _temporaryPathFor(String kind, String destinationPath, String id) =>
      '${_stagingDirectory(kind, destinationPath)}/.camera-$id.part';

  String _canonicalTemporaryPath(TransferJob job) =>
      _temporaryPathFor(job.targetKind, job.destinationPath, job.id);

  bool _isExactManagedPartial(TransferJob job) {
    final path = job.temporaryPath;
    if (path == null) return false;
    return _normalizedPath(path) ==
            _normalizedPath(_canonicalTemporaryPath(job)) &&
        _basename(path) == '.camera-${job.id}.part';
  }

  Future<List<TransferJob>> add({
    required String cameraId,
    String? thumbnailNamespace,
    required List<CameraFile> files,
    Directory? destination,
    ImportDestination? target,
  }) async => (await addOrReuse(
    cameraId: cameraId,
    thumbnailNamespace: thumbnailNamespace,
    files: files,
    destination: destination,
    target: target,
  )).added;

  Future<TransferQueueAddResult> addOrReuse({
    required String cameraId,
    String? thumbnailNamespace,
    required List<CameraFile> files,
    Directory? destination,
    ImportDestination? target,
  }) async {
    _checkOpen();
    await ready;
    return _exclusive(() async {
      _checkOpen();
      if (cameraId.isEmpty) throw ArgumentError('cameraId is empty');
      if ((destination == null) == (target == null)) {
        throw ArgumentError('Specify exactly one import destination');
      }
      final selected = target ?? PrivateImportDestination(destination!);
      if (selected.kind.isEmpty ||
          selected.identity.isEmpty ||
          !selected.directory.isAbsolute ||
          (selected.kind != 'appPrivate' && resolveDestination == null)) {
        throw ArgumentError('Invalid import target');
      }
      if (files.any((f) => f.byteLength < 0)) {
        throw ArgumentError('Original file length must be nonnegative');
      }
      // The queue must never save a job that it would reject on restart.
      if (files.any(
        (f) =>
            f.name.isEmpty ||
            f.name.length > 1024 ||
            f.name.contains(RegExp(r'[/\\\x00]')) ||
            (f.directory?.length ?? 0) > 2048,
      )) {
        throw ArgumentError('Invalid camera source name or directory');
      }
      final additions = <TransferJob>[];
      final reused = <TransferJob>[];
      final affected = <TransferJob>[];
      final byFileId = <String, TransferJob>{};
      final occupied = _jobs
          .map((j) => j.destinationPath.toLowerCase())
          .toSet();
      for (final file in files) {
        if (byFileId.containsKey(file.id)) continue;
        if (file.thumbnailKey != null &&
            await _alreadyImported(
              cameraId: cameraId,
              file: file,
              destination: selected.directory,
              targetKind: selected.kind,
              targetId: selected.identity,
              additions: additions,
              onReused: (job, inCurrentBatch) {
                byFileId[file.id] = job;
                if (inCurrentBatch || affected.any((j) => j.id == job.id)) {
                  return;
                }
                affected.add(job);
                reused.add(job);
              },
            )) {
          continue;
        }
        final id = _newId();
        final path = await _availableName(
          selected,
          _safeName(file.name),
          occupied,
        );
        occupied.add(path.toLowerCase());
        final createdAt = _now().toUtc();
        additions.add(
          TransferJob(
            id: id,
            cameraFileId: file.id,
            cameraId: cameraId,
            fileName: _basename(path),
            sourceVersion: file.thumbnailKey,
            thumbnailCacheKey: thumbnailNamespace == null
                ? null
                : ThumbnailDiskCache.keyFor(
                    thumbnailNamespace,
                    file.id,
                    file.thumbnailKey,
                    file.byteLength,
                    file.capturedAt,
                  ),
            sourceCapturedAt: file.capturedAt,
            sourceName: file.name,
            sourceDirectory: file.directory,
            photoIdentity: isPhoto(file)
                ? photoIdentity(file, cameraId: cameraId)
                : null,
            destinationPath: path,
            targetKind: selected.kind,
            targetId: selected.identity,
            publishState: PublishState.pending,
            temporaryPath: _temporaryPathFor(selected.kind, path, id),
            state: TransferState.queued,
            bytesTransferred: 0,
            totalBytes: file.byteLength,
            attemptCount: 0,
            lastActivityAt: createdAt,
          ),
        );
        affected.add(additions.last);
        byFileId[file.id] = additions.last;
        // Apply the same schema rules used on restart before publishing state.
        final saved = TransferJob.fromJson(additions.last.toJson());
        _validateStoredPaths(saved);
        _target(saved);
      }
      if (additions.isNotEmpty) {
        // Publish the new jobs only after durable save succeeds.
        await _save([..._jobs, ...additions]);
        _jobs.addAll(additions);
        assert(
          devLog(
            () => DiagnosticEvent(
              event: DiagnosticEvents.importBatchAdded,
              fields: {
                'batch_size': additions.length,
                'reused': reused.length,
                'queued': _jobs.where(_eligible).length,
              },
            ),
          ),
        );
        _notify();
      }
      return TransferQueueAddResult(
        added: List.unmodifiable(additions),
        reused: List.unmodifiable(reused),
        jobs: List.unmodifiable(affected),
        byFileId: Map.unmodifiable(byFileId),
      );
    });
  }

  Future<bool> _alreadyImported({
    required String cameraId,
    required CameraFile file,
    required Directory destination,
    required String targetKind,
    required String targetId,
    required List<TransferJob> additions,
    required void Function(TransferJob job, bool inCurrentBatch) onReused,
  }) async {
    final additionIds = {for (final job in additions) job.id};
    for (final job in [..._jobs, ...additions]) {
      final inCurrentBatch = additionIds.contains(job.id);
      if (transferJobMatchesSource(
        job,
        cameraId: cameraId,
        file: file,
        destination: destination,
        targetKind: targetKind,
        targetId: targetId,
      )) {
        if (transferJobIsActive(job)) {
          onReused(job, inCurrentBatch);
          return true;
        }
        if (job.state == TransferState.completed &&
            await _verifyCompletedJob(job)) {
          onReused(job, inCurrentBatch);
          return true;
        }
      }
    }
    return false;
  }

  Future<bool> _verifyCompletedJob(TransferJob job) async {
    if (job.publishState != PublishState.published || job.checksum == null) {
      return false;
    }
    try {
      final target = _target(job);
      if (target is SharedImportDestination) {
        final publication = await target.verifyPublication(job);
        if (publication.status != PublicationStatus.matched) return false;
        final content = await target.verifyContent(job);
        return content.status == PublicationStatus.matched;
      }
      return await target.isPublished(job);
    } catch (_) {
      return false;
    }
  }

  Future<void> start() {
    _checkOpen();
    _pausedJobs.clear();
    _wanted = true;
    if (_runner != null) return _runner!;
    final future = _run();
    _runner = future;
    return future;
  }

  Future<void> resume() => start();

  Future<void> pause() async {
    if (_closed) return;
    _wanted = false;
    _completeJobRequests();
    _active?.abort();
    await _runner;
    await ready;
    await _writes;
  }

  /// Pauses only [jobId]. Other jobs keep their own state; pausing the active
  /// job stops the current run without starting unrelated jobs.
  Future<void> pauseJob(String jobId) async {
    _checkOpen();
    await ready;
    _pausedJobs.add(jobId);
    final active = _active;
    if (active?.id == jobId) {
      _wanted = false;
      active!.abort();
      await active.finished.future;
    }
    await _exclusive(() async {
      final job = _job(jobId);
      if (job.state != TransferState.queued &&
          job.state != TransferState.connecting &&
          job.state != TransferState.copying) {
        return;
      }
      final next = job.copyWith(
        state: TransferState.interrupted,
        lastError: 'Paused; partial retained for resume',
        lastActivityAt: _now(),
      );
      await _save(_with(next));
      _replace(next);
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.importJobInterrupted,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.warning,
            context: DiagnosticContext(jobId: next.id),
            fields: {
              'bytes_transferred': next.bytesTransferred,
              'total_bytes': next.totalBytes,
              'attempt_count': next.attemptCount,
              'retryable': true,
            },
          ),
        ),
      );
      _notify();
    });
  }

  /// Resumes only [jobId] from a queued or interrupted state. Unrelated queued
  /// or interrupted jobs are left untouched for a later global or explicit run.
  Future<void> resumeJob(String jobId) async {
    _checkOpen();
    await ready;
    final job = _job(jobId);
    if (!job.state.isRunnable || _active?.id == jobId) return;
    _pausedJobs.remove(jobId);
    await _requestJobRun(jobId);
  }

  /// Requeues and runs only [jobId]; other jobs are never started implicitly.
  Future<void> retryJob(String jobId) async {
    _checkOpen();
    await ready;
    final current = _job(jobId);
    if (current.state == TransferState.completed || _active?.id == jobId) {
      return;
    }
    await retry(jobId);
    _pausedJobs.remove(jobId);
    await _requestJobRun(jobId);
  }

  Future<void> retry(String jobId) async {
    _checkOpen();
    await ready;
    await _exclusive(() async {
      final job = _job(jobId);
      if (job.state == TransferState.completed || _active?.id == jobId) return;
      final next = job.copyWith(
        state: TransferState.queued,
        temporaryPath: job.temporaryPath == null
            ? _canonicalTemporaryPath(job)
            : null,
        lastActivityAt: _now(),
        clearError: true,
      );
      await _save(_with(next));
      _replace(next);
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.importJobRetryRequested,
            context: DiagnosticContext(jobId: next.id),
          ),
        ),
      );
      _notify();
    });
  }

  /// Current managed `.part` occupation. [cleanableBytes] includes paused,
  /// failed, and cancelled pending jobs plus orphan CamPort partials that only
  /// an explicit user cleanup may remove.
  Future<TemporaryTransferSummary> temporarySummary() async {
    _checkOpen();
    await ready;
    return _computeTemporarySummary(List<TransferJob>.of(_jobs));
  }

  Future<TemporaryTransferSummary> _computeTemporarySummary(
    List<TransferJob> jobs,
  ) async {
    var totalBytes = 0;
    var cleanableBytes = 0;
    var protectedBytes = 0;
    var trackedFileCount = 0;
    var cleanableJobCount = 0;
    final identities = await _temporaryPathIdentities(jobs);
    final destinationIdentities = await _destinationPathIdentities(jobs);
    final referenceCounts = <String, int>{};
    for (final identity in identities.values) {
      referenceCounts[identity] = (referenceCounts[identity] ?? 0) + 1;
    }
    final confirmedJobs = <String, String>{};
    for (final job in jobs) {
      final path = job.temporaryPath;
      if (path == null) continue;
      final identity = identities[job.id]!;
      final cleanable =
          _isJobCleanable(job) &&
          referenceCounts[identity] == 1 &&
          !destinationIdentities.contains(identity);
      if (cleanable) confirmedJobs[job.id] = identity;
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        continue;
      }
      int length;
      try {
        length = await File(path).length();
      } on FileSystemException {
        continue;
      }
      trackedFileCount++;
      totalBytes += length;
      if (cleanable) {
        cleanableJobCount++;
        cleanableBytes += length;
      } else {
        protectedBytes += length;
      }
    }
    final orphans = await _findOrphanPartials({
      ...referenceCounts.keys,
      ...destinationIdentities,
    }, jobs: jobs);
    final orphanBytes = orphans.fold<int>(
      0,
      (sum, partial) => sum + partial.bytes,
    );
    totalBytes += orphanBytes;
    cleanableBytes += orphanBytes;
    return TemporaryTransferSummary(
      totalBytes: totalBytes,
      cleanableBytes: cleanableBytes,
      protectedBytes: protectedBytes,
      trackedFileCount: trackedFileCount,
      cleanableJobCount: cleanableJobCount,
      orphanFileCount: orphans.length,
      orphanBytes: orphanBytes,
      cleanupScope: TemporaryCleanupScope._(
        jobPartials: Map.unmodifiable(confirmedJobs),
        orphanPartials: Set.unmodifiable({
          for (final orphan in orphans) orphan.identity,
        }),
      ),
    );
  }

  /// Deletes only cleanable CamPort partials after explicit confirmation.
  /// Protected, in-flight, publishing, and completed jobs are never touched.
  Future<TemporaryCleanupResult> cleanupTemporaryFiles({
    TemporaryCleanupScope? scope,
  }) async {
    _checkOpen();
    await ready;
    return _exclusive(() async {
      _checkOpen();
      final now = _now().toUtc();
      final failures = <String>[];
      final cleaned = <String, TransferJob>{};
      final identities = await _temporaryPathIdentities(_jobs);
      final destinationIdentities = await _destinationPathIdentities(_jobs);
      final referenceCounts = <String, int>{};
      for (final identity in identities.values) {
        referenceCounts[identity] = (referenceCounts[identity] ?? 0) + 1;
      }
      var removedFiles = 0;
      var removedJobPartials = 0;
      var removedOrphans = 0;
      var freedBytes = 0;
      for (final job in List<TransferJob>.of(_jobs)) {
        if (!_isJobCleanable(job)) continue;
        final identity = identities[job.id];
        if (identity == null || referenceCounts[identity] != 1) continue;
        if (destinationIdentities.contains(identity)) continue;
        if (scope != null && scope._jobPartials[job.id] != identity) continue;
        final path = job.temporaryPath!;
        final type = await FileSystemEntity.type(path, followLinks: false);
        if (type == FileSystemEntityType.notFound) {
          cleaned[job.id] = _cleanedTemporaryJob(job, now);
          removedJobPartials++;
          continue;
        }
        if (type != FileSystemEntityType.file) continue;
        try {
          final length = await File(path).length();
          await File(path).delete();
          removedFiles++;
          removedJobPartials++;
          freedBytes += length;
          cleaned[job.id] = _cleanedTemporaryJob(job, now);
        } on FileSystemException catch (error) {
          failures.add('${_basename(path)}：${error.message}');
        }
      }
      final orphans = await _findOrphanPartials({
        ...referenceCounts.keys,
        ...destinationIdentities,
      });
      for (final orphan in orphans) {
        if (scope != null && !scope._orphanPartials.contains(orphan.identity)) {
          continue;
        }
        try {
          await File(orphan.path).delete();
          removedFiles++;
          removedOrphans++;
          freedBytes += orphan.bytes;
        } on FileSystemException catch (error) {
          failures.add('${_basename(orphan.path)}：${error.message}');
        }
      }
      if (cleaned.isNotEmpty) {
        final next = [for (final job in _jobs) cleaned[job.id] ?? job];
        await _save(next);
        _jobs
          ..clear()
          ..addAll(next);
      }
      _temporaryCleanupWarning = failures.isEmpty
          ? null
          : '部分临时文件无法清理：${failures.join('；')}';
      _notify();
      return TemporaryCleanupResult(
        removedFiles: removedFiles,
        removedJobPartials: removedJobPartials,
        removedOrphans: removedOrphans,
        freedBytes: freedBytes,
        failures: List.unmodifiable(failures),
      );
    });
  }

  bool _isJobCleanable(TransferJob job) {
    // Shared protection matrix for automatic and manual cleanup: only pending
    // publish jobs with an exact managed `.part` are candidates. Active,
    // queued, connecting/copying, verified-pending-publish, publishing or
    // unknown-publish, published, shared-path and unverified partials stay
    // protected. While the queue runs, interrupted jobs may be awaiting the
    // bounded automatic retry and are protected until the run settles.
    if (job.publishState != PublishState.pending ||
        job.unverifiedPartial ||
        (job.state != TransferState.interrupted &&
            job.state != TransferState.failed &&
            job.state != TransferState.cancelled) ||
        !_isExactManagedPartial(job)) {
      return false;
    }
    return !(_running && job.state == TransferState.interrupted);
  }

  TransferJob _cleanedTemporaryJob(TransferJob job, DateTime now) =>
      job.copyWith(
        clearTemporaryPath: true,
        unverifiedPartial: false,
        bytesTransferred: 0,
        clearChecksum: true,
        clearVerification: true,
        lastActivityAt: now,
        lastError: '临时文件已清理，重试时将重新传输',
      );

  Future<List<_OrphanPartial>> _findOrphanPartials(
    Set<String> referenced, {
    Iterable<TransferJob>? jobs,
  }) async {
    final targets = jobs ?? _jobs;
    final directories = <String>{};
    for (final candidate in <String>{
      '${directory.absolute.path}/staging',
      for (final job in targets.toList())
        if (job.targetKind == 'appPrivate')
          _stagingDirectory(job.targetKind, job.destinationPath),
    }) {
      directories.add(_normalizedPath(candidate));
    }
    final orphans = <_OrphanPartial>[];
    final seen = <String>{};
    for (final path in directories) {
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      try {
        await for (final entry in Directory(path).list(followLinks: false)) {
          final name = _basename(entry.path);
          if (!_isManagedPartialName(name)) continue;
          if (await FileSystemEntity.type(entry.path, followLinks: false) !=
              FileSystemEntityType.file) {
            continue;
          }
          final identity = await _pathIdentity(entry.path);
          if (referenced.contains(identity) || !seen.add(identity)) continue;
          try {
            final length = await File(entry.path).length();
            orphans.add(_OrphanPartial(entry.path, identity, length));
          } on FileSystemException {
            continue;
          }
        }
      } on FileSystemException {
        continue;
      }
    }
    return orphans;
  }

  Future<Map<String, String>> _temporaryPathIdentities(
    Iterable<TransferJob> jobs,
  ) async {
    final identities = <String, String>{};
    for (final job in jobs) {
      final path = job.temporaryPath;
      if (path != null) identities[job.id] = await _pathIdentity(path);
    }
    return identities;
  }

  Future<Set<String>> _destinationPathIdentities(
    Iterable<TransferJob> jobs,
  ) async {
    final identities = <String>{};
    for (final job in jobs) {
      identities.add(await _pathIdentity(job.destinationPath));
    }
    return identities;
  }

  Future<void> cancel(String jobId) async {
    _checkOpen();
    await ready;
    final active = _active;
    if (active?.id == jobId) {
      active!.cancelled = true;
      active.abort();
      await active.finished.future;
    }
    await _exclusive(() async {
      final job = _job(jobId);
      if (job.state == TransferState.completed ||
          job.state == TransferState.cancelled) {
        return;
      }
      final next = job.copyWith(
        state: TransferState.cancelled,
        unverifiedPartial: false,
        lastError: 'User cancelled; partial retained for retry',
        lastActivityAt: _now(),
      );
      await _save(_with(next));
      _replace(next);
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.importJobCancelled,
            status: DiagnosticStatus.cancelled,
            level: DiagnosticLogLevel.warning,
            context: DiagnosticContext(jobId: next.id),
            fields: {'bytes_transferred': next.bytesTransferred},
          ),
        ),
      );
      _notify();
    });
  }

  /// Re-checks a shared-storage job's local target only. Never downloads,
  /// copies, deletes, or overwrites anything. A confirmed completed job stays
  /// completed unless a concrete missing/length/content mismatch is found; a
  /// failed historical job recovers to completed only on a content match.
  Future<TransferJob> reverify(String jobId) async {
    _checkOpen();
    await ready;
    return _exclusive(() async {
      final job = _job(jobId);
      if (!job.isSharedStorage) return job;
      final reconciled = await _reconcile(job);
      await _save(_with(reconciled));
      _replace(reconciled);
      _notify();
      return reconciled;
    });
  }

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    _closed = true;
    _wanted = false;
    _completeJobRequests();
    _active?.abort();
    try {
      await _runner;
      // Initialization failure is already reported by ready. Closing a broken
      // store must still release the notifier without rewriting that store.
      try {
        await ready;
      } catch (_) {
        /* Keep corrupt state untouched. */
      }
      await _writes;
    } finally {
      super.dispose();
    }
  }

  List<TransferJob> _with(TransferJob job) => [
    for (final old in _jobs)
      if (old.id == job.id) job else old,
  ];

  void _completeJobRequests() {
    for (final request in _jobRequests) {
      if (!request.done.isCompleted) request.done.complete();
    }
    _jobRequests.clear();
  }

  Future<void> _requestJobRun(String jobId) {
    if (_closed) return Future<void>.value();
    final request = _JobRunRequest(jobId);
    _jobRequests.add(request);
    _runner ??= _run();
    return request.done.future;
  }

  TransferJob? _jobById(String id) {
    for (final job in _jobs) {
      if (job.id == id) return job;
    }
    return null;
  }

  Future<void> _run() async {
    var hooksStarted = false;
    final tried = <String>{};
    var pending = 0;
    final stopwatch = Stopwatch()..start();
    try {
      await ready;
      final requested = {for (final request in _jobRequests) request.id};
      pending = _jobs
          .where(
            (job) =>
                (_wanted && _eligible(job)) ||
                (requested.contains(job.id) && job.state.isRunnable),
          )
          .length;
      if (!_wanted && _jobRequests.isEmpty) return;
      if (pending == 0) {
        _completeJobRequests();
        if (_wanted) {
          _wanted = false;
        }
        return;
      }
      _running = true;
      _notify();
      hooksStarted = true;
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.importRunStarted,
            fields: {'queued': pending},
          ),
        ),
      );
      await onStart?.call(pending);
      while (true) {
        _JobRunRequest? request;
        String? id;
        if (_jobRequests.isNotEmpty) {
          request = _jobRequests.removeAt(0);
          id = request.id;
          final job = _jobById(id);
          if (job == null ||
              !job.state.isRunnable ||
              _pausedJobs.contains(id)) {
            if (!request.done.isCompleted) request.done.complete();
            continue;
          }
          tried.remove(id);
        } else if (_wanted) {
          final candidates = _jobs.where(
            (j) => _eligible(j) && !tried.contains(j.id),
          );
          if (candidates.isEmpty) {
            _wanted = false;
            break;
          }
          id = candidates.first.id;
          tried.add(id);
        } else {
          break;
        }
        bool keepGoing() =>
            !_closed &&
            (_pausedJobs.contains(id) ? false : request != null || _wanted);
        // At most three attempts per explicit start, never an infinite retry loop.
        for (var attempt = 0; attempt < 3 && keepGoing(); attempt++) {
          final transient = await _transfer(id);
          if (!transient) break;
          if (attempt < 2 && keepGoing()) {
            // Bounded backoff; pause/cancel do not wait for this timer.
            final signal = _Attempt(id);
            _active = signal;
            try {
              await signal.wait(
                Future<void>.delayed(
                  Duration(milliseconds: 100 * (attempt + 1)),
                ),
              );
            } on _Aborted {
              break;
            } finally {
              if (identical(_active, signal)) _active = null;
              signal.finished.complete();
            }
            if (_job(id).state == TransferState.cancelled) break;
          }
        }
        if (request != null && !request.done.isCompleted) {
          request.done.complete();
        }
      }
    } catch (_) {
      _wanted = false;
      _completeJobRequests();
      rethrow;
    } finally {
      _running = false;
      try {
        if (hooksStarted) await onStop?.call();
      } finally {
        final continueRun = !_closed && (_wanted || _jobRequests.isNotEmpty);
        if (!continueRun) _wanted = false;
        _runner = null;
        if (pending > 0) {
          assert(
            devLog(
              () => DiagnosticEvent(
                event: DiagnosticEvents.importRunFinished,
                duration: stopwatch.elapsed,
                fields: {
                  'queued': pending,
                  'failed_count': _jobs
                      .where((job) => job.state == TransferState.failed)
                      .length,
                },
              ),
            ),
          );
        }
        _notify();
        if (continueRun) {
          _runner = _run();
        }
      }
    }
  }

  bool _eligible(TransferJob job) =>
      job.state.isRunnable && !_pausedJobs.contains(job.id);

  Future<bool> _transfer(String id) async {
    final active = _Attempt(id);
    _active = active;
    try {
      await _exclusive(() async {
        active.check();
        var job = await _reconcile(_job(id));
        if (job.state == TransferState.completed ||
            job.state == TransferState.failed) {
          await _save(_with(job));
          _replace(job);
          _notify();
          return;
        }
        job = job.copyWith(
          temporaryPath: job.temporaryPath == null
              ? _canonicalTemporaryPath(job)
              : null,
          state: job.publishState == PublishState.verified
              ? TransferState.copying
              : TransferState.connecting,
          attemptCount: job.attemptCount + 1,
          lastActivityAt: _now(),
          clearError: true,
        );
        await _save(_with(job));
        _replace(job);
        _notify();
      });
      var job = _job(id);
      if (job.state == TransferState.completed ||
          job.state == TransferState.failed) {
        return false;
      }
      final diagnostic = DiagnosticContext(jobId: id);
      final stopwatch = Stopwatch()..start();
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.importJobStarted,
            context: diagnostic,
            fields: {
              'attempt_count': job.attemptCount,
              'total_bytes': job.totalBytes,
              'state': job.state.name,
              'target_kind': job.targetKind,
            },
          ),
        ),
      );
      active.check();
      final partial = File(job.temporaryPath!);
      // A verified original needs only its saved digest and the target.
      if (job.publishState != PublishState.verified) {
        final adapter = await active.wait(resolveAdapter(job));
        active.check();
        await partial.parent.create(recursive: true);
        await _exclusive(() async {
          active.check();
          job = _job(id)
              .copyWith(state: TransferState.copying, lastActivityAt: _now());
          await _save(_with(job));
          _replace(job);
          _notify();
        });
        active.check();
        if (await _partialLength(job) < job.totalBytes) {
          await _consume(adapter, job, active);
        } else if (!await partial.exists() && job.totalBytes == 0) {
          await partial.create(exclusive: true);
        }
      }
      active.check();
      if (await _partialLength(job) != job.totalBytes ||
          !await partial.exists()) {
        throw const _ValidationError(
          'Original length mismatch; incomplete partial retained',
        );
      }
      final handle = await partial.open(mode: FileMode.append);
      try {
        await handle.flush();
      } finally {
        await handle.close();
      }
      if (job.publishState == PublishState.pending) {
        await _exclusive(() async {
          active.check();
          final current = _job(id);
          if (current.publishState == PublishState.pending) {
            final marked = current.copyWith(
              unverifiedPartial: true,
              lastActivityAt: _now(),
            );
            await _save(_with(marked));
            _replace(marked);
            _notify();
          }
        });
      }
      active.check();
      final checksum = await active.wait(_hash(partial, active: active));
      active.check();
      if (job.publishState == PublishState.verified &&
          checksum != job.checksum) {
        throw const _ValidationError(
          'Partial checksum mismatch; file retained without committing',
        );
      }
      await _exclusive(() async {
        active.check();
        var next = _job(id).copyWith(
          checksum: checksum,
          publishState: PublishState.verified,
          unverifiedPartial: false,
          bytesTransferred: job.totalBytes,
          lastActivityAt: _now(),
        );
        await _save(_with(next));
        _replace(next);
        _notify();
        while (true) {
          active.check();
          // Persist the exact destination and hash before the rename. A crash
          // after rename is reconciled only with the matching length AND hash.
          final occupied = _jobs
              .where((j) => j.id != id)
              .map((j) => j.destinationPath.toLowerCase())
              .toSet();
          final path = await _availableName(
            _target(next),
            next.fileName,
            occupied,
          );
          next = next.copyWith(
            publishState: PublishState.publishing,
            clearMediaStoreUri: true,
            destinationPath: path,
            fileName: _basename(path),
            lastActivityAt: _now(),
          );
          await _save(_with(next));
          _replace(next);
          _notify();
          active.check();
          final publication = await _target(next)
              .publishReserved(partial, next);
          if (publication == null) continue;
          next = await _published(
            next.copyWith(mediaStoreUri: publication.mediaStoreUri),
          );
          await _save(_with(next));
          _replace(next);
          _notify();
          break;
        }
      });
      await onProgress?.call(_job(id));
      final completed = _job(id);
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.importJobCompleted,
            context: diagnostic,
            duration: stopwatch.elapsed,
            fields: {
              'bytes_transferred': completed.bytesTransferred,
              'total_bytes': completed.totalBytes,
              'attempt_count': completed.attemptCount,
              'publish_state': completed.publishState.name,
            },
          ),
        ),
      );
      return false;
    } catch (error, stack) {
      await active.cancelSubscription();
      final cleanupError = active.cleanupError;
      if (cleanupError != null) _wanted = false;
      // An acknowledgement may be lost after a target commits. Only the
      // target can tell whether publishing again would create a duplicate.
      var recovered = _job(id);
      if (recovered.state == TransferState.completed) return false;
      if (recovered.commitPending) {
        recovered = await _reconcile(recovered);
        if (recovered.state == TransferState.completed ||
            recovered.state == TransferState.failed) {
          await _exclusive(() async {
            await _save(_with(recovered));
            _replace(recovered);
            _notify();
          });
          return false;
        }
      }
      final aborted = error is _Aborted;
      final transient = cleanupError == null && !aborted && _isTransient(error);
      await _exclusive(() async {
        final job = recovered;
        final count = await _partialLength(job);
        final hasPartial = await _partialExists(job);
        final nextState = active.cancelled
            ? TransferState.cancelled
            : cleanupError != null
            ? TransferState.failed
            : aborted || transient
            ? TransferState.interrupted
            : TransferState.failed;
        final next = job.copyWith(
          state: nextState,
          unverifiedPartial:
              nextState != TransferState.cancelled &&
              (nextState == TransferState.interrupted ||
                  job.unverifiedPartial) &&
              job.publishState == PublishState.pending &&
              hasPartial &&
              count == job.totalBytes,
          bytesTransferred: count,
          lastError: cleanupError != null
              ? 'Download cancellation failed; batch stopped; partial retained: $cleanupError'
              : active.cancelled
              ? 'User cancelled; partial retained for retry'
              : aborted
              ? 'Paused; partial retained for resume'
              : _describe(error),
          lastActivityAt: _now(),
        );
        await _save(_with(next));
        _replace(next);
        final event = active.cancelled
            ? DiagnosticEvents.importJobCancelled
            : next.state == TransferState.interrupted
            ? DiagnosticEvents.importJobInterrupted
            : DiagnosticEvents.importJobFailed;
        assert(
          devLog(
            () => DiagnosticEvent(
              event: event,
              status: next.state == TransferState.cancelled
                  ? DiagnosticStatus.cancelled
                  : DiagnosticStatus.error,
              level: next.state == TransferState.interrupted
                  ? DiagnosticLogLevel.warning
                  : DiagnosticLogLevel.error,
              context: DiagnosticContext(jobId: next.id),
              fields: {
                'bytes_transferred': count,
                'total_bytes': next.totalBytes,
                'attempt_count': next.attemptCount,
                'retryable': transient || aborted,
              },
              error: DiagnosticError.from(
                error,
                stack,
                stage: 'transfer_job',
                retryable: transient || aborted,
              ),
            ),
          ),
        );
        _notify();
      });
      return transient;
    } finally {
      try {
        await active.cancelSubscription();
      } finally {
        if (identical(_active, active)) _active = null;
        active.finished.complete();
      }
    }
  }

  Future<void> _consume(
    CameraAdapter adapter,
    TransferJob job,
    _Attempt active,
  ) async {
    final done = Completer<void>();
    var updates = Future<void>.value();
    void fail(Object error, StackTrace stack) {
      if (!done.isCompleted) done.completeError(error, stack);
    }

    active.subscription = adapter
        .downloadOriginal(job.cameraFileId, job.temporaryPath!)
        .listen(
          (progress) {
            active.subscription?.pause();
            updates = updates.then((_) async {
              active.check();
              await _exclusive(() async {
                active.check();
                final bytes = await _partialLength(job);
                active.check();
                final next = _job(job.id)
                    .copyWith(bytesTransferred: bytes, lastActivityAt: _now());
                await _save(_with(next));
                if (!active.aborted) {
                  _replace(next);
                  _notify();
                }
              });
              active.check();
              await onProgress?.call(_job(job.id));
            });
            // Observe errors immediately; don't allow queued progress failures to
            // escape or mutate a subsequent attempt.
            updates = updates
                .catchError((Object error, StackTrace stack) {
                  fail(error, stack);
                })
                .whenComplete(() {
                  if (!active.aborted) active.subscription?.resume();
                });
          },
          onError: fail,
          onDone: () async {
            await updates;
            if (!done.isCompleted) done.complete();
          },
          cancelOnError: false,
        );
    try {
      await active.wait(done.future);
      await updates;
    } finally {
      await active.cancelSubscription();
      await updates;
      if (active.cleanupError != null) {
        throw _ValidationError(
          'Download cancellation failed: ${active.cleanupError}',
        );
      }
    }
  }

  Future<int> _partialLength(TransferJob job) async {
    if (job.temporaryPath == null) return 0;
    final type = await FileSystemEntity.type(
      job.temporaryPath!,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) return 0;
    if (type != FileSystemEntityType.file) {
      throw const _ValidationError('Unsafe partial path');
    }
    return File(job.temporaryPath!).length();
  }

  Future<bool> _partialExists(TransferJob job) async =>
      job.temporaryPath != null &&
      await FileSystemEntity.type(job.temporaryPath!, followLinks: false) ==
          FileSystemEntityType.file;

  Future<TransferJob> _published(TransferJob job) async {
    if (job.targetKind != 'appPrivate' && job.temporaryPath != null) {
      // Copy-based targets can leave a private staging file after publication.
      final partial = File(job.temporaryPath!);
      try {
        if (await partial.exists()) await partial.delete();
      } on FileSystemException {
        // Retry cleanup on the next load. Never undo a confirmed publication.
      }
    }
    return job.copyWith(
      state: TransferState.completed,
      verification: job.isSharedStorage ? PublicationStatus.matched : null,
      bytesTransferred: job.totalBytes,
      publishState: PublishState.published,
      lastActivityAt: _now(),
      clearError: true,
    );
  }

  Future<TransferJob> _reconcile(TransferJob job) async {
    // An unavailable destination affects one job, not the queue snapshot.
    try {
      final target = _target(job);
      if (job.state == TransferState.completed || job.commitPending) {
        if (target is SharedImportDestination) {
          final check = job.checksum != null
              ? await target.verifyContent(job)
              : await target.verifyPublication(job);
          job = job.copyWith(verification: check.status);
          if (check.status == PublicationStatus.matched) {
            return await _published(
              job.copyWith(
                mediaStoreUri: check.mediaStoreUri,
                clearMediaStoreUri: check.mediaStoreUri == null,
              ),
            );
          }
          if (check.status == PublicationStatus.unknown) {
            return _unconfirmed(job, check.reason);
          }
          if (job.state == TransferState.completed) {
            return job.copyWith(
              state: TransferState.failed,
              publishState: PublishState.pending,
              lastError: _verificationFailureReason(check),
            );
          }
        } else if (await target.isPublished(job)) {
          return await _published(job);
        }
        if (job.state == TransferState.completed ||
            !await _partialExists(job)) {
          return job.copyWith(
            state: TransferState.failed,
            publishState: PublishState.pending,
            lastError: job.state == TransferState.completed
                ? '已导入文件缺失、不可读取或内容已变化；原目标保留，请检查后重新导入'
                : 'Committed file length/checksum mismatch; original destination preserved',
          );
        }
        target.releaseReservation(job);
      }
      if (job.isSharedStorage &&
          job.state == TransferState.failed &&
          job.publishState == PublishState.pending &&
          job.checksum != null &&
          target is SharedImportDestination) {
        final check = await target.verifyContent(job);
        job = job.copyWith(verification: check.status);
        if (check.status == PublicationStatus.matched) {
          return await _published(
            job.copyWith(
              mediaStoreUri: check.mediaStoreUri,
              clearMediaStoreUri: check.mediaStoreUri == null,
            ),
          );
        }
        return job.copyWith(
          state: TransferState.failed,
          lastError: _verificationFailureReason(check),
        );
      }
      final hasPartial = await _partialExists(job);
      final partialLength = await _partialLength(job);
      if (job.publishState == PublishState.verified && !hasPartial) {
        return job.copyWith(
          state: TransferState.failed,
          publishState: PublishState.pending,
          unverifiedPartial: false,
          bytesTransferred: 0,
          clearChecksum: true,
          lastError: '暂存文件已丢失，请连接相机后重试',
        );
      }
      if (job.temporaryPath == null && job.state.isResumableFailure) {
        return job.copyWith(bytesTransferred: 0, unverifiedPartial: false);
      }
      final nextState = partialLength > job.totalBytes
          ? TransferState.failed
          : job.state == TransferState.copying ||
                job.state == TransferState.connecting
          ? TransferState.interrupted
          : job.state;
      return job.copyWith(
        bytesTransferred: partialLength,
        publishState: job.commitPending
            ? PublishState.verified
            : job.publishState,
        state: nextState,
        unverifiedPartial:
            nextState != TransferState.cancelled &&
            (nextState == TransferState.interrupted || job.unverifiedPartial) &&
            job.publishState == PublishState.pending &&
            hasPartial &&
            partialLength == job.totalBytes,
        lastError: partialLength > job.totalBytes
            ? 'Partial length exceeds expected original length; preserved without appending'
            : null,
      );
    } catch (error) {
      if (job.isSharedStorage &&
          (job.state == TransferState.completed || job.commitPending)) {
        return _unconfirmed(job, _describe(error));
      }
      // Retain uncertain publication intent until the target can be queried.
      return job.copyWith(
        state: TransferState.failed,
        publishState: job.publishState == PublishState.published
            ? PublishState.publishing
            : job.publishState,
        lastError: _describe(error),
      );
    }
  }

  TransferJob _unconfirmed(TransferJob job, [String? reason]) => job.copyWith(
    verification: PublicationStatus.unknown,
    state: job.commitPending ? TransferState.failed : job.state,
    lastError: reason ?? '暂时无法核实共享存储中的原片',
  );

  static String _verificationFailureReason(PublicationCheck check) =>
      switch (check.status) {
        PublicationStatus.missing => '已导入的原片已找不到',
        PublicationStatus.lengthMismatch => '本机文件大小与导入时不符',
        PublicationStatus.contentMismatch => '本机文件内容与导入时不一致',
        PublicationStatus.unknown => check.reason ?? '暂时无法核实共享存储中的原片',
        PublicationStatus.matched => throw StateError(
          'A matched publication is not a failure',
        ),
      };

  Future<void> _load() async {
    await directory.create(recursive: true);
    List<TransferJob>? loaded;
    var hadState = false;
    for (final candidate in [_state, _backup, File('${_state.path}.tmp')]) {
      if (!await candidate.exists()) continue;
      hadState = true;
      try {
        final decoded =
            jsonDecode(await candidate.readAsString()) as Map<String, dynamic>;
        if (decoded['version'] != 1 || decoded['jobs'] is! List) {
          throw const FormatException('Unsupported queue state');
        }
        final jobs = (decoded['jobs'] as List)
            .map((e) => TransferJob.fromJson(e as Map<String, dynamic>))
            .toList();
        for (final job in jobs) {
          _validateStoredPaths(job);
        }
        if (jobs.map((j) => j.id).toSet().length != jobs.length) {
          throw const FormatException('Duplicate transfer ids');
        }
        loaded = jobs;
        if (candidate.path != _state.path) {
          _recoveryWarning =
              'Queue state damaged or missing; recovered ${jobs.length} jobs from ${_basename(candidate.path)}';
          if (await _state.exists()) {
            await _state.copy('${_state.path}.corrupt-${_newId()}');
          }
        }
        break;
      } on FileSystemException {
        rethrow; // Permission/I/O errors must not be treated as an empty queue.
      } catch (_) {
        // Try the intact backup; never drop malformed individual rows silently.
      }
    }
    if (loaded == null && hadState) {
      assert(
        devLog(
          () => DiagnosticEvent(
            event: DiagnosticEvents.importQueueRecoveryFailed,
            status: DiagnosticStatus.error,
            level: DiagnosticLogLevel.error,
            fields: {'reason': 'corrupt_state'},
          ),
        ),
      );
      throw const FormatException(
        'Queue state and backup are corrupt; files preserved',
      );
    }
    if (loaded == null) return;
    final recovered = <TransferJob>[];
    for (var job in loaded) {
      if (job.fileName.isEmpty) {
        job = job.copyWith(fileName: _safeName(_basename(job.destinationPath)));
      }
      if (job.lastActivityAt == null && job.temporaryPath != null) {
        if (await FileSystemEntity.type(
              job.temporaryPath!,
              followLinks: false,
            ) ==
            FileSystemEntityType.file) {
          try {
            final modified = (await File(job.temporaryPath!).stat()).modified;
            job = job.copyWith(lastActivityAt: modified.toUtc());
          } on FileSystemException {
            // Keep the nullable activity time; the next manual cleanup can
            // still report the file without guessing its age.
          }
        }
      }
      recovered.add(await _reconcile(job));
    }
    final retained = await _autoCleanExpired(recovered);
    await _save(retained);
    _jobs.addAll(retained);
    assert(
      devLog(
        () => DiagnosticEvent(
          event: DiagnosticEvents.importQueueRecovered,
          context: _recoveryWarning == null
              ? const DiagnosticContext()
              : DiagnosticContext(
                  operationId: DiagnosticIds.create('queue_recovery'),
                ),
          fields: {
            'count': retained.length,
            'source': _recoveryWarning == null ? 'primary' : 'backup',
          },
        ),
      ),
    );
    _notify();
  }

  Future<List<TransferJob>> _autoCleanExpired(List<TransferJob> jobs) async {
    // Automatic retention runs only when the queue loads (app start). It
    // applies the 7-day age threshold and never touches orphans; explicit
    // confirmed cleanup does not require the age threshold and also covers
    // orphan CamPort partials under the same protection matrix.
    final now = _now().toUtc();
    final failures = <String>[];
    final retained = <TransferJob>[];
    for (var job in jobs) {
      if (!_isJobCleanable(job)) {
        retained.add(job);
        continue;
      }
      final path = job.temporaryPath!;
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        retained.add(job);
        continue;
      }
      var lastActivity = job.lastActivityAt?.toUtc();
      if (lastActivity == null) {
        try {
          lastActivity = (await File(path).stat()).modified.toUtc();
          job = job.copyWith(lastActivityAt: lastActivity);
        } on FileSystemException {
          retained.add(job);
          continue;
        }
      }
      if (now.difference(lastActivity) < temporaryRetention) {
        retained.add(job);
        continue;
      }
      try {
        await File(path).delete();
        retained.add(_cleanedTemporaryJob(job, now));
      } on FileSystemException catch (error) {
        failures.add('${_basename(path)}：${error.message}');
        retained.add(job);
      }
    }
    if (failures.isNotEmpty) {
      _temporaryCleanupWarning = '部分临时文件无法清理：${failures.join('；')}';
    }
    return retained;
  }

  Future<void> _save(List<TransferJob> jobs) async {
    final data = jsonEncode({
      'version': 1,
      'jobs': jobs.map((j) => j.toJson()).toList(),
    });
    final temp = File('${_state.path}.tmp');
    await temp.writeAsString(data, flush: true);
    await temp.rename(_state.path);
    // The backup is the same committed snapshot, not an intentionally stale
    // preceding generation that would silently lose the newest additions.
    final backupTemp = File('${_backup.path}.tmp');
    await backupTemp.writeAsString(data, flush: true);
    await backupTemp.rename(_backup.path);
  }

  static Future<String> _hash(File file, {_Attempt? active}) async =>
      (await sha256
              .bind(
                file.openRead().map((bytes) {
                  active?.check();
                  return bytes;
                }),
              )
              .first)
          .toString();

  void _validateStoredPaths(TransferJob job) {
    final destination = File(job.destinationPath);
    final name = job.fileName.isEmpty
        ? _basename(job.destinationPath)
        : job.fileName;
    if (!destination.isAbsolute ||
        (job.targetKind == 'appPrivate' &&
            (job.targetId != destination.parent.path ||
                !Directory(job.targetId).isAbsolute)) ||
        (job.publishState == PublishState.verified && job.checksum == null) ||
        (job.publishState == PublishState.published &&
            job.state != TransferState.completed) ||
        name != _safeName(name) ||
        _basename(job.destinationPath) != name ||
        (job.commitPending && job.checksum == null)) {
      throw const FormatException(
        'Unsafe transfer destination or commit intent',
      );
    }
    final partial = job.temporaryPath;
    if (partial != null &&
        (!File(partial).isAbsolute ||
            File(partial).parent.path !=
                _stagingDirectory(job.targetKind, job.destinationPath) ||
            _basename(partial) != _safeName(_basename(partial)) ||
            (job.targetKind != 'appPrivate' &&
                _basename(partial) != '.camera-${job.id}.part') ||
            !partial.endsWith('.part') ||
            partial == destination.path)) {
      throw const FormatException('Unsafe transfer partial path');
    }
  }

  static bool _isTransient(Object error) =>
      error is SocketException ||
      error is TimeoutException ||
      error is HttpException;

  static String _describe(Object error) {
    if (error is FileSystemException &&
        (error.osError?.errorCode == 28 ||
            error.osError?.errorCode == 112 ||
            error.toString().toLowerCase().contains('space'))) {
      return 'Insufficient storage; partial retained for retry: $error';
    }
    return error.toString();
  }

  static String _newId() =>
      '${DateTime.now().microsecondsSinceEpoch}-${List.generate(4, (_) => Random.secure().nextInt(1 << 32).toRadixString(16)).join()}';
  static String _basename(String path) =>
      path.replaceAll('\\', '/').split('/').last;
  static String _normalizedPath(String path) =>
      File(path).absolute.uri.normalizePath().toFilePath();
  static Future<String> _pathIdentity(String path) async {
    final normalized = _normalizedPath(path);
    try {
      final parent = await File(normalized).parent.resolveSymbolicLinks();
      return _normalizedPath('$parent/${_basename(normalized)}');
    } on FileSystemException {
      return normalized;
    }
  }

  static bool _isManagedPartialName(String name) =>
      name.startsWith('.camera-') &&
      name.endsWith('.part') &&
      name.length > '.camera-.part'.length;

  static String _safeName(String name) {
    var value = _basename(name)
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f\x7f]'), '_')
        .replaceAll(RegExp(r'[. ]+$'), '');
    if (value.isEmpty || value == '.' || value == '..') value = 'original';
    if (RegExp(
      r'^(CON|PRN|AUX|NUL|COM[0-9¹²³]|LPT[0-9¹²³])(?:\.|$)',
      caseSensitive: false,
    ).hasMatch(value)) {
      value = '_$value';
    }
    // Bound UTF-8 bytes conservatively for common filesystems, preserving suffix.
    if (utf8.encode(value).length > 180) {
      final dot = value.lastIndexOf('.');
      final suffix = dot > 0 && value.length - dot < 20
          ? value.substring(dot)
          : '';
      var stem = '';
      for (final rune in value.runes) {
        final next = stem + String.fromCharCode(rune);
        if (utf8.encode(next + suffix).length > 180) break;
        stem = next;
      }
      value = stem + suffix;
    }
    return value;
  }

  static Future<String> _availableName(
    ImportDestination target,
    String name,
    Set<String> occupied,
  ) async {
    name = _safeName(name);
    final dot = name.lastIndexOf('.');
    final stem = dot > 0 ? name.substring(0, dot) : name;
    final extension = dot > 0 ? name.substring(dot) : '';
    // Case-fold even on case-sensitive hosts for portable queue destinations.
    final existing = (await target.existingNames())
        .map((value) => value.toLowerCase())
        .toSet();
    for (var suffix = 0; ; suffix++) {
      final candidateName = suffix == 0 ? name : '$stem ($suffix)$extension';
      final path = '${target.directory.absolute.path}/$candidateName';
      if (!occupied.contains(path.toLowerCase()) &&
          !existing.contains(candidateName.toLowerCase())) {
        return path;
      }
    }
  }
}

final class _Attempt {
  _Attempt(this.id);
  final String id;
  final Completer<void> _abort = Completer<void>();
  final Completer<void> finished = Completer<void>();
  StreamSubscription<TransferProgress>? subscription;
  Future<void>? _cancelling;
  bool cancelled = false;
  Object? cleanupError;
  bool get aborted => _abort.isCompleted;
  void check() {
    if (aborted) throw const _Aborted();
  }

  void abort() {
    if (!aborted) _abort.complete();
  }

  Future<T> wait<T>(Future<T> future) => Future.any([
    future,
    _abort.future.then<T>((_) => throw const _Aborted()),
  ]);
  Future<void> cancelSubscription() => _cancelling ??= _cancelSubscription();
  Future<void> _cancelSubscription() async {
    try {
      await subscription?.cancel();
    } catch (error) {
      // Report cleanup failure durably, but never strand finished/cancel callers.
      cleanupError = error;
    }
  }
}

final class _JobRunRequest {
  _JobRunRequest(this.id);
  final String id;
  final Completer<void> done = Completer<void>();
}

final class _OrphanPartial {
  const _OrphanPartial(this.path, this.identity, this.bytes);
  final String path;
  final String identity;
  final int bytes;
}

final class _Aborted implements Exception {
  const _Aborted();
}

final class _ValidationError implements Exception {
  const _ValidationError(this.message);
  final String message;
  @override
  String toString() => message;
}
