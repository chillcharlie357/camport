import 'dart:async';

import 'package:camport/data/local/camera_metadata_repository.dart';
import 'package:camport/domain/ports/camera_metadata_source.dart';
import 'package:camport/features/gallery/camera_calendar_controller.dart';
import 'package:camport/features/gallery/gallery_selection.dart';
import 'package:flutter_test/flutter_test.dart';

import 'calendar_fixtures.dart';

Future<void> settle() async {
  for (var index = 0; index < 8; index++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  test(
    'offline calendar reads only its saved snapshot without camera I/O',
    () async {
      final store = MemoryMetadataStore(
        CameraMetadataSnapshot(
          cameraId: 'camera-1',
          files: [calendarPhoto('one', DateTime.utc(2026, 11, 12))],
          savedAt: DateTime.utc(2026, 11, 13),
          sourceSignature: 'card-1',
        ),
      );
      final adapter = FakeCalendarAdapter()
        ..metadataSignature = null
        ..metadataSession = null;
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
        cachedOnly: true,
      );
      addTearDown(controller.dispose);
      await controller.ready;
      await controller.refresh(forceFull: true);
      expect(controller.countsByDay, {'2026-11-12': 1});
      expect(controller.isStale, isTrue);
      expect(adapter.refreshes, 0);
      expect(adapter.originalDownloads, 0);
      expect(store.writes, isEmpty);
    },
  );

  test(
    'cached counts render before the background refresh completes',
    () async {
      final first = calendarPhoto('first', DateTime.utc(2026, 5, 1));
      final second = calendarPhoto('second', DateTime.utc(2026, 5, 1));
      final added = calendarPhoto('added', DateTime.utc(2026, 5, 2));
      final store = MemoryMetadataStore(
        CameraMetadataSnapshot(
          cameraId: 'camera-1',
          files: [first, second],
          savedAt: DateTime.utc(2026, 5, 3),
          sourceSignature: 'cached-sig',
        ),
      );
      final adapter = FakeCalendarAdapter(files: [first, added])
        ..sourceSignature = 'current-sig'
        ..gate = Completer<CameraMetadataRefresh>();
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      addTearDown(controller.dispose);

      final ready = controller.ready;
      await settle();

      expect(controller.cacheLoaded, isTrue);
      expect(controller.hasSnapshot, isTrue);
      expect(controller.isScanning, isTrue);
      expect(controller.countsByDay, {'2026-05-01': 2});
      expect(adapter.refreshRequests.single.cached.keys, {'first', 'second'});
      expect(adapter.refreshRequests.single.signature, 'cached-sig');
      expect(store.writes, isEmpty);

      adapter.gate!.complete(
        CameraMetadataRefresh(
          files: [first, added],
          removedIds: {'second'},
          addedIds: {'added'},
          sourceSignature: 'current-sig',
        ),
      );
      await ready;

      expect(controller.countsByDay, {'2026-05-01': 1, '2026-05-02': 1});
      expect(controller.sourceSignature, 'current-sig');
      expect(store.writes, hasLength(1));
      expect(store.writes.single.files.map((file) => file.id), {
        'first',
        'added',
      });
    },
  );

  test('partial progress never replaces a complete cached snapshot', () async {
    final first = calendarPhoto('first', DateTime.utc(2026, 5, 1));
    final second = calendarPhoto('second', DateTime.utc(2026, 5, 1));
    final store = MemoryMetadataStore(
      CameraMetadataSnapshot(
        cameraId: 'camera-1',
        files: [first, second],
        savedAt: DateTime.utc(2026, 5, 3),
        sourceSignature: 'cached-sig',
      ),
    );
    final adapter = FakeCalendarAdapter(files: [second])
      ..sourceSignature = 'current-sig'
      ..progress = CameraMetadataRefresh(
        files: [first],
        complete: false,
        sourceSignature: 'current-sig',
      )
      ..gate = Completer<CameraMetadataRefresh>();
    final controller = CameraCalendarController(
      adapter: adapter,
      cameraId: 'camera-1',
      store: store,
    );
    addTearDown(controller.dispose);

    final ready = controller.ready;
    await settle();

    expect(controller.files.map((file) => file.id), {'first', 'second'});
    expect(controller.countsByDay, {'2026-05-01': 2});
    expect(controller.hasSnapshot, isTrue);
    expect(store.writes, isEmpty);

    adapter.gate!.complete(
      CameraMetadataRefresh(
        files: [second],
        removedIds: {'first'},
        sourceSignature: 'current-sig',
      ),
    );
    await ready;

    expect(controller.files.map((file) => file.id), {'second'});
    expect(store.writes, hasLength(1));
  });

  test(
    'partial progress from an empty cache is visible but not persisted',
    () async {
      final first = calendarPhoto('first', DateTime.utc(2026, 5, 1));
      final second = calendarPhoto('second', DateTime.utc(2026, 5, 2));
      final store = MemoryMetadataStore();
      final adapter = FakeCalendarAdapter(files: [first, second])
        ..progress = CameraMetadataRefresh(
          files: [first],
          complete: false,
          sourceSignature: 'sig',
        )
        ..gate = Completer<CameraMetadataRefresh>();
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      addTearDown(controller.dispose);

      final ready = controller.ready;
      await settle();

      expect(controller.cacheLoaded, isTrue);
      expect(controller.hasSnapshot, isFalse);
      expect(controller.countsByDay, {'2026-05-01': 1});
      expect(store.writes, isEmpty);

      adapter.gate!.complete(
        CameraMetadataRefresh(files: [first, second], sourceSignature: 'sig'),
      );
      await ready;

      expect(controller.hasSnapshot, isTrue);
      expect(controller.countsByDay, {'2026-05-01': 1, '2026-05-02': 1});
      expect(store.writes, hasLength(1));
    },
  );

  test(
    'a retry keeps the previous partial result until coverage grows',
    () async {
      final date = DateTime.utc(2026, 5, 1);
      final files = [
        for (var index = 0; index < 24; index++)
          calendarPhoto('photo-$index', date),
      ];
      final firstGate = Completer<CameraMetadataRefresh>();
      final adapter = FakeCalendarAdapter(files: files)
        ..metadataSignature = 'sig'
        ..sourceSignature = 'sig'
        ..progress = CameraMetadataRefresh(
          files: files.take(12).toList(),
          complete: false,
          sourceSignature: 'sig',
        )
        ..gate = firstGate;
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: MemoryMetadataStore(),
      );
      addTearDown(controller.dispose);

      final firstRun = controller.ready;
      await settle();
      expect(controller.totalCount, 12);
      firstGate.completeError(StateError('scan interrupted'));
      await firstRun;
      expect(controller.hasSnapshot, isFalse);
      expect(controller.totalCount, 12);

      final secondGate = Completer<CameraMetadataRefresh>();
      adapter
        ..progress = CameraMetadataRefresh(
          files: files.take(8).toList(),
          complete: false,
          sourceSignature: 'sig',
        )
        ..gate = secondGate;
      final retry = controller.refresh();
      await settle();

      expect(controller.totalCount, 12);
      secondGate.complete(
        CameraMetadataRefresh(files: files, sourceSignature: 'sig'),
      );
      await retry;

      expect(controller.hasSnapshot, isTrue);
      expect(controller.totalCount, 24);
    },
  );

  test(
    'a confirmed deletion updates counts, selection, and the snapshot',
    () async {
      final first = calendarPhoto('first', DateTime.utc(2026, 5, 1));
      final second = calendarPhoto('second', DateTime.utc(2026, 5, 2));
      final selection = GallerySelection()..toggleFile(first);
      final store = MemoryMetadataStore(
        CameraMetadataSnapshot(
          cameraId: 'camera-1',
          files: [first, second],
          savedAt: DateTime.utc(2026, 5, 3),
          sourceSignature: 'sig',
        ),
      );
      final adapter = FakeCalendarAdapter(files: [first, second]);
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
        selection: selection,
      );
      addTearDown(controller.dispose);
      addTearDown(selection.dispose);

      await controller.ready;
      expect(selection.ids, {'first'});

      await controller.removeFile('first');

      expect(controller.countsByDay, {'2026-05-02': 1});
      expect(selection.isEmpty, isTrue);
      expect(store.writes, isNotEmpty);
      expect(store.writes.last.files.map((file) => file.id), {'second'});
    },
  );

  test(
    'successive refreshes see contents changed after the first refresh',
    () async {
      final first = calendarPhoto('first', DateTime.utc(2026, 5, 1));
      final second = calendarPhoto('second', DateTime.utc(2026, 5, 2));
      final added = calendarPhoto('added', DateTime.utc(2026, 5, 3));
      final adapter = FakeCalendarAdapter(files: [first, second]);
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: MemoryMetadataStore(),
      );
      addTearDown(controller.dispose);

      await controller.ready;
      expect(controller.files.map((file) => file.id), {'first', 'second'});

      adapter.files = [second];
      await controller.refresh();
      expect(controller.files.map((file) => file.id), {'second'});

      adapter.files = [second, added];
      await controller.refresh();
      expect(controller.files.map((file) => file.id), {'second', 'added'});
      expect(adapter.refreshes, 3);
    },
  );

  test(
    'unverified identity neither reads nor writes the metadata store',
    () async {
      final first = calendarPhoto('first', DateTime.utc(2026, 5, 1));
      final store = MemoryMetadataStore(
        CameraMetadataSnapshot(
          cameraId: 'camera-1',
          files: [calendarPhoto('cached', DateTime.utc(2026, 5, 2))],
          savedAt: DateTime.utc(2026, 5, 3),
          sourceSignature: 'identity-sig',
        ),
      );
      final adapter = FakeCalendarAdapter(files: [first])
        ..metadataSignature = null;
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      addTearDown(controller.dispose);

      await controller.ready;

      expect(store.reads, 0);
      expect(store.writes, isEmpty);
      expect(controller.files.map((file) => file.id), {'first'});
    },
  );

  test(
    'a response from a replaced session is discarded and cache stays pending',
    () async {
      final cached = calendarPhoto('cached', DateTime.utc(2026, 5, 1));
      final live = calendarPhoto('live', DateTime.utc(2026, 5, 2));
      final adapter = FakeCalendarAdapter(files: [live])
        ..metadataSignature = 'identity-sig'
        ..gate = Completer<CameraMetadataRefresh>();
      final store = MemoryMetadataStore(
        CameraMetadataSnapshot(
          cameraId: 'camera-1',
          files: [cached],
          savedAt: DateTime.utc(2026, 5, 3),
          sourceSignature: 'identity-sig',
        ),
      );
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      addTearDown(controller.dispose);

      final ready = controller.ready;
      await settle();
      expect(controller.files.map((file) => file.id), {'cached'});
      adapter.metadataSession = 'session-2';
      adapter.gate!.complete(
        CameraMetadataRefresh(files: [live], sourceSignature: 'identity-sig'),
      );
      await ready;

      expect(controller.files.map((file) => file.id), {'cached'});
      expect(controller.isStale, isTrue);
      expect(store.writes, isEmpty);
    },
  );

  test(
    'disconnect cancels an in-flight refresh so reconnect starts a new one',
    () async {
      final first = calendarPhoto('first', DateTime.utc(2026, 5, 1));
      final second = calendarPhoto('second', DateTime.utc(2026, 5, 2));
      final adapter = FakeCalendarAdapter(files: [first])
        ..gate = Completer<CameraMetadataRefresh>();
      final controller = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: MemoryMetadataStore(),
      );
      addTearDown(controller.dispose);

      final firstRun = controller.ready;
      await settle();
      controller.markDisconnected();
      expect(controller.isScanning, isFalse);
      adapter.files = [second];
      final secondRun = controller.refresh();
      adapter.gate!.complete(
        CameraMetadataRefresh(files: [first], sourceSignature: 'identity-sig'),
      );
      await firstRun;
      await secondRun;

      expect(controller.files.map((file) => file.id), {'second'});
      expect(adapter.refreshes, 2);
    },
  );

  test(
    'an empty snapshot stays complete through interruption and a retry',
    () async {
      final added = calendarPhoto('new', DateTime.utc(2026, 4, 1));
      final saved = DateTime.utc(2026, 4, 2);
      final store = MemoryMetadataStore(
        CameraMetadataSnapshot(
          cameraId: 'camera-1',
          files: const [],
          savedAt: saved,
          sourceSignature: 'cached-sig',
        ),
      );
      final adapter = FakeCalendarAdapter(files: [added])
        ..progress = CameraMetadataRefresh(files: [added], complete: false)
        ..gate = Completer<CameraMetadataRefresh>();
      final calendar = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      addTearDown(calendar.dispose);
      final ready = calendar.ready;
      final simultaneous = calendar.refresh();
      await settle();
      expect(calendar.hasSnapshot, isTrue);
      expect(calendar.lastSync, saved);
      expect(calendar.files, isEmpty);
      expect(calendar.refresh(), same(calendar.refresh()));
      adapter.gate!.complete(
        CameraMetadataRefresh(files: [added], complete: false),
      );
      await Future.wait([ready, simultaneous]);
      expect(adapter.refreshes, 1);
      expect(calendar.error, isNotNull);
      expect(calendar.files, isEmpty);
      expect(calendar.lastSync, saved);
      expect(store.writes, isEmpty);

      await calendar.refresh(forceFull: true);
      expect(adapter.refreshRequests.last.forceFull, isTrue);
      expect(calendar.error, isNull);
      expect(calendar.files.single, added);
      expect(store.writes.single.files.single, added);
    },
  );

  test(
    'a changed epoch starts fresh without waiting for an obsolete response',
    () async {
      final old = calendarPhoto('old', DateTime.utc(2026, 4, 1));
      final next = calendarPhoto('next', DateTime.utc(2026, 4, 2));
      final adapter = FakeCalendarAdapter(files: [old]);
      final store = MemoryMetadataStore();
      final calendar = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      addTearDown(calendar.dispose);
      await calendar.ready;
      calendar.selection.toggleFile(old);
      final gate = adapter.gate = Completer<CameraMetadataRefresh>();
      final outdated = calendar.refresh();
      adapter
        ..metadataSession = 'session-2'
        ..metadataSignature = 'new-card'
        ..files = [next];
      await calendar.refresh();
      expect(adapter.refreshRequests.last.cached, isEmpty);
      expect(calendar.selection.isEmpty, isTrue);
      gate.complete(
        CameraMetadataRefresh(files: [old], sourceSignature: 'cached-sig'),
      );
      await outdated;
      expect(calendar.files.single.id, next.id);
      expect(store.writes, hasLength(2));
      expect(store.snapshot!.files.single.id, next.id);
    },
  );

  test('a changed session keeps selected files that still exist', () async {
    final keep = calendarPhoto('keep', DateTime.utc(2026, 4, 1));
    final remove = calendarPhoto('remove', DateTime.utc(2026, 4, 2));
    final adapter = FakeCalendarAdapter(files: [keep, remove]);
    final store = MemoryMetadataStore();
    final calendar = CameraCalendarController(
      adapter: adapter,
      cameraId: 'camera-1',
      store: store,
    );
    addTearDown(calendar.dispose);
    await calendar.ready;
    calendar.selection
      ..toggleFile(keep)
      ..toggleFile(remove);
    expect(calendar.selection.ids, {'keep', 'remove'});

    adapter
      ..metadataSession = 'session-2'
      ..metadataSignature = 'new-card'
      ..files = [keep];
    await calendar.refresh();

    expect(calendar.files.map((file) => file.id), ['keep']);
    expect(calendar.selection.ids, {'keep'});
    expect(calendar.selection.snapshotFor('keep')?.name, keep.name);
  });

  test(
    'a confirmed removal wins against an older scan of the same version',
    () async {
      final old = calendarPhoto('old', DateTime.utc(2026, 4, 1));
      final adapter = FakeCalendarAdapter(files: [old]);
      final store = MemoryMetadataStore();
      final calendar = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      addTearDown(calendar.dispose);
      await calendar.ready;
      final gate = adapter.gate = Completer<CameraMetadataRefresh>();
      final active = calendar.refresh();
      await calendar.removeFile(old.id, sourceVersion: 'wrong-version');
      expect(calendar.totalCount, 1);
      await calendar.removeFile(old.id, sourceVersion: old.thumbnailKey);
      gate.complete(
        CameraMetadataRefresh(files: [old], sourceSignature: 'cached-sig'),
      );
      await active;
      expect(calendar.files, isEmpty);
      expect(store.snapshot!.files, isEmpty);
    },
  );

  test(
    'cache failure leaves the previous snapshot readable until retry',
    () async {
      final added = calendarPhoto('new', DateTime.utc(2026, 4, 1));
      final adapter = FakeCalendarAdapter();
      final store = MemoryMetadataStore();
      final calendar = CameraCalendarController(
        adapter: adapter,
        cameraId: 'camera-1',
        store: store,
      );
      addTearDown(calendar.dispose);
      await calendar.ready;
      final previous = store.snapshot;
      store.writeError = StateError('disk full');
      adapter.files = [added, added];
      await calendar.refresh();
      expect(calendar.totalCount, 1);
      expect(calendar.persistenceError, isNotNull);
      expect(store.snapshot, same(previous));
      store.writeError = null;
      await calendar.refresh();
      expect(calendar.persistenceError, isNull);
      expect(store.snapshot!.files.single, added);
    },
  );
}
