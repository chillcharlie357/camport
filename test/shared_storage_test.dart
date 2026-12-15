import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:camport/data/local/shared_storage.dart';
import 'package:camport/domain/models/transfer_job.dart';
import 'package:camport/domain/ports/import_destination.dart';
import 'package:flutter_test/flutter_test.dart';

class FakeSharedStorageBackend implements SharedStorageBackend {
  FakeSharedStorageBackend(this.root) {
    Directory(root).createSync(recursive: true);
  }

  final String root;
  final names = <String>{};
  final entries = <String, String>{};
  int readPhotoCalls = 0;
  int hashPhotoCalls = 0;

  String? _uriForPath(String path) {
    for (final entry in entries.entries) {
      if (entry.value == path) return entry.key;
    }
    return null;
  }

  @override
  Future<Uint8List> readPhoto(String mediaStoreUri, int expectedSize) async {
    readPhotoCalls++;
    final path = entries[mediaStoreUri];
    if (path == null) {
      throw const FileSystemException('Unknown MediaStore URI');
    }
    final bytes = await File(path).readAsBytes();
    if (bytes.length != expectedSize) {
      throw const FormatException('Shared photo length mismatch');
    }
    return bytes;
  }

  @override
  Future<String> hashPhoto(String mediaStoreUri, int expectedSize) async {
    hashPhotoCalls++;
    final path = entries[mediaStoreUri];
    if (path == null) {
      throw const FileSystemException('Unknown MediaStore URI');
    }
    final file = File(path);
    if (await file.length() != expectedSize) {
      throw const FormatException('Shared photo length mismatch');
    }
    return (await sha256.bind(file.openRead()).first).toString();
  }

  String _path(String displayName, String relativePath) =>
      '$root/$relativePath/$displayName';

  @override
  Future<String> storageRoot() async => root;

  @override
  Future<Publication?> publish({
    required String sourcePath,
    required String displayName,
    required String relativePath,
    required String mimeType,
    required bool isImage,
  }) async {
    final path = _path(displayName, relativePath);
    if (File(path).existsSync() || names.contains(displayName)) return null;
    final file = File(path);
    file.parent.createSync(recursive: true);
    File(sourcePath).copySync(path);
    names.add(displayName);
    final uri = 'content://fake/${entries.length + 1}';
    entries[uri] = path;
    return Publication(mediaStoreUri: uri);
  }

  @override
  Future<SharedStorageEntry?> find({
    String? mediaStoreUri,
    required String displayName,
    required String relativePath,
  }) async {
    final path = _path(displayName, relativePath);
    if (!File(path).existsSync()) return null;
    return (size: File(path).lengthSync(), mediaStoreUri: _uriForPath(path));
  }

  @override
  Future<Set<String>> listNames({required String relativePath}) async {
    final directory = Directory('$root/$relativePath');
    if (!directory.existsSync()) return const {};
    return directory
        .listSync()
        .whereType<File>()
        .map((f) => f.uri.pathSegments.last)
        .toSet();
  }
}

