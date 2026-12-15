import 'dart:io';
import 'dart:typed_data';

import 'package:camport/data/sony/sony_discovery.dart';
import 'package:camport/data/sony/sony_ptp_adapter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import '../tool/mock_camera.dart';
import 'sony_ptp_adapter_test.dart' show LocalTestTransport;

void main() {
  for (final partial in [true, false]) {
    test(
      'local PTP/IP camera scans and imports with partial=$partial',
      () async {
        final server = await MockCamera.start(count: 25, partial: partial);
        addTearDown(server.close);
        final adapter = SonyPtpCameraAdapter(
          guid: Uint8List.fromList(List.generate(16, (i) => i)),
          transport: LocalTestTransport(server.port),
        );
        addTearDown(adapter.close);
        await adapter.connect(
          SonyCameraEndpoint.manual('192.168.1.1').toProfile(),
        );
        expect(server.requests[0x9212], 1);
        final first = await adapter.listFiles();
        expect(first.items, hasLength(8));
        expect(first.nextCursor, isNotNull);
        final rest = await adapter.listFiles(cursor: first.nextCursor);
        expect(rest.items, hasLength(17));
        expect(rest.nextCursor, isNull);
        final file = first.items.first;
        expect(file.capturedAt?.day, isNot(rest.items.last.capturedAt?.day));
        final thumb = img.decodeJpg((await adapter.loadThumbnail(file.id))!)!;
        expect(thumb.width, lessThanOrEqualTo(320));
        expect(thumb.height, lessThanOrEqualTo(320));
        expect(server.requests[0x1009], isNull);
        final original = await File(
          'docs/design/sony-transfer/assets/coast.jpg',
        ).readAsBytes();
        expect(
          await adapter.readPreviewRange(file, 12, 128),
          partial ? orderedEquals(original.sublist(12, 140)) : isNull,
        );
        final dir = await Directory.systemTemp.createTemp('camport_mock_');
        addTearDown(() => dir.delete(recursive: true));
        final part = File('${dir.path}/photo.part');
        await adapter.downloadOriginal(file.id, part.path).drain<void>();
        expect(await part.readAsBytes(), original);
        expect(server.requests[partial ? 0x101b : 0x1009], isNotNull);
      },
    );
  }
}
