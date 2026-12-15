import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:camport/data/dev_log.dart';
import 'package:camport/data/embedded_preview.dart';
import 'package:camport/data/local/camera_metadata_repository.dart';
import 'package:camport/data/local/thumbnail_disk_cache.dart';
import 'package:camport/data/preview_codec.dart';
import 'package:camport/data/protocol/ptp_codec.dart';
import 'package:camport/data/protocol/ptp_ip_transport.dart';
import 'package:camport/data/sony/sony_ptp_adapter.dart';
import 'package:camport/domain/models/camera_profile.dart';
import 'package:camport/domain/ports/camera_preview_source.dart';
import 'package:camport/domain/ports/raw_preview_source.dart';
import 'package:camport/features/gallery/camera_calendar_controller.dart';
import 'package:camport/features/gallery/thumbnail_repository.dart';

import 'orientation_fixtures.dart';
import 'ptp_ip_transport_test.dart' as tcp show Camera, packet, start, data;

List<int> a16(List<int> v) => [
  ...ptpPackUint32(v.length),
  ...v.expand(ptpPackUint16),
];
List<int> a32(List<int> v) => [
  ...ptpPackUint32(v.length),
  ...v.expand(ptpPackUint32),
];
List<int> str(String v) => ptpPackString(v);
const basicOps = [
  0x1001,
  0x1002,
  0x1004,
  0x1005,
  0x1007,
  0x1008,
  0x1009,
  0x100a,
  0x101b,
  0x9803,
];
const sonyOps = [...basicOps, 0x9210, 0x9201, 0x9202, 0x9212, 0x9219];
Uint8List device(
  List<int> ops, {
  String serial = 'SN123456',
  String manufacturer = 'Sony Corporation',
  String model = 'ILCE-7M3',
}) => Uint8List.fromList([
  ...ptpPackUint16(100),
  ...ptpPackUint32(6),
  ...ptpPackUint16(100),
  ...str('Sony'),
  ...ptpPackUint16(0),
  ...a16(ops),
  ...a16([]),
  ...a16([]),
  ...a16([]),
  ...a16([]),
  ...str(manufacturer),
  ...str(model),
  ...str('1.00'),
  ...str(serial),
]);
Uint8List storage({int free = 100, String label = 'CARD1'}) =>
    Uint8List.fromList([
      ...ptpPackUint16(3),
      ...ptpPackUint16(2),
      ...ptpPackUint16(0),
      ...ptpPackUint64(64000000000),
      ...ptpPackUint64(free),
      ...ptpPackUint32(99),
      ...str('SD Card'),
      ...str(label),
    ]);
Uint8List previewResponse(Uint8List jpeg) =>
    Uint8List.fromList([...ptpPackUint32(jpeg.length), ...jpeg]);
Uint8List object(
  int handle,
  int size, {
  int store = 0x10001,
  int parent = 42,
  bool directory = false,
  String extension = 'JPG',
  String modified = '20261111T120000',
  String? name,
}) => Uint8List.fromList([
  ...ptpPackUint32(store),
  ...ptpPackUint16(directory ? 0x3001 : 0x3801),
  ...ptpPackUint16(0),
  ...ptpPackUint32(size > 0xfffffffe ? 0xffffffff : size),
  ...ptpPackUint16(0x3801),
  ...ptpPackUint32(100),
  ...ptpPackUint32(160),
  ...ptpPackUint32(120),
  ...ptpPackUint32(6000),
  ...ptpPackUint32(4000),
  ...ptpPackUint32(24),
  ...ptpPackUint32(parent),
  ...ptpPackUint16(directory ? 1 : 0),
  ...ptpPackUint32(0),
  ...ptpPackUint32(0),
  ...str(name ?? 'DSC_${handle.toString().padLeft(4, '0')}.$extension'),
  ...str('20261110T100000'),
  ...str(modified),
  ...str(''),
]);

class Call {
  Call(this.op, this.params, this.tid, this.cap, this.streaming);
  final int op;
  final List<int> params;
  final int? tid;
  final int cap;
  final bool streaming;
}

class CameraTransport extends PtpIpTransport {
  CameraTransport({List<int> ops = sonyOps}) : ops = List.of(ops);
  List<int> ops;
  final calls = <Call>[];
  String serial = 'SN123456';
  String manufacturer = 'Sony Corporation';
  String model = 'ILCE-7M3';
  int free = 100;
  String label = 'ABCD-1234';
  String modified = '20261111T120000';
  int size = 2 * 1024 * 1024 + 7;
  List<int> stores = [0x10001];
  bool emptyStandardStorage = false;
  int _storageReads = 0;
  List<int> handles = [1, 2, 3, 4, 5];
  final names = <int, String>{};
  final parents = <int, int>{};
  Completer<void>? metadataGate;
  final metadataStarted = Completer<void>();
  Completer<void>? handlesGate;
  final handlesStarted = Completer<void>();
  final directories = <int>{};
  final errors = <int, int>{};
  String extension = 'JPG';
  Uint8List? thumbnail;
  List<int> previewProperties = [0xd8af, 0xd8b0, 0xd8b1];
  Uint8List? previewPropertiesData;
  Uint8List? previewJpeg;
  Uint8List? previewData;
  int? previewError;
  Object? probeThrow;
  Object? previewThrow;
  Completer<void>? previewGate;
  final previewStarted = Completer<void>();
  int previewReads = 0;

  /// When set, the first bytes of every original read return this EXIF head.
  Uint8List? exifHead;
  Uint8List? content;
  int? failOffset;
  bool shortSuccess = false;
  bool repeatLegacyHeader = false;
  bool oversized = false;
  Completer<void>? block;
  final entered = Completer<void>();
  Completer<void> stopped = Completer<void>();
  bool alive = false;
  int closes = 0;
  @override
  bool get connected => alive;
  @override
  Future<void> connect({
    required String host,
    required int port,
    required Uint8List guid,
    String friendlyName = 'CamPort',
    DiagnosticContext diagnostic = const DiagnosticContext(),
  }) async {
    expect(host, '192.168.122.1');
    expect(port, 15740);
    alive = true;
    stopped = Completer<void>();
  }

  PtpResponse result({
    List<int> bytes = const [],
    int code = 0x2001,
    List<int> parameters = const [],
  }) => PtpResponse(code, parameters, Uint8List.fromList(bytes), bytes.length);
  @override
  Future<PtpResponse> command(
    int operation, {
    List<int> parameters = const [],
    int maxDataBytes = 1024 * 1024,
    IOSink? sink,
    int? transactionId,
  }) async {
    if (!alive) throw StateError('closed');
    calls.add(
      Call(
        operation,
        List.of(parameters),
        transactionId,
        maxDataBytes,
        sink != null,
      ),
    );
    if (errors.containsKey(operation)) return result(code: errors[operation]!);
    switch (operation) {
      case 0x1001:
        return result(
          bytes: device(
            ops,
            serial: serial,
            manufacturer: manufacturer,
            model: model,
          ),
        );
      case 0x1002:
      case 0x1003:
      case 0x9210:
      case 0x9201:
      case 0x9212:
        return result();
      case 0x9202:
        return result(
          bytes: [
            ...ptpPackUint16(300),
            ...a16([0xd201]),
            ...a16([0xd2c1]),
          ],
        );
      case 0x1004:
        _storageReads++;
        final first = _storageReads == 1 && emptyStandardStorage;
        return result(bytes: a32(first ? const [] : stores));
      case 0x1005:
        return result(
          bytes: storage(free: free, label: label),
        );
      case 0x1007:
        final gate = handlesGate;
        if (gate != null) {
          handlesGate = null;
          handlesStarted.complete();
          await gate.future;
        }
        return result(bytes: a32(handles));
      case 0x1008:
        final gate = metadataGate;
        if (gate != null) {
          metadataGate = null;
          metadataStarted.complete();
          await gate.future;
        }
        return result(
          bytes: object(
            parameters.first,
            size,
            store: parameters.first == 90 ? 0x20001 : 0x10001,
            directory: directories.contains(parameters.first),
            extension: extension,
            modified: modified,
            name: names[parameters.first],
            parent: parents[parameters.first] ?? 0,
          ),
        );
      case 0x9803:
        if (parameters.length > 1 && parameters[1] == 0xd8b0) {
          previewReads++;
          if (!previewStarted.isCompleted) previewStarted.complete();
          final gate = previewGate;
          if (gate != null) {
            await Future.any([
              gate.future,
              stopped.future.then((_) => throw StateError('closed')),
            ]);
          }
          final error = previewThrow;
          if (error != null) throw error;
          final code = previewError;
          if (code != null) return result(code: code);
          final custom = previewData;
          if (custom != null) return result(bytes: custom);
          final jpeg = previewJpeg;
          if (jpeg != null) return result(bytes: previewResponse(jpeg));
          return result(code: 0x2005);
        }
        expect(parameters[1], 0xdc04);
        return result(bytes: ptpPackUint64(size));
      case 0x9801:
        final probeError = probeThrow;
        if (probeError != null) {
          alive = false;
          throw probeError;
        }
        final custom = previewPropertiesData;
        if (custom != null) return result(bytes: custom);
        return result(bytes: a16(previewProperties));
      case 0x100a:
        return thumbnail == null
            ? result(code: 0x2010)
            : result(bytes: thumbnail!);
      case 0x9219:
      case 0x9211:
      case 0x101b:
      case 0x1009:
        if (block != null) {
          if (!entered.isCompleted) entered.complete();
          await Future.any([
            block!.future,
            stopped.future.then((_) => throw StateError('closed')),
          ]);
          if (!alive) throw StateError('closed');
        }
        final offset =
            operation == 0x1009 || (operation == 0x9211 && repeatLegacyHeader)
            ? 0
            : parameters[1] +
                  ((operation == 0x9219 || operation == 0x9211)
                      ? parameters[2] * 0x100000000
                      : 0);
        final requested = operation == 0x1009 ? size : parameters.last;
        final count = shortSuccess
            ? requested - 1
            : oversized
            ? requested + 1
            : requested;
        final content = this.content;
        if (content != null && operation != 0x1009) {
          if (offset < 0 || offset + count > content.length) {
            return result(code: 0x2009);
          }
          final bytes = Uint8List.sublistView(content, offset, offset + count);
          if (failOffset == offset) {
            sink!.add(bytes.sublist(0, count ~/ 2));
            await sink.flush();
            return PtpResponse(0x2002, [], Uint8List(0), count ~/ 2);
          }
          if (sink != null) {
            sink.add(bytes);
            await sink.flush();
            return PtpResponse(0x2001, [count], Uint8List(0), count);
          }
          return result(bytes: Uint8List.fromList(bytes), parameters: [count]);
        }
        final head = exifHead;
        if (head != null &&
            operation != 0x1009 &&
            offset == 0 &&
            requested <= head.length) {
          if (sink != null) {
            sink.add(head.sublist(0, requested));
            await sink.flush();
            return PtpResponse(0x2001, [requested], Uint8List(0), requested);
          }
          return result(
            bytes: head.sublist(0, requested),
            parameters: [requested],
          );
        }
        final bytes = Uint8List.fromList(
          List.generate(count, (i) => (offset + i) % 251),
        );
        if (failOffset == offset) {
          sink!.add(bytes.sublist(0, count ~/ 2));
          await sink.flush();
          return PtpResponse(0x2002, [], Uint8List(0), count ~/ 2);
        }
        if (sink != null) {
          sink.add(bytes);
          await sink.flush();
          return PtpResponse(0x2001, [count], Uint8List(0), count);
        }
        return result(bytes: bytes, parameters: [count]);
      default:
        throw StateError('Unexpected operation ${operation.toRadixString(16)}');
    }
  }