TransferJob _job({
  required String destinationPath,
  required int totalBytes,
  String? mediaStoreUri,
  String? checksum =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
}) => TransferJob(
  id: 'job-1',
  cameraFileId: 'camera-file',
  destinationPath: destinationPath,
  mediaStoreUri: mediaStoreUri,
  targetKind: SharedStorageImportDestination.pictures,
  targetId: '/storage/Pictures/CamPort',
  state: TransferState.copying,
  bytesTransferred: 0,
  totalBytes: totalBytes,
  attemptCount: 0,
  checksum: checksum,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('shared-storage-');
  });

  tearDown(() async {
    await temp.delete(recursive: true);
  });

  test('pictures destination maps to Pictures/CamPort', () {
    final destination = SharedStorageImportDestination(
      kind: SharedStorageImportDestination.pictures,
      storageRoot: '/storage',
      backend: FakeSharedStorageBackend('${temp.path}/root'),
    );
    expect(destination.directory.path, '/storage/Pictures/CamPort');
    expect(destination.identity, '/storage/Pictures/CamPort');
  });

  test('downloads destination maps to Download/CamPort', () {
    final destination = SharedStorageImportDestination(
      kind: SharedStorageImportDestination.downloads,
      storageRoot: '/storage',
      backend: FakeSharedStorageBackend('${temp.path}/root'),
    );
    expect(destination.directory.path, '/storage/Download/CamPort');
  });

  test('publishReserved publishes through the backend and isPublished verifies length', () async {
    final backend = FakeSharedStorageBackend('${temp.path}/root');
    final destination = SharedStorageImportDestination(
      kind: SharedStorageImportDestination.pictures,
      storageRoot: '/storage',
      backend: backend,
    );
    final source = File('${temp.path}/source.jpg')
      ..writeAsBytesSync([1, 2, 3, 4]);
    final job = _job(
      destinationPath: '/storage/Pictures/CamPort/DSC_0001.JPG',
      totalBytes: 4,
    );
    expect(await destination.publishReserved(source, job), isNotNull);
    expect(await destination.isPublished(job), isTrue);
  });

  test(
    'publishReserved reports an occupied name without overwriting',
    () async {
      final backend = FakeSharedStorageBackend('${temp.path}/root');
      final destination = SharedStorageImportDestination(
        kind: SharedStorageImportDestination.pictures,
        storageRoot: '/storage',
        backend: backend,
      );
      final path = '/storage/Pictures/CamPort/DSC_0001.JPG';
      File('${temp.path}/root/Pictures/CamPort/DSC_0001.JPG')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3]);
      backend.names.add('DSC_0001.JPG');
      final source = File('${temp.path}/source.jpg')
        ..writeAsBytesSync([9, 9, 9, 9]);
      final job = _job(destinationPath: path, totalBytes: 4);
      expect(await destination.publishReserved(source, job), isNull);
      // The pre-existing bytes are untouched.
      expect(
        File('${temp.path}/root/Pictures/CamPort/DSC_0001.JPG')
            .readAsBytesSync(),
        [1, 2, 3],
      );
    },
  );

  test('existingNames lists the target via the backend', () async {
    final backend = FakeSharedStorageBackend('${temp.path}/root');
    final destination = SharedStorageImportDestination(
      kind: SharedStorageImportDestination.pictures,
      storageRoot: '/storage',
      backend: backend,
    );
    expect(await destination.existingNames(), isEmpty);
    File('${temp.path}/source.jpg').writeAsBytesSync([1, 2, 3, 4]);
    await backend.publish(
      sourcePath: '${temp.path}/source.jpg',
      displayName: 'DSC_0002.JPG',
      relativePath: 'Pictures/CamPort',
      mimeType: 'image/jpeg',
      isImage: true,
    );
    expect(await destination.existingNames(), contains('DSC_0002.JPG'));
  });

  test(
    'legacy job without checksum still verifies by name and length',
    () async {
      final backend = FakeSharedStorageBackend('${temp.path}/root');
      final destination = SharedStorageImportDestination(
        kind: SharedStorageImportDestination.pictures,
        storageRoot: '/storage',
        backend: backend,
      );
      final path = '/storage/Pictures/CamPort/DSC_0001.JPG';
      File('${temp.path}/root/Pictures/CamPort/DSC_0001.JPG')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3, 4]);
      final job = _job(destinationPath: path, totalBytes: 4, checksum: null);

      final check = await destination.verifyPublication(job);
      expect(check.status, PublicationStatus.matched);
    },
  );

  test('content verification still requires a checksum', () async {
    final backend = FakeSharedStorageBackend('${temp.path}/root');
    final destination = SharedStorageImportDestination(
      kind: SharedStorageImportDestination.pictures,
      storageRoot: '/storage',
      backend: backend,
    );
    final path = '/storage/Pictures/CamPort/DSC_0001.JPG';
    File('${temp.path}/root/Pictures/CamPort/DSC_0001.JPG')
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync([1, 2, 3, 4]);
    final job = _job(destinationPath: path, totalBytes: 4, checksum: null);

    final check = await destination.verifyContent(job);
    expect(check.status, PublicationStatus.unknown);
  });

  test(
    'content verification streams the published digest without readPhoto',
    () async {
      final backend = FakeSharedStorageBackend('${temp.path}/root');
      final destination = SharedStorageImportDestination(
        kind: SharedStorageImportDestination.pictures,
        storageRoot: '/storage',
        backend: backend,
      );
      final source = File('${temp.path}/source.jpg')
        ..writeAsBytesSync([1, 2, 3, 4]);
      final path = '/storage/Pictures/CamPort/DSC_0001.JPG';
      final publication = await backend.publish(
        sourcePath: source.path,
        displayName: 'DSC_0001.JPG',
        relativePath: 'Pictures/CamPort',
        mimeType: 'image/jpeg',
        isImage: true,
      );
      final job = _job(
        destinationPath: path,
        totalBytes: 4,
        mediaStoreUri: publication!.mediaStoreUri,
        checksum: sha256.convert([1, 2, 3, 4]).toString(),
      );

      final matched = await destination.verifyContent(job);
      expect(matched.status, PublicationStatus.matched);
      expect(matched.mediaStoreUri, publication.mediaStoreUri);
      expect(backend.hashPhotoCalls, 1);
      expect(backend.readPhotoCalls, 0);

      await File(backend.entries[publication.mediaStoreUri]!)
          .writeAsBytes([1, 2, 3, 5]);
      final changed = await destination.verifyContent(job);
      expect(changed.status, PublicationStatus.contentMismatch);
      expect(backend.hashPhotoCalls, 2);
      expect(backend.readPhotoCalls, 0);
    },
  );
}
