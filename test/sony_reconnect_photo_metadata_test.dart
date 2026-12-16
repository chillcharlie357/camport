import 'dart:io';
import 'dart:typed_data';

import 'package:camport/app/app_runtime.dart';
import 'package:camport/data/adapters/camera_session_factory.dart';
import 'package:camport/data/local/camera_metadata_repository.dart';
import 'package:camport/data/sony/sony_ptp_adapter.dart';
import 'package:camport/data/sony/sony_qr.dart';
import 'package:camport/domain/models/camera_profile.dart';
import 'package:camport/domain/ports/camera_credential_store.dart';
import 'package:camport/domain/ports/camera_metadata_source.dart';
import 'package:camport/domain/ports/camera_session.dart';
import 'package:camport/features/gallery/photo_metadata_loader.dart';
import 'package:flutter_test/flutter_test.dart';

import 'app_runtime_test.dart' show RuntimeBackground;
import 'exif_metadata_fixtures.dart';
import 'sony_ptp_adapter_test.dart' show CameraTransport, basicOps, candidate;

const _credential = CameraWifiCredential(
  ssid: 'DIRECT-test',
  password: 'test-password',
  security: 'WPA',
);

class _Credentials implements CameraCredentialStore {
  final _secrets = <String, String>{};

  @override
  Future<void> saveSecret(String profileId, String secret) async {
    _secrets[profileId] = secret;
  }

  @override
  Future<String?> readSecret(String profileId) async => _secrets[profileId];

  @override
  Future<void> deleteSecret(String profileId) async {
    _secrets.remove(profileId);
  }
}

class _Network extends RuntimeBackground {
  int joins = 0;

  @override
  Future<Map<String, Object?>> prepareNetwork() async => {
    'connected': true,
    'host': '192.168.122.1',
  };

  @override
  Future<Map<String, Object?>> joinCameraWifi({
    required String ssid,
    required String password,
    required String security,
    bool hidden = false,
  }) async {
    joins++;
    return {'connected': true, 'host': '192.168.122.1'};
  }
}

class _SonyFactory implements CameraSessionFactory {
  _SonyFactory(this.wire);

  final CameraTransport wire;

  @override
  String get id => 'sony-ptp';

  @override
  CameraSession create({required Uint8List guid}) =>
      SonyPtpCameraAdapter(guid: guid, transport: wire);

  @override
  Future<List<CameraProfile>> discover() async => [candidate()];

  @override
  void validateSavedProfile(CameraProfile profile) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final refresh in [false, true]) {
    test(
      refresh
          ? 'incremental reconnect restores real card directories and EXIF'
          : 'reads JPEG and RAW EXIF from restored rows before reconciliation',
      () async {
        final root = await Directory.systemTemp.createTemp('sony-photo-exif-');
        addTearDown(() => root.delete(recursive: true));
        final wire = CameraTransport(ops: [...basicOps, 0x9211])
          ..ops.remove(0x101b)
          ..model = 'ZV-E10'
          ..handles = [3, 4]
          ..names.addAll({
            1: 'DCIM',
            2: '100MSDCF',
            3: 'TEST.JPG',
            4: 'TEST.ARW',
          })
          ..parents.addAll({2: 1, 3: 2, 4: 2});
        final background = _Network();
        final runtime = AppRuntime(
          supportDirectory: Directory('${root.path}/state'),
          cacheDirectory: Directory('${root.path}/cache'),
          importDirectory: Directory('${root.path}/imports'),
          sessionRegistry: CameraSessionRegistry([_SonyFactory(wire)]),
          background: background,
          credentialStore: _Credentials(),
        );
        addTearDown(runtime.close);
        await runtime.ready;
        final saved = await runtime.connectFromQr(_credential);
        final gallery = runtime.galleryAdapter(saved.id);
        final source = gallery as CameraMetadataSource;
        final initial = await source.refreshMetadata(cached: const {});
        expect(
          initial.files.map((file) => file.directory),
          everyElement('${saved.id}/00010001/00000002'),
        );
        await runtime.metadataStore.write(
          CameraMetadataSnapshot(
            cameraId: saved.id,
            files: initial.files,
            savedAt: DateTime.utc(2026),
            sourceSignature: initial.sourceSignature!,
          ),
        );

        await runtime.disconnect();
        wire
          ..handles = [1, 2, 3, 4]
          ..directories.addAll([1, 2]);
        expect((await runtime.connectSaved(saved)).id, saved.id);
        expect(background.joins, 2);
        final restored = (await runtime.metadataStore.read(saved.id))!;
        var files = restored.files;
        wire.calls.clear();
        if (refresh) {
          final result = await source.refreshMetadata(
            cached: {for (final file in files) file.id: file},
            cachedSignature: restored.sourceSignature,
          );
          expect(result.usedFullScan, isFalse);
          expect(
            wire.calls
                .where((call) => call.op == 0x1008)
                .map((call) => call.params.single),
            unorderedEquals([1, 2]),
          );
          expect(
            result.files.map((file) => file.directory),
            everyElement('DCIM/100MSDCF'),
          );
          expect(
            result.files.map((file) => file.thumbnailKey),
            files.map((file) => file.thumbnailKey),
          );
          files = result.files;
        }
        wire.calls.clear();
        final loader = PhotoMetadataLoader(adapter: gallery);
        final isoLabels = <String?>[];
        for (final (index, header) in [
          realisticJpegExif(),
          buildTiff(ifd0: standardIfd0(), exif: standardExif(iso: 800)),
        ].indexed) {
          wire.exifHead = Uint8List(64 * 1024)
            ..setRange(0, header.length, header);
          isoLabels.add((await loader.load(files[index]))?.isoLabel);
        }
        expect(isoLabels, ['ISO 200', 'ISO 800']);
        expect(
          wire.calls
              .where((call) => call.op == 0x9211)
              .map((call) => call.params),
          [
            [3, 0, 0, 65536],
            [4, 0, 0, 65536],
          ],
        );
        expect(
          wire.calls.any((call) => call.op == 0x1009 || call.streaming),
          isFalse,
        );
        if (!refresh) {
          wire.calls.clear();
          wire.modified = '20261111T130000';
          expect(
            await PhotoMetadataLoader(adapter: gallery).load(files.last),
            isNull,
          );
          expect(wire.calls.map((call) => call.op), isNot(contains(0x9211)));
        }
      },
    );
  }
}