  @override
  Future<void> close() async {
    alive = false;
    closes++;
    if (!stopped.isCompleted) stopped.complete();
  }
}

CameraProfile candidate({
  String host = '192.168.122.1',
  String id = 'manual:camera',
  String? model,
  Map<String, String> extra = const {},
}) => CameraProfile(
  id: id,
  displayName: 'Sony',
  model: model,
  connectionKind: ConnectionKind.cameraAccessPoint,
  connectionConfiguration: {'host': host, 'port': '15740', ...extra},
);

void expectPreview(Uint8List jpeg, int width, int height, String corners) {
  expect(img.decodeJpgExif(jpeg)?.imageIfd.orientation, isNull);
  final image = img.decodeJpg(jpeg)!;
  expect((image.width, image.height), (width, height));
  final shades = [
    for (final row in [height ~/ 4, 3 * height ~/ 4])
      for (final column in [width ~/ 4, 3 * width ~/ 4])
        (image.getPixel(column, row).r / 80).round(),
  ];
  expect(shades.join(), corners);
}

/// Encoded JPEG carrying [orientation], padded so the adapter's small head
/// read can request it without hitting EOF.
Uint8List exifHead(int orientation, {int minLength = 8 * 1024}) {
  final jpeg = img.encodeJpg(
    quadrants()..exif.imageIfd.orientation = orientation,
  );
  if (jpeg.length >= minLength) return jpeg;
  return Uint8List.fromList([
    ...jpeg,
    ...List<int>.filled(minLength - jpeg.length, 0),
  ]);
}

Uint8List mpfJpegContent(
  Uint8List preview, {
  required int previewOffset,
  int? mpfOffset,
}) {
  final end = previewOffset + preview.length;
  final bytes = Uint8List(end < 256 * 1024 ? 256 * 1024 : end);
  final view = ByteData.sublistView(bytes);
  final mpf = mpfOffset;
  if (mpf == null) {
    view
      ..setUint16(0, 0xffd8)
      ..setUint16(2, 0xffe2)
      ..setUint16(4, 64)
      ..setUint32(6, 0x4d504600)
      ..setUint32(10, 0x4d4d002a)
      ..setUint32(14, 8)
      ..setUint16(18, 1)
      ..setUint16(20, 0xb002)
      ..setUint16(22, 7)
      ..setUint32(24, 32)
      ..setUint32(28, 26)
      ..setUint32(52, 0x010001)
      ..setUint32(56, preview.length)
      ..setUint32(60, previewOffset - 10);
    bytes[68] = 0xff;
    bytes[69] = 0xda;
  } else {
    const xmpOffset = 48041;
    view
      ..setUint16(0, 0xffd8)
      ..setUint16(2, 0xffe1)
      ..setUint16(4, xmpOffset - 4)
      ..setUint32(6, 0x68747470)
      ..setUint16(xmpOffset, 0xffe1)
      ..setUint16(xmpOffset + 2, mpf - xmpOffset - 2)
      ..setUint32(xmpOffset + 4, 0x68747470)
      ..setUint16(mpf, 0xffe2)
      ..setUint16(mpf + 2, 64)
      ..setUint32(mpf + 4, 0x4d504600)
      ..setUint32(mpf + 8, 0x4d4d002a)
      ..setUint32(mpf + 12, 8)
      ..setUint16(mpf + 16, 1)
      ..setUint16(mpf + 18, 0xb002)
      ..setUint16(mpf + 20, 7)
      ..setUint32(mpf + 22, 32)
      ..setUint32(mpf + 26, 26)
      ..setUint32(mpf + 50, 0x010001)
      ..setUint32(mpf + 54, preview.length)
      ..setUint32(mpf + 58, previewOffset - mpf - 8);
    bytes[mpf + 66] = 0xff;
    bytes[mpf + 67] = 0xda;
  }
  bytes.setRange(previewOffset, previewOffset + preview.length, preview);
  return bytes;
}

