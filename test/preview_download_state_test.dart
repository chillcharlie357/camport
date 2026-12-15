import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/features/gallery/preview_download_state.dart';
import 'package:flutter_test/flutter_test.dart';

const _jpeg = CameraFile(
  id: 'jpeg',
  name: 'PAIR.JPG',
  extension: 'JPG',
  format: CameraFileFormat.jpeg,
  byteLength: 4096,
  thumbnailKey: 'jpeg-v1',
  directory: 'card/DCIM',
);

const _raw = CameraFile(
  id: 'raw',
  name: 'PAIR.ARW',
  extension: 'ARW',
  format: CameraFileFormat.raw,
  byteLength: 8192,
  thumbnailKey: 'raw-v1',
  directory: 'card/DCIM',
);

TransferJob _job({
  String id = 'job',
  String cameraId = 'camera-1',
  String cameraFileId = 'jpeg',
  String fileName = 'PAIR.JPG',
  String? sourceName = 'PAIR.JPG',
  String? sourceVersion = 'jpeg-v1',
  String? sourceDirectory = 'card/DCIM',
  int totalBytes = 4096,
  String targetKind = 'appPrivate',
  TransferState state = TransferState.queued,
  PublishState publishState = PublishState.pending,
  PublicationStatus? verification,
  String? lastError,
}) => TransferJob(
  id: id,
  cameraFileId: cameraFileId,
  cameraId: cameraId,
  fileName: fileName,
  destinationPath: '/tmp/$fileName',
  targetKind: targetKind,
  targetId: '/tmp',
  publishState: publishState,
  state: state,
  bytesTransferred: 0,
  totalBytes: totalBytes,
  attemptCount: 1,
  lastError: lastError,
  sourceName: sourceName,
  sourceVersion: sourceVersion,
  sourceDirectory: sourceDirectory,
  verification: verification,
);

