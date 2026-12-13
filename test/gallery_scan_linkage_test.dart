import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:camport/domain/models/camera_file.dart';
import 'package:camport/domain/models/camera_page.dart';
import 'package:camport/domain/models/transfer_progress.dart';

import 'gallery_screen_test.dart' show openGallery;
import 'gallery_test.dart' show ListingAdapter;

CameraFile shot(String stem, String extension, int? day) {
  return at(stem, extension, day == null ? null : DateTime(2026, 11, day));
}

CameraFile at(String stem, String extension, DateTime? capturedAt) {
  final name = '$stem.$extension';
  return CameraFile(
    id: '$stem-$extension'.toLowerCase(),
    name: name,
    extension: extension,
    format: CameraFileFormat.fromFileName(name),
    byteLength: 100,
    capturedAt: capturedAt,
  );
}

/// Controllable pagination: the first page is returned immediately and every
/// later cursor waits on an explicit gate, so tests can insert pages while the
/// gallery, calendar sheet or preview is open.
class LinkageAdapter extends ListingAdapter {
  LinkageAdapter(super.files);

  final cursors = <String?>[];
  final gates = <Completer<CameraPage<CameraFile>>>[];
  int originalRequests = 0;

  @override
  Future<CameraPage<CameraFile>> listFiles({
    String? cursor,
    bool newestFirst = false,
  }) {
    cursors.add(cursor);
    if (cursor == null) {
      return Future.value(CameraPage(items: files, nextCursor: 'page-2'));
    }
    final gate = Completer<CameraPage<CameraFile>>();
    gates.add(gate);
    return gate.future;
  }

  @override
  Stream<TransferProgress> downloadOriginal(String id, String destination) {
    originalRequests++;
    throw StateError('Browsing must never request originals');
  }
}

Future<void> swipe(WidgetTester tester, double distance) async {
  await tester.dragFrom(const Offset(320, 280), Offset(distance, 0));
  await tester.pumpAndSettle();
}

Finder inSheet(String text) =>
    find.descendant(of: find.byType(BottomSheet), matching: find.text(text));

void main() {
  testWidgets(
    'newer pages insert ahead of the open preview without changing the photo',
    (tester) async {
      final adapter = LinkageAdapter([
        shot('DSC_3', 'JPG', 12),
        shot('DSC_2', 'JPG', 11),
        shot('DSC_1', 'JPG', 10),
      ]);
      await openGallery(tester, adapter: adapter);
      await tester.tap(find.byKey(const ValueKey('preview-dsc_2-jpg')));
      await tester.pumpAndSettle();
      expect(find.text('2 / 3'), findsOneWidget);
      expect(find.text('DSC_2.JPG'), findsOneWidget);

      adapter.gates.single.complete(
        CameraPage(items: [shot('DSC_4', 'JPG', 13), shot('DSC_0', 'JPG', 9)]),
      );
      await tester.pumpAndSettle();

      expect(find.text('3 / 5'), findsOneWidget);
      expect(find.text('DSC_2.JPG'), findsOneWidget);
      expect(adapter.originalRequests, 0);

      await swipe(tester, -280);
      expect(find.text('4 / 5'), findsOneWidget);
      expect(find.text('DSC_1.JPG'), findsOneWidget);

      await swipe(tester, 280);
      expect(find.text('3 / 5'), findsOneWidget);
      expect(find.text('DSC_2.JPG'), findsOneWidget);
      expect(adapter.originalRequests, 0);
    },
  );

  testWidgets(
    'cross-page pairing keeps the open RAW member as the JPEG arrives',
    (tester) async {
      final adapter = LinkageAdapter([
        shot('DSC_2', 'ARW', 11),
        shot('DSC_1', 'JPG', 10),
      ]);
      await openGallery(tester, adapter: adapter);
      await tester.tap(find.byKey(const ValueKey('preview-dsc_2-arw')));
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.textContaining('· RAW ·'), findsOneWidget);

      adapter.gates.single.complete(
        CameraPage(items: [shot('DSC_2', 'JPG', 11)]),
      );
      await tester.pumpAndSettle();

      // The merged card now has both members, but the open member stays RAW.
      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.textContaining('· RAW ·'), findsOneWidget);
      final jpgButton = tester.widget<OutlinedButton>(
        find
            .ancestor(
              of: find.text('DSC_2.JPG'),
              matching: find.byType(OutlinedButton),
            )
            .first,
      );
      final rawButton = tester.widget<OutlinedButton>(
        find
            .ancestor(
              of: find.text('DSC_2.ARW'),
              matching: find.byType(OutlinedButton),
            )
            .first,
      );
      expect(jpgButton.onPressed, isNotNull);
      expect(rawButton.onPressed, isNull);
      expect(adapter.originalRequests, 0);
    },
  );

  testWidgets(
    'calendar sheet updates markers, selected count and status per page',
    (tester) async {
      final adapter = LinkageAdapter([
        at('NOV', 'JPG', DateTime(2026, 11, 12)),
        at('UNK', 'JPG', null),
      ]);
      await openGallery(tester, adapter: adapter);
      await tester.tap(find.text('全部日期'));
      await tester.pumpAndSettle();
      expect(find.text('2026年11月'), findsOneWidget);
      expect(inSheet('扫描中 · 已扫描 2 个文件，结果未完整'), findsOneWidget);

      await tester.tap(find.text('12'));
      await tester.pumpAndSettle();
      expect(inSheet('查看 11 月 12 日 · 已扫描 1 个文件'), findsOneWidget);

      adapter.gates.single.complete(
        CameraPage(
          items: [
            at('NOV2', 'JPG', DateTime(2026, 11, 12)),
            at('DEC', 'JPG', DateTime(2026, 12, 1)),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('2026年11月'), findsOneWidget);
      expect(inSheet('查看 11 月 12 日 · 共 2 个文件'), findsOneWidget);
      expect(inSheet('全库结果 · 共 4 个文件'), findsOneWidget);
      expect(adapter.originalRequests, 0);
    },
  );
}