void main() {
  late CameraTransport wire;
  late SonyPtpCameraAdapter adapter;
  late Directory temp;
  setUp(() async {
    wire = CameraTransport();
    adapter = SonyPtpCameraAdapter(guid: Uint8List(16), transport: wire);
    temp = await Directory.systemTemp.createTemp('sony-adapter-');
  });
  tearDown(() async {
    await adapter.close();
    await temp.delete(recursive: true);
  });
  test(
    'real local TCP transport integrates metadata and original transfer',
    () async {
      final camera = await tcp.Camera.create();
      final local = SonyPtpCameraAdapter(
        guid: Uint8List(16),
        transport: LocalTestTransport(camera.server.port),
      );
      final serving = () async {
        await camera.handshake();
        while (true) {
          final frame = ByteData.sublistView(await camera.command!.frame());
          final op = frame.getUint16(12, Endian.little);
          final tid = frame.getUint32(14, Endian.little);
          final bytes = switch (op) {
            0x1001 => device(basicOps),
            0x1002 => <int>[],
            0x1004 => a32([0x10001]),
            0x1005 => storage(),
            0x1008 => object(1, 17),
            0x101b => List.generate(17, (i) => i),
            _ => throw StateError('Unexpected local wire operation $op'),
          };
          await camera.command!.send([
            if (bytes.isNotEmpty) ...[
              ...tcp.start(tid, bytes.length),
              ...tcp.data(tid, bytes, end: true),
            ],
            ...tcp.packet(7, [
              ...ptpPackUint16(0x2001),
              ...ptpPackUint32(tid),
              if (op == 0x101b) ...ptpPackUint32(17),
            ]),
          ]);
          if (op == 0x101b) break;
        }
      }();
      try {
        await local.connect(candidate());
        final part = File('${temp.path}/tcp.part');
        await local
            .downloadOriginal('00010001:00000001', part.path)
            .drain<void>();
        expect(await part.readAsBytes(), List.generate(17, (i) => i));
        await serving;
      } finally {
        await local.close();
        await camera.close();
      }
    },
  );

  test(
    'Sony exact contents handshake, session zero TID and truthful capabilities',
    () async {
      wire.emptyStandardStorage = true;
      final profile = await adapter.connect(candidate());
      expect(wire.calls.take(11).map((c) => c.op), [
        0x1001,
        0x1002,
        0x1004,
        0x1003,
        0x9210,
        0x9201,
        0x9201,
        0x9202,
        0x9201,
        0x9212,
        0x1004,
      ]);
      expect(wire.calls[0].tid, 0);
      expect(wire.calls[1].tid, 0);
      expect(wire.calls[1].params, [1]);
      expect(wire.calls[4].tid, 0);
      expect(wire.calls[4].params, [1, 1]);
      expect(wire.calls[5].params, [1, 0, 0]);
      expect(wire.calls[6].params, [2, 0, 0]);
      expect(wire.calls[7].params, [300]);
      expect(wire.calls[8].params, [3, 0, 0]);
      expect(wire.calls[9].params, [2, 1, 0]);
      expect(profile.id, isNot('manual:camera'));
      expect(profile.connectionConfiguration['host'], '192.168.122.1');
      expect(profile.connectionConfiguration['mediaServer'], 'true');
      expect(adapter.cacheNamespace, isNotNull);
      final caps = await adapter.discoverCapabilities();
      expect(caps.canListFiles, isTrue);
      expect(caps.canDownloadOriginals, isTrue);
      expect(caps.canRemoteControl, isFalse);
    },
  );
  test('ordinary Sony PTP uses standard session and does not invent thumbnail support', () async {
    wire.ops = basicOps.where((o) => o != 0x100a).toList();
    await adapter.connect(candidate());
    expect(wire.calls[1].op, 0x1002);
    expect(wire.calls[1].params, [1]);
    expect(wire.calls.any((c) => c.op >= 0x9200 && c.op < 0x9300), isFalse);
    expect((await adapter.discoverCapabilities()).hasThumbnails, isFalse);
  });
  test('mediaServer flag permits Sony session negotiation even if operation not listed', () async {
    wire.ops = basicOps;
    wire.emptyStandardStorage = true;
    await adapter.connect(candidate(extra: {'mediaServer': 'true'}));
    expect(wire.calls[4].op, 0x9210);
    expect((await adapter.discoverCapabilities()).canDownloadOriginals, isTrue);
  });
  test('manual ZV-E10 prefers standard session and only tries contents when storage is empty', () async {
    wire.ops = basicOps;
    wire.model = 'ZV-E10';
    await adapter.connect(candidate(model: 'ZV-E10'));
    expect(wire.calls[1].op, 0x1002);
    expect(wire.calls.any((c) => c.op == 0x9210), isFalse);
  });
  test('unsupported SDIO contents falls back to a PC Remote error for manual ZV-E10', () async {
    wire.ops = basicOps;
    wire.model = 'ZV-E10';
    wire.errors[0x9210] = 0x2005;
    wire.emptyStandardStorage = true;
    await expectLater(
      adapter.connect(candidate(model: 'ZV-E10')),
      throwsA(predicate((e) => '$e'.contains('PC Remote'))),
    );
    expect(wire.calls[4].op, 0x9210);
  });
  for (final host in [
    '8.8.8.8',
    'localhost',
    '127.0.0.1',
    '::1',
    '192.168.1.1.evil',
  ]) {
    test('reject non-LAN IPv4 $host even with injected transport', () async {
      await expectLater(
        adapter.connect(candidate(host: host)),
        throwsArgumentError,
      );
      expect(wire.calls, isEmpty);
    });
  }
  test(
    'rejects non Sony and PC Remote endpoints with actionable Chinese reason',
    () async {
      wire.manufacturer = 'Other';
      await expectLater(
        adapter.connect(candidate()),
        throwsA(predicate((e) => '$e'.contains('Sony'))),
      );
      wire.manufacturer = 'Sony';
      wire.stores = [];
      wire.errors[0x9210] = 0x2005;
      await expectLater(
        adapter.connect(candidate()),
        throwsA(
          predicate(
            (e) => '$e'.contains('PC Remote') && '$e'.contains('Smartphone'),
          ),
        ),
      );
    },
  );
  test(
    'unsupported contents mode is rejected rather than exposing PC Remote',
    () async {
      wire.emptyStandardStorage = true;
      wire.errors[0x9212] = 0x2005;
      await expectLater(
        adapter.connect(candidate()),
        throwsA(predicate((e) => '$e'.contains('PC Remote'))),
      );
      expect(adapter.connected, isFalse);
    },
  );
  test('a Sony rescan supersedes a pending metadata page', () async {
    wire.handles = List.generate(15, (index) => index + 1);
    await adapter.connect(candidate());
    final first = await adapter.listFiles();
    final delayed = Completer<void>();
    wire.metadataGate = delayed;
    final stale = adapter.listFiles(cursor: first.nextCursor);
    await wire.metadataStarted.future;
    final fresh = await adapter.listFiles(newestFirst: true);
    delayed.complete();
    await expectLater(stale, throwsStateError);
    final last = await adapter.listFiles(cursor: fresh.nextCursor);
    expect(last.items.last.id, '00010001:00000001');
    expect(last.nextCursor, isNull);
  });

  test(
    'Sony returns eight files early then 20 per page, skipping directories',
    () async {
      wire.handles = List.generate(114, (index) => index + 1)..remove(90);
      wire.directories.add(1);
      await adapter.connect(candidate());
      expect(wire.calls.where((c) => c.op == 0x1008), isEmpty);
      final first = await adapter.listFiles();
      expect(first.items, hasLength(8));
      expect(first.items.first.id, '00010001:00000002');
      expect(first.items.first.directory, contains(adapter.profile!.id));
      expect(wire.calls.where((c) => c.op == 0x1008), hasLength(9));
      final pageSizes = <int>[first.items.length];
      var cursor = first.nextCursor;
      String? lastId;
      while (cursor != null) {
        final page = await adapter.listFiles(cursor: cursor);
        pageSizes.add(page.items.length);
        lastId = page.items.isNotEmpty ? page.items.last.id : lastId;
        cursor = page.nextCursor;
      }
      expect(pageSizes, [8, 20, 20, 20, 20, 20, 4]);
      expect(lastId, '00010001:00000072');
      final newest = await adapter.listFiles(newestFirst: true);
      expect(newest.items.first.id, '00010001:00000072');
      expect(newest.items.last.id, '00010001:0000006b');
      await adapter.close();
      await adapter.connect(candidate());
      await expectLater(
        adapter.listFiles(cursor: first.nextCursor),
        throwsA(anything),
      );
    },
  );
  test(
    'resolves card directories through Sony association parent chains',
    () async {
      wire.handles = [1, 2, 3, 4, 5];
      wire.directories.addAll([1, 2]);
      wire.names[1] = 'DCIM';
      wire.names[2] = '100MSDCF';
      wire.parents[2] = 1;
      wire.parents[3] = 2;
      wire.parents[4] = 99;
      wire.parents[5] = 3;
      await adapter.connect(candidate());
      final page = await adapter.listFiles();
      expect(page.items.map((file) => file.id), [
        '00010001:00000003',
        '00010001:00000004',
        '00010001:00000005',
      ]);
      expect(page.items[0].directory, 'DCIM/100MSDCF');
      expect(page.items[1].directory, contains(adapter.profile!.id));
      expect(page.items[2].directory, contains(adapter.profile!.id));
    },
  );
  test(
    'rejects invalid, cyclic and non-directory Sony parent chains',
    () async {
      wire.handles = [1, 2, 3, 4, 5, 6, 7];
      wire.directories.addAll([1, 2, 4, 5]);
      wire.names[1] = '..';
      wire.names[2] = '100MSDCF';
      wire.parents[2] = 1;
      wire.parents[3] = 2;
      wire.names[4] = 'DCIM';
      wire.names[5] = '100MSDCF';
      wire.parents[4] = 5;
      wire.parents[5] = 4;
      wire.parents[6] = 5;
      wire.parents[7] = 3;
      await adapter.connect(candidate());
      final page = await adapter.listFiles();
      expect(page.items.map((file) => file.id), [
        '00010001:00000003',
        '00010001:00000006',
        '00010001:00000007',
      ]);
      for (final file in page.items) {
        expect(file.directory, contains(adapter.profile!.id));
      }
    },
  );
  test('stable revision ignores free space and address, changes on metadata or storage', () async {
    await adapter.connect(candidate());
    final p = adapter.profile!.id;
    final ns = adapter.cacheNamespace;
    final a = await adapter.describeFile('00010001:00000001');
    wire.free = 1;
    await adapter.close();
    await adapter.connect(candidate());
    expect(adapter.profile!.id, p);
    expect(adapter.cacheNamespace, ns);
    expect((await adapter.describeFile(a.id)).thumbnailKey, a.thumbnailKey);
    wire.modified = '20261111T130000';
    expect(
      (await adapter.describeFile(a.id)).thumbnailKey,
      isNot(a.thumbnailKey),
    );
    wire.modified = '20261111T120000';
    wire.label = 'CARD2';
    expect(
      (await adapter.describeFile(a.id)).thumbnailKey,
      isNot(a.thumbnailKey),
    );
  });
  test('a verified reconnect shows the last complete counts and checks reused handles', () async {
    final store = FileCameraMetadataStore(directory: temp);
    wire.handles = [1];
    final profile = await adapter.connect(candidate());
    final initial = CameraCalendarController(
      adapter: adapter,
      cameraId: profile.id,
      store: store,
    );
    await initial.ready;
    final previous = initial.files.single;
    final syncedAt = initial.lastSync!;
    initial.dispose();
    await adapter.close();

    await adapter.connect(candidate());
    wire.calls.clear();
    final gate = wire.handlesGate = Completer<void>();
    final resumed = CameraCalendarController(
      adapter: adapter,
      cameraId: profile.id,
      store: FileCameraMetadataStore(directory: temp),
    );
    addTearDown(resumed.dispose);
    final done = resumed.ready;
    await wire.handlesStarted.future.timeout(const Duration(seconds: 3));
    expect(resumed.countsByDay, {'2026-11-10': 1});
    expect(resumed.isPendingVerification, isTrue);
    expect(resumed.lastSync!.isAtSameMomentAs(syncedAt), isTrue);
    expect(resumed.files.single.thumbnailKey, previous.thumbnailKey);
    gate.complete();
    await done;
    expect(resumed.isPendingVerification, isFalse);
    expect(resumed.files.single.thumbnailKey, previous.thumbnailKey);
    expect(
      wire.calls.where(
        (call) =>
            {0x1008, 0x100a, 0x1009, 0x9219, 0x9211, 0x101b}.contains(call.op),
      ),
      isEmpty,
    );

    wire.modified = '20261111T140001';
    adapter.expectFile(
      previous.id,
      sourceVersion: previous.thumbnailKey,
      byteLength: previous.byteLength,
    );
    final part = File('${temp.path}/old.part');
    await expectLater(
      adapter.downloadOriginal(previous.id, part.path).drain<void>(),
      throwsStateError,
    );
    expect(part.existsSync(), isFalse);
    expect(
      wire.calls.where(
        (call) => {0x100a, 0x1009, 0x9219, 0x9211, 0x101b}.contains(call.op),
      ),
      isEmpty,
    );
  });

  for (final change in ['body', 'volume', 'weak serial']) {
    test(
      '$change cannot expose the previous camera metadata snapshot',
      () async {
        final store = FileCameraMetadataStore(directory: temp);
        wire.handles = [1];
        final profile = await adapter.connect(candidate());
        final initial = CameraCalendarController(
          adapter: adapter,
          cameraId: profile.id,
          store: store,
        );
        await initial.ready;
        final previous = initial.files.single;
        initial.dispose();
        await adapter.close();
        switch (change) {
          case 'body':
            wire.serial = 'SN987654';
          case 'volume':
            wire.label = 'ABCD-6789';
          case 'weak serial':
            wire.serial = '00000000';
        }
        final current = await adapter.connect(candidate());
        final gate = wire.metadataGate = Completer<void>();
        final resumed = CameraCalendarController(
          adapter: adapter,
          cameraId: current.id,
          store: store,
        );
        addTearDown(resumed.dispose);
        final done = resumed.ready;
        await wire.metadataStarted.future.timeout(const Duration(seconds: 3));
        expect(resumed.files, isEmpty);
        expect(resumed.hasSnapshot, isFalse);
        gate.complete();
        await done;
        expect(resumed.files.single.thumbnailKey, isNot(previous.thumbnailKey));
        if (change == 'weak serial') {
          expect(adapter.metadataSignature, isNull);
          final stored = await store.read(current.id);
          expect(
            stored?.files.single.thumbnailKey,
            isNot(resumed.files.single.thumbnailKey),
          );
        }
      },
    );
  }

  test('empty ZV-E10 volume label persists and reuses the verified camera snapshot', () async {
    final store = FileCameraMetadataStore(directory: temp);
    wire
      ..label = ''
      ..handles = [1];
    final profile = await adapter.connect(candidate(model: 'ZV-E10'));
    expect(adapter.metadataSignature, isNotNull);
    final initial = CameraCalendarController(
      adapter: adapter,
      cameraId: profile.id,
      store: store,
    );
    await initial.ready;
    final previous = initial.files.single;
    initial.dispose();
    await adapter.close();
    expect(
      (await store.read(profile.id))!.files.single.thumbnailKey,
      previous.thumbnailKey,
    );

    final gate = wire.handlesGate = Completer<void>();
    await adapter.connect(candidate(model: 'ZV-E10'));
    wire.calls.clear();
    final resumed = CameraCalendarController(
      adapter: adapter,
      cameraId: profile.id,
      store: FileCameraMetadataStore(directory: temp),
    );
    addTearDown(resumed.dispose);
    final done = resumed.ready;
    await wire.handlesStarted.future.timeout(const Duration(seconds: 3));
    expect(resumed.countsByDay, {'2026-11-10': 1});
    expect(resumed.isPendingVerification, isTrue);
    expect(resumed.files.single.thumbnailKey, previous.thumbnailKey);
    gate.complete();
    await done;
    expect(resumed.isPendingVerification, isFalse);
    expect(resumed.files.single.thumbnailKey, previous.thumbnailKey);
    expect(wire.calls.where((call) => call.op == 0x1008), isEmpty);
    expect(
      (await store.read(profile.id))!.files.single.thumbnailKey,
      previous.thumbnailKey,
    );
  });

  test(
    'same handles with different contents invalidate the selected version',
    () async {
      wire.handles = [1];
      final profile = await adapter.connect(candidate());
      final calendar = CameraCalendarController(
        adapter: adapter,
        cameraId: profile.id,
        store: FileCameraMetadataStore(directory: temp),
      );
      addTearDown(calendar.dispose);
      await calendar.ready;
      calendar.selection.toggleFile(calendar.files.single);
      wire.names[1] = 'REPLACED.ARW';
      await calendar.refresh(forceFull: true);
      expect(calendar.files.single.name, 'REPLACED.ARW');
      expect(calendar.selection.isEmpty, isTrue);
    },
  );

  test(
    'preview range is source-checked and capped without a GetObject fallback',
    () async {
      await adapter.connect(candidate());
      final file = await adapter.describeFile('00010001:00000001');
      wire.calls.clear();
      for (final (offset, count) in [
        (-1, 1),
        (0, 0),
        (0, -1),
        (0, file.byteLength),
        (0, 256 * 1024 + 1),
        (file.byteLength - 1, 2),
        (0x7fffffffffffffff, 2),
      ]) {
        expect(await adapter.readPreviewRange(file, offset, count), isNull);
      }
      expect(wire.calls, isEmpty);
      expect(await adapter.readPreviewRange(file, 5, 4), [5, 6, 7, 8]);
      expect(wire.calls.last.op, 0x9219);
      expect(wire.calls.last.params, [1, 5, 0, 4]);
      expect(wire.calls.last.cap, 4);
      wire.shortSuccess = true;
      expect(await adapter.readPreviewRange(file, 0, 8), isNull);
      wire.shortSuccess = false;
      wire.oversized = true;
      expect(await adapter.readPreviewRange(file, 0, 8), isNull);
      wire.oversized = false;
      wire.modified = '20261111T134500';
      wire.calls.clear();
      expect(await adapter.readPreviewRange(file, 0, 8), isNull);
      expect(wire.calls.map((call) => call.op), [0x1005, 0x1008]);
      await adapter.close();
      wire.ops.removeWhere((op) => op == 0x9219 || op == 0x101b);
      await adapter.connect(candidate());
      final current = await adapter.describeFile(file.id);
      wire.calls.clear();
      expect(await adapter.readPreviewRange(current, 0, 8), isNull);
      expect(wire.calls, isEmpty);
    },
  );

  test('camera JPEG preview activates only when operations and D8B0 are advertised', () async {
    for (final operations in [
      basicOps,
      [...basicOps.where((op) => op != 0x9803), 0x9801],
    ]) {
      wire
        ..ops = operations
        ..calls.clear();
      await adapter.connect(candidate());
      final file = await adapter.describeFile('00010001:00000001');
      expect(
        adapter.verifiedPreviewMethods(adapter.previewDevice(file)),
        isEmpty,
      );
      expect(wire.calls.where((call) => call.op == 0x9801), isEmpty);
      await adapter.close();
    }

    wire
      ..ops = [...sonyOps, 0x9801]
      ..previewProperties = [0xd8af, 0xd8b0]
      ..calls.clear();
    await adapter.connect(candidate());
    expect(wire.calls.where((call) => call.op == 0x9801).single.params, [
      0x3801,
    ]);
    final jpeg = await adapter.describeFile('00010001:00000001');
    expect(adapter.verifiedPreviewMethods(adapter.previewDevice(jpeg)), [
      PreviewMethod.cameraJpeg,
    ]);
    wire.extension = 'ARW';
    final raw = await adapter.describeFile('00010001:00000002');
    expect(adapter.verifiedPreviewMethods(adapter.previewDevice(raw)), isEmpty);
  });

  test('missing D8B0 or probe failure does not break the session', () async {
    wire
      ..ops = [...sonyOps, 0x9801]
      ..previewProperties = [0xd8af, 0xd8b1];
    await adapter.connect(candidate());
    var file = await adapter.describeFile('00010001:00000001');
    expect(
      adapter.verifiedPreviewMethods(adapter.previewDevice(file)),
      isEmpty,
    );
    await adapter.close();

    wire
      ..previewProperties = [0xd8b0]
      ..errors[0x9801] = 0x2005;
    await adapter.connect(candidate());
    file = await adapter.describeFile('00010001:00000001');
    expect(
      adapter.verifiedPreviewMethods(adapter.previewDevice(file)),
      isEmpty,
    );
    expect(adapter.connected, isTrue);
    await adapter.close();

    wire
      ..errors.remove(0x9801)
      ..previewPropertiesData = Uint8List.fromList([0, 1]);
    await adapter.connect(candidate());
    file = await adapter.describeFile('00010001:00000001');
    expect(adapter.connected, isTrue);
    expect(
      adapter.verifiedPreviewMethods(adapter.previewDevice(file)),
      isEmpty,
    );
  });

  test('camera JPEG probe transport failures fail the connection', () async {
    wire.ops = [...sonyOps, 0x9801];
    for (final error in [
      TimeoutException('probe timed out'),
      const FormatException('broken frame'),
    ]) {
      wire.probeThrow = error;
      await expectLater(adapter.connect(candidate()), throwsA(error));
      expect(adapter.connected, isFalse);
      expect(wire.alive, isFalse);
    }
  });

  test('camera JPEG preview uses D8B0 and never GetObject', () async {
    final jpeg = img.encodeJpg(quadrants());
    wire
      ..ops = [...sonyOps, 0x9801]
      ..previewJpeg = jpeg;
    await adapter.connect(candidate());
    final file = await adapter.describeFile('00010001:00000001');
    wire.calls.clear();

    final result = await adapter.requestPreview(
      file,
      PreviewMethod.cameraJpeg,
      maxEdge: 2048,
      maxBytes: 2 * 1024 * 1024,
    );

    expect(result, jpeg);
    expect(wire.calls.map((call) => call.op), [0x1005, 0x1008, 0x9803]);
    expect(wire.calls.last.params, [1, 0xd8b0]);
    expect(wire.calls.last.cap, 2 * 1024 * 1024 + 4);
    expect(wire.calls.where((call) => call.op == 0x1009), isEmpty);
  });

  test('camera JPEG PTP errors and timeouts fall back without disabling capability', () async {
    final jpeg = img.encodeJpg(quadrants());
    wire
      ..ops = [...sonyOps, 0x9801]
      ..previewJpeg = jpeg;
    await adapter.connect(candidate());
    final file = await adapter.describeFile('00010001:00000001');
    wire.calls.clear();

    wire.previewError = 0x2005;
    expect(
      await adapter.requestPreview(
        file,
        PreviewMethod.cameraJpeg,
        maxEdge: 2048,
        maxBytes: 2 * 1024 * 1024,
      ),
      isNull,
    );
    expect(adapter.verifiedPreviewMethods(adapter.previewDevice(file)), [
      PreviewMethod.cameraJpeg,
    ]);

    wire.previewError = 0x2009;
    expect(
      await adapter.requestPreview(
        file,
        PreviewMethod.cameraJpeg,
        maxEdge: 2048,
        maxBytes: 2 * 1024 * 1024,
      ),
      isNull,
    );
    expect(adapter.connected, isTrue);

    wire
      ..previewError = null
      ..previewThrow = TimeoutException('camera preview timed out');
    expect(
      await adapter.requestPreview(
        file,
        PreviewMethod.cameraJpeg,
        maxEdge: 2048,
        maxBytes: 2 * 1024 * 1024,
      ),
      isNull,
    );
    wire.previewThrow = null;
    expect(
      await adapter.requestPreview(
        file,
        PreviewMethod.cameraJpeg,
        maxEdge: 2048,
        maxBytes: 2 * 1024 * 1024,
      ),
      jpeg,
    );
    expect(wire.calls.where((call) => call.op == 0x1009), isEmpty);
  });

  test(
    'camera JPEG rejects malformed responses and over-budget data',
    () async {
      final jpeg = img.encodeJpg(quadrants());
      final cases = <(String, Uint8List)>[
        (
          'short length prefix',
          Uint8List.fromList([...ptpPackUint32(jpeg.length - 1), ...jpeg]),
        ),
        (
          'long length prefix',
          Uint8List.fromList([...ptpPackUint32(jpeg.length + 1), ...jpeg]),
        ),
        (
          'truncated payload',
          Uint8List.fromList([
            ...ptpPackUint32(jpeg.length),
            ...jpeg.sublist(0, jpeg.length - 2),
          ]),
        ),
        ('trailing bytes', Uint8List.fromList([...previewResponse(jpeg), 0])),
        (
          'non JPEG',
          Uint8List.fromList([
            ...ptpPackUint32(32),
            ...List<int>.filled(32, 0),
          ]),
        ),
        (
          'invalid JPEG structure',
          Uint8List.fromList([...ptpPackUint32(4), 0xff, 0xd8, 0xff, 0xd9]),
        ),
      ];
      wire
        ..ops = [...sonyOps, 0x9801]
        ..previewJpeg = jpeg;
      await adapter.connect(candidate());
      final file = await adapter.describeFile('00010001:00000001');

      for (final (label, data) in cases) {
        wire.previewData = data;
        expect(
          await adapter.requestPreview(
            file,
            PreviewMethod.cameraJpeg,
            maxEdge: 2048,
            maxBytes: 2 * 1024 * 1024,
          ),
          isNull,
          reason: label,
        );
      }

      wire.previewData = previewResponse(jpeg);
      expect(
        await adapter.requestPreview(
          file,
          PreviewMethod.cameraJpeg,
          maxEdge: 2048,
          maxBytes: jpeg.length - 1,
        ),
        isNull,
        reason: 'over budget',
      );
      wire.previewData = previewResponse(jpeg);
      expect(
        await adapter.requestPreview(
          file,
          PreviewMethod.cameraJpeg,
          maxEdge: 2048,
          maxBytes: jpeg.length,
        ),
        jpeg,
      );
      expect(wire.calls.where((call) => call.op == 0x1009), isEmpty);
    },
  );

  test(
    'camera JPEG returns null when the connection closes during the request',
    () async {
      wire
        ..ops = [...sonyOps, 0x9801]
        ..previewJpeg = img.encodeJpg(quadrants())
        ..previewGate = Completer<void>();
      await adapter.connect(candidate());
      final file = await adapter.describeFile('00010001:00000001');
      final pending = adapter.requestPreview(
        file,
        PreviewMethod.cameraJpeg,
        maxEdge: 2048,
        maxBytes: 2 * 1024 * 1024,
      );
      await wire.previewStarted.future.timeout(const Duration(seconds: 3));
      await adapter.close();
      wire.previewGate!.complete();
      expect(await pending, isNull);
    },
  );

  test(
    'camera JPEG rejects a preview when metadata changes mid-request',
    () async {
      wire
        ..ops = [...sonyOps, 0x9801]
        ..previewJpeg = img.encodeJpg(quadrants())
        ..previewGate = Completer<void>();
      await adapter.connect(candidate());
      final file = await adapter.describeFile('00010001:00000001');
      final pending = adapter.requestPreview(
        file,
        PreviewMethod.cameraJpeg,
        maxEdge: 2048,
        maxBytes: 2 * 1024 * 1024,
      );
      await wire.previewStarted.future.timeout(const Duration(seconds: 3));
      wire.modified = '20261111T130001';
      final changed = await adapter.describeFile(file.id);
      expect(changed.thumbnailKey, isNot(file.thumbnailKey));
      wire.previewGate!.complete();
      expect(await pending, isNull);
    },
  );

  test(
    'camera JPEG carries EXIF orientation 6 or 8 into one rotation',
    () async {
      wire.ops = [...sonyOps, 0x9801];
      await adapter.connect(candidate());
      final file = await adapter.describeFile('00010001:00000001');
      for (final (orientation, corners) in [(6, '2031'), (8, '1302')]) {
        final jpeg = img.encodeJpg(
          quadrants()..exif.imageIfd.orientation = orientation,
        );
        wire.previewJpeg = jpeg;
        final bytes = await adapter.requestPreview(
          file,
          PreviewMethod.cameraJpeg,
          maxEdge: 2048,
          maxBytes: 2 * 1024 * 1024,
        );
        expect(bytes, jpeg);
        final prepared = await preparePreview(bytes!, 2048);
        expectPreview(prepared!.bytes, 64, 96, corners);
      }
    },
  );

  test(
    'legacy JPEG preview reads extend a prefix from offset 0 without 0x101b',
    () async {
      final preview = img.encodeJpg(quadrants());
      const previewOffset = 20000;
      final content = mpfJpegContent(preview, previewOffset: previewOffset);
      final previewEnd = previewOffset + preview.length;
      final size = 256 * 1024;
      wire
        ..ops = [...sonyOps.where((op) => op != 0x9219), 0x9211]
        ..repeatLegacyHeader = true
        ..content = content
        ..size = size;
      await adapter.connect(candidate());
      final file = (await adapter.listFiles()).items.first;
      wire.calls.clear();
      final read = adapter.openPreviewRanges(file);
      expect(await read(0, 8192), content.sublist(0, 8192));
      expect(wire.calls.map((call) => call.op), [0x1005, 0x1008, 0x9211]);
      wire.calls.clear();

      final part = await read(previewOffset + 100, 100);
      expect(part, content.sublist(previewOffset + 100, previewOffset + 200));
      expect(wire.calls.map((call) => call.op), [0x9211]);
      expect(wire.calls.single.params, [1, 0, 0, previewEnd]);
      expect(wire.calls.single.cap, previewEnd);

      wire.calls.clear();
      expect(
        await read(previewOffset, 50),
        content.sublist(previewOffset, previewOffset + 50),
      );
      expect(wire.calls, isEmpty);

      await adapter.close();
      await adapter.connect(candidate());
      expect(await read(previewOffset + 100, 100), isNull);
    },
  );

  test('switching photos during verification skips the stale range', () async {
    wire.size = 256 * 1024;
    await adapter.connect(candidate());
    final file = (await adapter.listFiles()).items.first;
    wire.calls.clear();
    final gate = wire.metadataGate = Completer<void>();
    var current = true;
    final read = adapter.openPreviewRanges(file, isNeeded: () => current);
    final pending = read(0, 8192);
    await wire.metadataStarted.future.timeout(const Duration(seconds: 3));
    current = false;
    gate.complete();
    expect(await pending, isNull);
    expect(wire.calls.map((call) => call.op), [0x1005, 0x1008]);
  });

  test('legacy JPEG preview prefix skips long Exif and XMP segments', () async {
    final preview = img.encodeJpg(quadrants());
    const mpfOffset = 105389;
    const previewOffset = 110000;
    final content = mpfJpegContent(
      preview,
      previewOffset: previewOffset,
      mpfOffset: mpfOffset,
    );
    wire
      ..ops = [...sonyOps.where((op) => op != 0x9219), 0x9211]
      ..repeatLegacyHeader = true
      ..content = content
      ..size = 2 * 1024 * 1024 + 7;
    await adapter.connect(candidate());
    final file = (await adapter.listFiles()).items.first;
    wire.calls.clear();
    final reader = EmbeddedPreviewReader(adapter);
    final result = await reader.read(file);

    expect(result?.bytes, preview);
    expect(wire.calls.map((call) => call.op).toSet(), {0x1005, 0x1008, 0x9211});
    final ranges = wire.calls.where((call) => call.op == 0x9211).toList();
    expect(ranges, isNotEmpty);
    expect(
      ranges.every((call) => call.params[1] == 0 && call.params[2] == 0),
      isTrue,
    );
    expect(
      ranges.last.params.last,
      greaterThanOrEqualTo(previewOffset + preview.length),
    );
  });

  test(
    'prefix-only JPEG stops at the MPF index for an unreachable tail',
    () async {
      const indexOffset = 105389;
      final prefix = mpfJpegContent(
        img.encodeJpg(quadrants()),
        previewOffset: 110000,
        mpfOffset: indexOffset,
      );
      ByteData.sublistView(prefix)
        ..setUint32(indexOffset + 54, 565409)
        ..setUint32(indexOffset + 58, 14659072 - indexOffset - 8);
      wire
        ..ops = [...basicOps, 0x9211]
        ..repeatLegacyHeader = true
        ..content = prefix
        ..size = 15224481;
      await adapter.connect(candidate());
      final file = (await adapter.listFiles()).items.first;
      wire.calls.clear();
      expect(await EmbeddedPreviewReader(adapter).read(file), isNull);
      expect(wire.calls.map((call) => call.op), [0x1005, 0x1008, 0x9211]);
      expect(wire.calls.last.params, [1, 0, 0, 128 * 1024]);
    },
  );

  for (final (label, length, fileSize, succeeds) in [
    ('one bounded prefix', 565247, 25025280, true),
    ('larger than 1 MiB within budget', 1500000, 25025280, true),
    ('prefix beyond quarter of file', 1400000, 6000000, false),
    ('prefix beyond 2 MiB', 2000000, 25025280, false),
  ]) {
    test('legacy RAW $label for the preview', () async {
      const start = 118946;
      final end = start + length;
      final raw = ByteData(end)
        ..setUint32(0, 0x4d4d002a)
        ..setUint32(4, 8)
        ..setUint16(8, 1)
        ..setUint32(10, 0x01120003)
        ..setUint32(14, 1)
        ..setUint16(18, 8)
        ..setUint32(22, 26)
        ..setUint16(26, 2)
        ..setUint32(28, 0x02010004)
        ..setUint32(32, 1)
        ..setUint32(36, start)
        ..setUint32(40, 0x02020004)
        ..setUint32(44, 1)
        ..setUint32(48, length)
        ..setUint16(start, 0xffd8)
        ..setUint16(end - 2, 0xffd9);
      wire.ops = [...basicOps, 0x9211];
      wire.repeatLegacyHeader = true;
      wire.exifHead = raw.buffer.asUint8List();
      wire.extension = 'ARW';
      wire.size = fileSize;
      await adapter.connect(candidate());
      final file = (await adapter.listFiles()).items.first;
      wire.calls.clear();
      final preview = await EmbeddedPreviewReader(adapter).read(file);
      if (succeeds) {
        expect(preview?.orientation, 8);
        expect(preview?.bytes.length, length);
        expect(wire.calls.map((call) => call.op), [
          0x1005,
          0x1008,
          0x9211,
          0x9211,
        ]);
        expect(wire.calls.last.params, [1, 0, 0, end]);
        expect(wire.calls.last.cap, end);
      } else {
        expect(preview, isNull);
        expect(wire.calls.skip(2).map((call) => call.params), [
          [1, 0, 0, 8192],
        ]);
      }
    });
  }

  test('preview reads share verification and reject stale metadata', () async {
    await adapter.connect(candidate());
    wire.exifHead = exifHead(8);
    wire.thumbnail = img.encodeJpg(quadrants());
    final file = (await adapter.listFiles()).items.first;
    await adapter.loadThumbnail(file.id);
    wire.calls.clear();
    final read = adapter.openPreviewRanges(file);
    expect(await read(0, 8192), wire.exifHead!.sublist(0, 8192));
    expect(await read(5, 4), [5, 6, 7, 8]);
    expect(await read(9, 4), [9, 10, 11, 12]);
    expect(wire.calls.map((call) => call.op), [0x1005, 0x1008, 0x9219, 0x9219]);
    wire.modified = '20261111T134500';
    await adapter.describeFile(file.id);
    wire.calls.clear();
    expect(await read(13, 4), isNull);
    expect(wire.calls, isEmpty);
    expect(await adapter.openPreviewRanges(file)(0, 8192), isNull);
    expect(wire.calls.map((call) => call.op), [0x1005, 0x1008]);
  });

  test('newest metadata advances before completion and card removal never publishes an empty library', () async {
    wire.handles = List.generate(30, (index) => index + 1);
    final profile = await adapter.connect(candidate());
    final store = FileCameraMetadataStore(directory: temp);
    final calendar = CameraCalendarController(
      adapter: adapter,
      cameraId: profile.id,
      store: store,
    );
    addTearDown(calendar.dispose);
    final partial = <int>[];
    calendar.addListener(() {
      if (!calendar.hasSnapshot && calendar.files.isNotEmpty) {
        partial.add(calendar.totalCount);
        expect(calendar.files.first.id, '00010001:0000001e');
      }
    });
    await calendar.ready;
    expect(partial, [8, 28]);
    expect(calendar.totalCount, 30);
    final synced = calendar.lastSync;
    wire.stores = [];
    await calendar.refresh();
    expect(calendar.error, isNotNull);
    expect(calendar.lastSync, synced);
    expect(calendar.totalCount, 30);
    wire.stores = [0x10001];
    wire.errors[0x1008] = 0x2009;
    await calendar.refresh(forceFull: true);
    expect(calendar.error, isNotNull);
    expect((await store.read(profile.id))!.files, hasLength(30));
    wire.errors.clear();
    wire.handles = [];
    await calendar.refresh();
    expect(calendar.error, isNull);
    expect(calendar.hasSnapshot, isTrue);
    expect((await store.read(profile.id))!.files, isEmpty);
  });

  test('a card or handle set changed during a scan cannot replace the previous snapshot', () async {
    wire.handles = [1, 2];
    final profile = await adapter.connect(candidate());
    final store = FileCameraMetadataStore(directory: temp);
    final calendar = CameraCalendarController(
      adapter: adapter,
      cameraId: profile.id,
      store: store,
    );
    addTearDown(calendar.dispose);
    await calendar.ready;
    final saved = calendar.lastSync!;
    final gate = wire.metadataGate = Completer<void>();
    final pending = calendar.refresh(forceFull: true);
    await wire.metadataStarted.future.timeout(const Duration(seconds: 3));
    wire.handles = [2, 3];
    gate.complete();
    await pending;
    expect(calendar.error, isNotNull);
    expect(calendar.lastSync, saved);
    final restored = await store.read(profile.id);
    expect(restored!.savedAt.isAtSameMomentAs(saved), isTrue);
    await calendar.refresh();
    final full = await adapter.refreshMetadata(
      cached: const {},
      forceFull: true,
    );
    expect(
      calendar.files.map((file) => (file.id, file.thumbnailKey)),
      unorderedEquals(full.files.map((file) => (file.id, file.thumbnailKey))),
    );
    expect(calendar.error, isNull);
  });

  test(
    'metadata refresh reuses stable handles and reads only newly added objects',
    () async {
      wire.handles = [1, 2, 3];
      wire.names.addAll({1: 'KEEP1.JPG', 2: 'DELETE.JPG', 3: 'KEEP2.JPG'});
      await adapter.connect(candidate());
      final first = await adapter.refreshMetadata(cached: const {});
      final cached = {for (final file in first.files) file.id: file};

      wire.handles = [1, 3, 4];
      wire.names[4] = 'NEW.JPG';
      wire.calls.clear();
      final next = await adapter.refreshMetadata(
        cached: cached,
        cachedSignature: first.sourceSignature,
      );

      expect(next.usedFullScan, isFalse);
      expect(next.handleStabilityVerified, isTrue);
      expect(next.removedIds, {'00010001:00000002'});
      expect(next.addedIds, {'00010001:00000004'});
      expect(next.files.map((file) => file.id), {
        '00010001:00000001',
        '00010001:00000003',
        '00010001:00000004',
      });
      expect(
        wire.calls
            .where((call) => call.op == 0x1008)
            .map((call) => call.params),
        [
          [4],
        ],
      );
    },
  );
  test(
    'a reconnect reads only new handles from the persisted snapshot',
    () async {
      final store = FileCameraMetadataStore(directory: temp);
      wire
        ..handles = [1, 2]
        ..names.addAll({1: 'OLD1.JPG', 2: 'OLD2.JPG'});
      final profile = await adapter.connect(candidate());
      final initial = CameraCalendarController(
        adapter: adapter,
        cameraId: profile.id,
        store: store,
      );
      await initial.ready;
      initial.dispose();
      await adapter.close();

      wire
        ..handles = [2, 3]
        ..names[3] = 'NEW.JPG';
      await adapter.connect(candidate());
      wire.calls.clear();
      final resumed = CameraCalendarController(
        adapter: adapter,
        cameraId: profile.id,
        store: FileCameraMetadataStore(directory: temp),
      );
      addTearDown(resumed.dispose);
      await resumed.ready;

      expect(resumed.files.map((file) => file.id), {
        '00010001:00000002',
        '00010001:00000003',
      });
      expect(
        wire.calls
            .where((call) => call.op == 0x1008)
            .map((call) => call.params),
        [
          [3],
        ],
      );
      expect(
        (await store.read(profile.id))!.files.map((file) => file.id),
        unorderedEquals(['00010001:00000002', '00010001:00000003']),
      );
    },
  );
  test(
    'directory handles listed by 0x1007 do not defeat snapshot reuse',
    () async {
      final store = FileCameraMetadataStore(directory: temp);
      wire.handles = [1, 2, 3];
      wire.directories.addAll({1, 3});
      final profile = await adapter.connect(candidate());
      final initial = CameraCalendarController(
        adapter: adapter,
        cameraId: profile.id,
        store: store,
      );
      await initial.ready;
      expect(initial.files.single.id, '00010001:00000002');
      initial.dispose();
      await adapter.close();

      await adapter.connect(candidate());
      wire.calls.clear();
      final resumed = CameraCalendarController(
        adapter: adapter,
        cameraId: profile.id,
        store: FileCameraMetadataStore(directory: temp),
      );
      addTearDown(resumed.dispose);
      await resumed.ready;

      expect(resumed.files.single.id, '00010001:00000002');
      expect(
        wire.calls
            .where((call) => call.op == 0x1008)
            .map((call) => call.params),
        [
          [1],
          [3],
        ],
      );
    },
  );
  test(
    'a storage signature mismatch rebuilds all metadata from the camera',
    () async {
      wire.handles = [1, 2];
      await adapter.connect(candidate());
      final first = await adapter.refreshMetadata(cached: const {});
      final cached = {for (final file in first.files) file.id: file};

      wire.label = 'CARD2';
      wire.calls.clear();
      final next = await adapter.refreshMetadata(
        cached: cached,
        cachedSignature: first.sourceSignature,
      );

      expect(next.usedFullScan, isTrue);
      expect(next.handleStabilityVerified, isFalse);
      expect(next.addedIds, {'00010001:00000001', '00010001:00000002'});
      expect(
        wire.calls
            .where((call) => call.op == 0x1008)
            .map((call) => call.params),
        [
          [1],
          [2],
        ],
      );
      expect(
        next.files.map((file) => file.thumbnailKey),
        isNot(cached.values.map((file) => file.thumbnailKey)),
      );
    },
  );
  test('a reused lower handle falls back to a full metadata scan', () async {
    wire.handles = [2, 4];
    await adapter.connect(candidate());
    final first = await adapter.refreshMetadata(cached: const {});
    final cached = {for (final file in first.files) file.id: file};

    wire.handles = [2, 3];
    wire.calls.clear();
    final next = await adapter.refreshMetadata(
      cached: cached,
      cachedSignature: first.sourceSignature,
    );

    expect(next.usedFullScan, isTrue);
    expect(next.handleStabilityVerified, isFalse);
    expect(next.addedIds, {'00010001:00000002', '00010001:00000003'});
    expect(
      wire.calls.where((call) => call.op == 0x1008).map((call) => call.params),
      [
        [3],
        [2],
        [3],
      ],
    );
  });
  test(
    'metadata refresh and embedded-orientation thumbnails never read originals',
    () async {
      wire.handles = [1, 2];
      await adapter.connect(candidate());
      await adapter.refreshMetadata(cached: const {});

      wire.thumbnail = img.encodeJpg(
        quadrants()..exif.imageIfd.orientation = 6,
      );
      await adapter.loadThumbnail('00010001:00000001');

      expect(
        wire.calls.where(
          (call) =>
              call.op == 0x1009 ||
              call.op == 0x9211 ||
              call.op == 0x9219 ||
              call.op == 0x101b,
        ),
        isEmpty,
      );
    },
  );
  test(
    'weak serial uses UDN or remains unverified with ephemeral scope',
    () async {
      wire.serial = '00000000';
      await adapter.connect(candidate());
      final weak = adapter.profile!.id;
      expect(adapter.cacheNamespace, isNull);
      await adapter.close();
      await adapter.connect(candidate());
      expect(adapter.profile!.id, isNot(weak));
      await adapter.close();
      final udn = candidate(id: 'uuid:00112233-4455-6677-8899-aabbccddeeff');
      await adapter.connect(udn);
      expect(adapter.cacheNamespace, isNotNull);
    },
  );
  test(
    'UDN identity survives reconnect using the returned saved profile',
    () async {
      wire.serial = '';
      final saved = await adapter.connect(
        candidate(id: 'uuid:00112233-4455-6677-8899-aabbccddeeff'),
      );
      final namespace = adapter.cacheNamespace;
      await adapter.close();
      final resumed = await adapter.connect(saved);
      expect(resumed.id, saved.id);
      expect(adapter.cacheNamespace, namespace);
      expect(
        resumed.connectionConfiguration['udn'],
        'uuid:00112233-4455-6677-8899-aabbccddeeff',
      );
    },
  );
  test(
    'storage protocol error explains Smartphone contents connection',
    () async {
      wire.errors[0x1004] = 0x2013;
      await expectLater(
        adapter.connect(candidate()),
        throwsA(
          predicate((e) => '$e'.contains('智能手机') && '$e'.contains('0x2013')),
        ),
      );
    },
  );

  test(
    'large sentinel size uses UInt64 property and rejects unverified size',
    () async {
      wire.size = 0x100000000 + 99;
      await adapter.connect(candidate());
      expect(
        (await adapter.describeFile('00010001:00000001')).byteLength,
        wire.size,
      );
      expect(wire.calls.last.params, [1, 0xdc04]);
      await adapter.close();
      wire.ops.remove(0x9803);
      await adapter.connect(candidate());
      await expectLater(
        adapter.describeFile('00010001:00000001'),
        throwsA(predicate((e) => '$e'.contains('大小'))),
      );
    },
  );
  test(
    'NoThumbnail never falls back to original and thumbnail cap is 2MiB',
    () async {
      await adapter.connect(candidate());
      expect(await adapter.loadThumbnail('00010001:00000001'), isNull);
      expect(wire.calls.last.op, 0x100a);
      expect(wire.calls.last.cap, 2 * 1024 * 1024);
      expect(wire.calls.any((c) => c.op == 0x1009), isFalse);
    },
  );
  test(
    'oversized preview is resized in isolation and RAW signatures are rejected',
    () async {
      await adapter.connect(candidate());
      wire.thumbnail = img.encodeJpg(img.Image(width: 1000, height: 600));
      final bytes = await adapter.loadThumbnail('00010001:00000001');
      expect(bytes, isNotNull);
      final decoded = img.decodeJpg(bytes!)!;
      expect(decoded.width, 512);
      expect(decoded.height, lessThanOrEqualTo(512));
      wire.thumbnail = Uint8List.fromList([0x49, 0x49, 0x2a, 0, 1, 2, 3]);
      expect(await adapter.loadThumbnail('00010001:00000001'), isNull);
    },
  );
  test(
    'JPEG decoder rotations and reflections survive transcoding once',
    () async {
      await adapter.connect(candidate());
      wire.extension = 'ARW';
      final raw = await adapter.describeFile('00010001:00000001');
      wire.calls.clear();
      for (final (tag, width, height, corners) in [
        (null, 96, 64, '0123'),
        (1, 96, 64, '0123'),
        (2, 96, 64, '1032'),
        (3, 96, 64, '3210'),
        (4, 96, 64, '2301'),
        (5, 64, 96, '0213'),
        (6, 64, 96, '2031'),
        (7, 64, 96, '3120'),
        (8, 64, 96, '1302'),
        (9, 96, 64, '0123'),
      ]) {
        wire.thumbnail = img.encodeJpg(
          quadrants()..exif.imageIfd.orientation = tag,
        );
        expectPreview(
          (await adapter.loadThumbnail(raw.id))!,
          width,
          height,
          corners,
        );
      }
      wire.thumbnail = img.encodeJpg(
        quadrants(width: 1200, height: 750)..exif.imageIfd.orientation = 7,
      );
      expectPreview((await adapter.loadThumbnail(raw.id))!, 320, 512, '3120');
      final preview = await adapter.loadRawPreview(raw);
      expectPreview(preview!.bytes, 750, 1200, '3120');
      expect(preview.quality, RawPreviewQuality.thumbnail);
      expect(wire.calls.map((call) => call.op).toSet(), {0x100a, 0x9219});
      expect(wire.calls.where((call) => call.op == 0x9219), hasLength(1));
    },
  );
  test(
    'EXIF-less thumbnails read original orientation only when shown',
    () async {
      await adapter.connect(candidate());
      wire.extension = 'ARW';
      wire.exifHead = exifHead(6);
      final page = await adapter.listFiles();
      final raw = page.items.first;
      expect(
        wire.calls.where(
          (call) =>
              call.op == 0x1009 ||
              call.op == 0x101b ||
              call.op == 0x9211 ||
              call.op == 0x9219,
        ),
        isEmpty,
      );
      // Real Sony GetThumb returns a plain JPEG with no orientation tag.
      wire.thumbnail = img.encodeJpg(quadrants());
      wire.calls.clear();
      final thumbnail = await adapter.loadThumbnail(raw.id);
      expectPreview(thumbnail!, 64, 96, '2031');
      expect(wire.calls.map((call) => call.op).toSet(), {0x100a, 0x9219});
      expect(wire.calls.last.params, [1, 0, 0, 8 * 1024]);
    },
  );
  test(
    '0x9219-only cameras decode orientation from the original header',
    () async {
      wire.ops = sonyOps.where((op) => op != 0x101b && op != 0x9211).toList();
      await adapter.connect(candidate());
      wire.extension = 'ARW';
      wire.exifHead = exifHead(6);
      final page = await adapter.listFiles();
      final raw = page.items.first;
      wire.thumbnail = img.encodeJpg(quadrants());
      wire.calls.clear();
      final thumbnail = await adapter.loadThumbnail(raw.id);
      expectPreview(thumbnail!, 64, 96, '2031');
      expect(wire.calls.map((call) => call.op), [0x100a, 0x9219]);
      expect(wire.calls.last.params, [1, 0, 0, 8 * 1024]);
    },
  );
  test(
    '0x9211-only cameras decode orientation from the original header',
    () async {
      wire.ops = [
        ...sonyOps.where((op) => op != 0x9219 && op != 0x101b),
        0x9211,
      ];
      await adapter.connect(candidate());
      wire.extension = 'ARW';
      wire.exifHead = exifHead(6);
      final page = await adapter.listFiles();
      final raw = page.items.first;
      wire.thumbnail = img.encodeJpg(quadrants());
      wire.calls.clear();
      final thumbnail = await adapter.loadThumbnail(raw.id);
      expectPreview(thumbnail!, 64, 96, '2031');
      expect(wire.calls.map((call) => call.op), [0x100a, 0x9211]);
      expect(wire.calls.last.params, [1, 0, 0, 8 * 1024]);
    },
  );
  test(
    'RAW and JPG with the same base name read orientation once lazily',
    () async {
      await adapter.connect(candidate());
      wire.handles = [1, 2];
      wire.names.addAll({1: 'DSC0001.ARW', 2: 'DSC0001.JPG'});
      wire.exifHead = exifHead(8);
      final page = await adapter.listFiles();
      expect(page.items.map((file) => file.name), [
        'DSC0001.ARW',
        'DSC0001.JPG',
      ]);
      expect(
        wire.calls.where(
          (call) =>
              call.op == 0x1009 ||
              call.op == 0x101b ||
              call.op == 0x9211 ||
              call.op == 0x9219,
        ),
        isEmpty,
      );
      wire.thumbnail = img.encodeJpg(quadrants());
      expectPreview(
        (await adapter.loadThumbnail(page.items.first.id))!,
        64,
        96,
        '1302',
      );
      expectPreview(
        (await adapter.loadThumbnail(page.items.last.id))!,
        64,
        96,
        '1302',
      );
      expect(wire.calls.where((call) => call.op == 0x9219), hasLength(1));
    },
  );
  test('unreliable PNG orientation leaves landscape pixels alone', () async {
    await adapter.connect(candidate());
    for (final sample in [
      img.encodePng(quadrants()),
      portraitPng(corruptChecksum: true),
      portraitPng(orientation: img.IfdValueShort(9)),
      portraitPng(orientation: img.IfdValueShort.list([6, 8])),
    ]) {
      wire.thumbnail = sample;
      final thumbnail = await adapter.loadThumbnail('00010001:00000001');
      expectPreview(thumbnail!, 96, 64, '0123');
    }
  });
  test(
    'drops stale preview-orientation cache and reopens upright offline',
    () async {
      await adapter.connect(candidate());
      final file = await adapter.describeFile('00010001:00000001');
      final legacy = jsonEncode([
        'thumbnail-v2',
        'camera/card',
        file.id,
        file.thumbnailKey,
        file.byteLength,
        file.capturedAt?.toIso8601String(),
      ]);
      final cache = ThumbnailDiskCache(directory: temp);
      await cache.write(legacy, img.encodeJpg(quadrants()));
      final first = ThumbnailRepository(
        adapter: adapter,
        namespace: 'camera/card',
        diskCache: cache,
      );
      wire.thumbnail = portraitPng();
      wire.calls.clear();
      final loaded = await first.loadForPreview(file);
      first.dispose();
      await cache.close();
      expectPreview(loaded!, 64, 96, '2031');
      expect(wire.calls.map((call) => call.op).toSet(), {0x100a});

      wire.calls.clear();
      wire.thumbnail = null;
      final reopened = ThumbnailDiskCache(directory: temp);
      addTearDown(reopened.close);
      final next = ThumbnailRepository(
        adapter: adapter,
        namespace: 'camera/card',
        diskCache: reopened,
      );
      addTearDown(next.dispose);
      final cached = await next.loadForPreview(file);
      expect(cached, loaded);
      expectPreview(cached!, 64, 96, '2031');
      expect(wire.calls, isEmpty);
    },
  );
  test('PNG EXIF orients both thumbnail and larger RAW preview once', () async {
    await adapter.connect(candidate());
    wire.extension = 'ARW';
    final raw = await adapter.describeFile('00010001:00000001');
    wire.thumbnail = portraitPng(width: 768, height: 480);
    wire.calls.clear();
    final thumbnail = await adapter.loadThumbnail(raw.id);
    final preview = await adapter.loadRawPreview(raw);
    expectPreview(thumbnail!, 320, 512, '2031');
    expectPreview(preview!.bytes, 480, 768, '2031');
    expect(preview.quality, RawPreviewQuality.thumbnail);
    expect(wire.calls.map((call) => call.op).toSet(), {0x100a});
  });
  test(
    'large GetThumb stays a thumbnail without requesting the original',
    () async {
      await adapter.connect(candidate());
      wire.extension = 'ARW';
      final raw = await adapter.describeFile('00010001:00000001');
      wire.thumbnail = img.encodeJpg(img.Image(width: 1200, height: 800));
      await adapter.loadThumbnail(raw.id);
      wire.thumbnail = null; // The gallery already received the camera image.

      final preview = await adapter.loadRawPreview(raw);

      expect(preview?.quality, RawPreviewQuality.thumbnail);
      expect(img.decodeJpg(preview!.bytes)?.width, 1200);
      expect(wire.calls.last.op, 0x9219);
      expect(wire.calls.where((c) => c.op == 0x9219).single.cap, 8 * 1024);
      expect(
        wire.calls.where(
          (c) =>
              c.op == 0x1009 ||
              c.op == 0x9211 ||
              (c.op == 0x9219 && c.cap > 8 * 1024),
        ),
        isEmpty,
      );
    },
  );
  test('small or missing camera image has no enhanced RAW preview', () async {
    await adapter.connect(candidate());
    wire.extension = 'ARW';
    final raw = await adapter.describeFile('00010001:00000001');
    wire.thumbnail = img.encodeJpg(img.Image(width: 320, height: 240));
    await adapter.loadThumbnail(raw.id);
    expect(await adapter.loadRawPreview(raw), isNull);
    wire.thumbnail = null;
    await adapter.loadThumbnail(raw.id);
    expect(await adapter.loadRawPreview(raw), isNull);
    expect(
      wire.calls.where(
        (c) =>
            c.op == 0x1009 ||
            c.op == 0x9211 ||
            (c.op == 0x9219 && c.cap > 8 * 1024),
      ),
      isEmpty,
    );
  });
  test('resume uses actual part length and known source bytes with 1MiB large chunks', () async {
    await adapter.connect(candidate());
    final meta = await adapter.describeFile('00010001:00000001');
    adapter.expectFile(
      meta.id,
      sourceVersion: meta.thumbnailKey,
      byteLength: meta.byteLength,
    );
    final part = File('${temp.path}/image.part');
    await part.writeAsBytes(List.generate(23, (i) => i % 251));
    final updates = await adapter.downloadOriginal(meta.id, part.path).toList();
    final chunks = wire.calls.where((c) => c.op == 0x9219).toList();
    expect(chunks.first.params, [1, 23, 0, 1024 * 1024]);
    expect(chunks.every((c) => c.streaming), isTrue);
    expect(wire.calls.any((c) => c.op == 0x9211), isFalse);
    expect(updates.last.bytesTransferred, wire.size);
    expect(await part.length(), wire.size);
    final content = await part.readAsBytes();
    expect(
      content.asMap().entries.every((e) => e.value == e.key % 251),
      isTrue,
    );
  });
  test('failed chunk rolls file back to last committed progress', () async {
    wire.failOffset = 1024 * 1024;
    await adapter.connect(candidate());
    final part = File('${temp.path}/image.part');
    await expectLater(
      adapter.downloadOriginal('00010001:00000001', part.path).toList(),
      throwsA(anything),
    );
    expect(await part.length(), 1024 * 1024);
  });
  test(
    'legacy 0x9211 chunked download is used when 0x9219 is absent',
    () async {
      wire.ops.remove(0x9219);
      wire.ops.add(0x9211);
      await adapter.connect(candidate());
      final part = File('${temp.path}/legacy.part');
      await adapter
          .downloadOriginal('00010001:00000001', part.path)
          .drain<void>();
      expect(wire.calls.any((c) => c.op == 0x9211), isTrue);
      expect(wire.calls.any((c) => c.op == 0x9219), isFalse);
      expect(
        await part.readAsBytes(),
        List.generate(wire.size, (i) => i % 251),
      );
    },
  );
  test('source revision change refuses queued file before writing', () async {
    await adapter.connect(candidate());
    final meta = await adapter.describeFile('00010001:00000001');
    adapter.expectFile(
      meta.id,
      sourceVersion: meta.thumbnailKey,
      byteLength: meta.byteLength,
    );
    wire.modified = '20261111T130000';
    final part = File('${temp.path}/image.part');
    await part.writeAsBytes([1, 2, 3]);
    await expectLater(
      adapter.downloadOriginal(meta.id, part.path).toList(),
      throwsA(anything),
    );
    expect(await part.readAsBytes(), [1, 2, 3]);
    expect(wire.calls.any((c) => c.op == 0x9219), isFalse);
  });
  test(
    '32-bit partial fallback is negotiated, short video opcode never used',
    () async {
      wire.ops.remove(0x9219);
      wire.size = 17;
      await adapter.connect(candidate());
      final part = File('${temp.path}/image.part');
      await part.writeAsBytes([0, 1, 2]);
      await adapter
          .downloadOriginal('00010001:00000001', part.path)
          .drain<void>();
      expect(wire.calls.last.op, 0x101b);
      expect(wire.calls.last.params, [1, 3, 14]);
    },
  );
  test('GetObject-only capability restarts partial file instead of claiming resume', () async {
    wire.ops.removeWhere((op) => op == 0x9219 || op == 0x101b);
    wire.size = 17;
    await adapter.connect(candidate());
    final part = File('${temp.path}/image.part');
    await part.writeAsBytes([99, 99, 99]);
    await adapter
        .downloadOriginal('00010001:00000001', part.path)
        .drain<void>();
    expect(wire.calls.last.op, 0x1009);
    expect(wire.calls.last.streaming, isTrue);
    expect(await part.readAsBytes(), List.generate(17, (i) => i));
  });
  test(
    'already complete partial emits verified completion without transfer',
    () async {
      wire.size = 7;
      await adapter.connect(candidate());
      final part = File('${temp.path}/complete.part');
      await part.writeAsBytes(List.generate(7, (i) => i));
      final progress = await adapter
          .downloadOriginal('00010001:00000001', part.path)
          .toList();
      expect(progress, hasLength(1));
      expect(progress.single.bytesTransferred, 7);
      expect(wire.calls.any((c) => c.op == 0x9219 || c.op == 0x1009), isFalse);
    },
  );
  test(
    'short successful response rolls back rather than advancing offset',
    () async {
      wire.size = 15;
      wire.shortSuccess = true;
      await adapter.connect(candidate());
      final part = File('${temp.path}/short.part');
      await part.writeAsBytes([0, 1, 2]);
      await expectLater(
        adapter.downloadOriginal('00010001:00000001', part.path).toList(),
        throwsFormatException,
      );
      expect(await part.readAsBytes(), [0, 1, 2]);
    },
  );
  test(
    'unsupported large partial falls back only to advertised standard partial',
    () async {
      wire.size = 15;
      wire.errors[0x9219] = 0x2005;
      await adapter.connect(candidate());
      final part = File('${temp.path}/fallback.part');
      await part.writeAsBytes([0, 1, 2]);
      await adapter
          .downloadOriginal('00010001:00000001', part.path)
          .drain<void>();
      expect(wire.calls.last.op, 0x101b);
      expect(wire.calls.last.params, [1, 3, 12]);
      expect(await part.readAsBytes(), List.generate(15, (i) => i));
    },
  );
  test(
    'unrepresentable standard-partial offset refuses without truncating',
    () async {
      wire.ops.removeWhere((op) => op == 0x9219 || op == 0x1009);
      wire.size = 0x100000020;
      await adapter.connect(candidate());
      final part = File('${temp.path}/large.part');
      final handle = await part.open(mode: FileMode.write);
      await handle.truncate(0x100000009);
      await handle.close();
      await expectLater(
        adapter.downloadOriginal('00010001:00000001', part.path).toList(),
        throwsUnsupportedError,
      );
      expect(await part.length(), 0x100000009);
      expect(wire.calls.any((c) => c.op == 0x101b), isFalse);
    },
  );
  test(
    'queued byte-length mismatch rejects before touching the part file',
    () async {
      await adapter.connect(candidate());
      adapter.expectFile('00010001:00000001', byteLength: 999);
      final part = File('${temp.path}/changed.part');
      await part.writeAsBytes([7]);
      await expectLater(
        adapter.downloadOriginal('00010001:00000001', part.path).drain<void>(),
        throwsStateError,
      );
      expect(await part.readAsBytes(), [7]);
    },
  );
  test('pixel bomb header is rejected before image decoding', () async {
    await adapter.connect(candidate());
    final header = ByteData(24);
    header.setUint32(0, 0x89504e47);
    header.setUint32(4, 0x0d0a1a0a);
    header.setUint32(8, 13);
    header.setUint32(12, 0x49484452);
    header.setUint32(16, 100000);
    header.setUint32(20, 100000);
    wire.thumbnail = header.buffer.asUint8List();
    expect(await adapter.loadThumbnail('00010001:00000001'), isNull);
  });

  test(
    '64-bit resume keeps high offset and does not truncate beyond 4GiB',
    () async {
      final offset = 0x100000000 + 9;
      wire.size = offset + 7;
      await adapter.connect(candidate());
      final part = File('${temp.path}/large.part');
      final f = await part.open(mode: FileMode.write);
      await f.truncate(offset);
      await f.close();
      await adapter
          .downloadOriginal('00010001:00000001', part.path)
          .drain<void>();
      expect(wire.calls.last.params, [1, 9, 1, 7]);
      expect(await part.length(), offset + 7);
    },
  );
  test('symlink part is rejected without touching target', () async {
    await adapter.connect(candidate());
    final target = File('${temp.path}/target');
    await target.writeAsString('safe');
    final link = Link('${temp.path}/image.part');
    await link.create(target.path);
    await expectLater(
      adapter.downloadOriginal('00010001:00000001', link.path).drain<void>(),
      throwsA(anything),
    );
    expect(await target.readAsString(), 'safe');
  });
  test('cancel immediately closes transport and suppresses completion or late writes', () async {
    wire.block = Completer<void>();
    await adapter.connect(candidate());
    final part = File('${temp.path}/image.part');
    var updates = 0;
    var done = false;
    final sub = adapter
        .downloadOriginal('00010001:00000001', part.path)
        .listen(
          (_) => updates++,
          onDone: () => done = true,
          onError: (Object _) {},
        );
    await wire.entered.future;
    await sub.cancel().timeout(const Duration(seconds: 1));
    expect(wire.connected, isFalse);
    final length = await part.length();
    wire.block!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(await part.length(), length);
    expect(done, isFalse);
    expect(updates, 0);
  });
}

// The production adapter still validates a LAN IPv4. Only this injected test
// transport redirects the socket to a loopback virtual camera.
class LocalTestTransport extends PtpIpTransport {
  LocalTestTransport(this.port) : super(keepAliveInterval: null);
  final int port;
  @override
  Future<void> connect({
    required String host,
    required int port,
    required Uint8List guid,
    String friendlyName = 'CamPort',
    DiagnosticContext diagnostic = const DiagnosticContext(),
  }) => super.connect(
    host: '127.0.0.1',
    port: this.port,
    guid: guid,
    friendlyName: friendlyName,
    diagnostic: diagnostic,
  );
}