void main() {
  test(
    'file keys and job matching isolate siblings and reconnected handles',
    () {
      expect(
        previewDownloadFileKey(cameraId: 'camera-1', file: _jpeg),
        isNot(previewDownloadFileKey(cameraId: 'camera-1', file: _raw)),
      );
      expect(
        previewDownloadFileKey(cameraId: 'camera-1', file: _jpeg),
        isNot(previewDownloadFileKey(cameraId: 'camera-2', file: _jpeg)),
      );
      final job = _job();
      expect(
        jobMatchesPreviewFile(job, cameraId: 'camera-1', file: _jpeg),
        isTrue,
      );
      expect(
        jobMatchesPreviewFile(job, cameraId: 'camera-1', file: _raw),
        isFalse,
      );
      expect(
        jobMatchesPreviewFile(job, cameraId: 'camera-2', file: _jpeg),
        isFalse,
      );
      expect(
        jobMatchesPreviewFile(
          _job(totalBytes: 8192),
          cameraId: 'camera-1',
          file: _jpeg,
        ),
        isFalse,
      );
      expect(
        jobMatchesPreviewFile(
          _job(sourceVersion: 'jpeg-v2'),
          cameraId: 'camera-1',
          file: _jpeg,
        ),
        isFalse,
      );
      expect(
        jobMatchesPreviewFile(
          _job(sourceDirectory: 'other/DCIM'),
          cameraId: 'camera-1',
          file: _jpeg,
        ),
        isFalse,
      );
      final reconnected = _job(cameraFileId: 'new-handle');
      expect(
        jobMatchesPreviewFile(reconnected, cameraId: 'camera-1', file: _jpeg),
        isTrue,
      );
      expect(
        jobMatchesPreviewFile(
          _job(cameraFileId: 'new-handle', sourceVersion: null),
          cameraId: 'camera-1',
          file: _jpeg,
        ),
        isFalse,
      );
    },
  );

  test('only a verified published job counts as saved', () {
    expect(
      isVerifiedPublishedJob(
        _job(
          state: TransferState.completed,
          publishState: PublishState.published,
        ),
      ),
      isTrue,
    );
    expect(
      isVerifiedPublishedJob(
        _job(
          state: TransferState.completed,
          publishState: PublishState.verified,
        ),
      ),
      isFalse,
    );
    expect(
      isVerifiedPublishedJob(
        _job(
          state: TransferState.copying,
          publishState: PublishState.published,
        ),
      ),
      isFalse,
    );
    expect(
      isVerifiedPublishedJob(
        _job(
          state: TransferState.completed,
          publishState: PublishState.published,
          targetKind: 'downloads',
          verification: PublicationStatus.matched,
        ),
      ),
      isTrue,
    );
    for (final status in [
      null,
      PublicationStatus.unknown,
      PublicationStatus.missing,
      PublicationStatus.lengthMismatch,
      PublicationStatus.contentMismatch,
    ]) {
      expect(
        isVerifiedPublishedJob(
          _job(
            state: TransferState.completed,
            publishState: PublishState.published,
            targetKind: 'downloads',
            verification: status,
          ),
        ),
        isFalse,
      );
    }
  });

  test(
    'status resolves idle, queued, transferring, failed, saved and offline',
    () {
      PreviewDownloadStatus resolve({
        Iterable<TransferJob> jobs = const [],
        bool connected = true,
        bool pending = false,
        bool localQueued = false,
        String? localSavedPath,
        String? localError,
        bool localUnverified = false,
      }) => resolvePreviewDownloadStatus(
        file: _jpeg,
        cameraId: 'camera-1',
        jobs: jobs,
        connected: connected,
        pending: pending,
        localQueued: localQueued,
        localSavedPath: localSavedPath,
        localError: localError,
        localUnverified: localUnverified,
      );

      expect(resolve().phase, PreviewDownloadPhase.idle);
      expect(resolve().statusLabel, '待下载');
      expect(resolve(connected: false).phase, PreviewDownloadPhase.idle);
      expect(resolve(connected: false).canStart, isFalse);
      expect(resolve(connected: false).statusLabel, '待下载 · 未连接相机');
      expect(
        resolve(jobs: [_job(state: TransferState.queued)]).phase,
        PreviewDownloadPhase.queued,
      );
      expect(
        resolve(jobs: [_job(state: TransferState.connecting)]).phase,
        PreviewDownloadPhase.transferring,
      );
      expect(resolve(pending: true).phase, PreviewDownloadPhase.transferring);
      expect(resolve(localQueued: true).phase, PreviewDownloadPhase.queued);
      expect(
        resolve(
          jobs: [
            _job(
              state: TransferState.completed,
              publishState: PublishState.published,
            ),
          ],
        ).phase,
        PreviewDownloadPhase.saved,
      );
      final failed = resolve(
        jobs: [_job(state: TransferState.failed, lastError: '磁盘已满')],
      );
      expect(failed.phase, PreviewDownloadPhase.failed);
      expect(failed.statusLabel, '下载失败：磁盘已满');
      expect(failed.canRetry, isTrue);
      expect(
        resolve(
          connected: false,
          jobs: [_job(state: TransferState.failed)],
        ).canRetry,
        isFalse,
      );
      final unverified = resolve(
        jobs: [
          _job(
            state: TransferState.completed,
            publishState: PublishState.published,
            targetKind: 'downloads',
            verification: PublicationStatus.unknown,
          ),
        ],
      );
      expect(unverified.phase, PreviewDownloadPhase.failed);
      expect(unverified.unverified, isTrue);
      expect(unverified.isSaved, isFalse);
      expect(unverified.canReverify, isTrue);
      expect(unverified.statusLabel, startsWith('待核实：'));
      expect(resolve(localSavedPath: '/tmp/saved.jpg').isSaved, isTrue);
      expect(
        resolve(localError: '保存失败', localUnverified: true).statusLabel,
        startsWith('待核实：'),
      );
    },
  );
}
