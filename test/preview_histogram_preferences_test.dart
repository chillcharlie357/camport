import 'dart:async';
import 'dart:convert';

import 'package:camport/data/local/gallery_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

import 'gallery_test.dart' show MemoryStore;

void main() {
  test('histogram visibility defaults on and persists additively with filmstrip settings', () async {
    final store = MemoryStore();
    final prefs = GalleryPreferences(store: store);
    addTearDown(prefs.dispose);
    await prefs.ready;
    expect(prefs.histogramVisible, isTrue);

    prefs.setHistogramVisible(false);
    prefs.setFilmstripVisible(false);
    prefs.setFilmstripSize(FilmstripSize.small);
    await prefs.flush();

    final stored = jsonDecode(store.value!) as Map<String, dynamic>;
    expect(stored['version'], 1);
    expect(stored['histogramVisible'], isFalse);
    expect(stored['filmstripVisible'], isFalse);
    expect(stored['filmstripSize'], 'small');

    final restored = GalleryPreferences(store: store);
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.histogramVisible, isFalse);
    expect(restored.filmstripVisible, isFalse);
    expect(restored.filmstripSize, FilmstripSize.small);
  });

  test('legacy v1 preferences without histogram visibility keep defaults and filmstrip data', () async {
    final store = MemoryStore()
      ..value =
          '{"version":1,"mergeRawJpeg":true,"filmstripVisible":false,'
          '"filmstripSize":"large","ratings":{"a":4}}';
    final prefs = GalleryPreferences(store: store);
    addTearDown(prefs.dispose);
    await prefs.ready;

    expect(prefs.error, isNull);
    expect(prefs.histogramVisible, isTrue);
    expect(prefs.filmstripVisible, isFalse);
    expect(prefs.filmstripSize, FilmstripSize.large);
    expect(prefs.rating('a'), 4);
  });

  test(
    'invalid histogram visibility falls back without discarding valid settings',
    () async {
      final store = MemoryStore()
        ..value =
            '{"version":1,"histogramVisible":"sometimes",'
            '"filmstripVisible":false,"ratings":{"valid":3}}';
      final prefs = GalleryPreferences(store: store);
      addTearDown(prefs.dispose);
      await prefs.ready;

      expect(prefs.error, isNull);
      expect(prefs.histogramVisible, isTrue);
      expect(prefs.filmstripVisible, isFalse);
      expect(prefs.rating('valid'), 3);
    },
  );

  test('failed histogram persistence is recoverable through retry', () async {
    final store = MemoryStore()..failWrite = true;
    final prefs = GalleryPreferences(store: store);
    addTearDown(prefs.dispose);
    await prefs.ready;
    prefs.setHistogramVisible(false);
    await prefs.flush();
    expect(prefs.error, isNotNull);

    store.failWrite = false;
    await prefs.retry();
    expect(prefs.error, isNull);

    final restored = GalleryPreferences(store: store);
    addTearDown(restored.dispose);
    await restored.ready;
    expect(restored.histogramVisible, isFalse);
  });

  test('histogram and filmstrip changes share serialized v1 writes', () async {
    final store = MemoryStore()..writeGate = Completer<void>();
    final prefs = GalleryPreferences(store: store);
    addTearDown(prefs.dispose);
    await prefs.ready;

    prefs.setHistogramVisible(false);
    await Future<void>.delayed(Duration.zero);
    prefs.setFilmstripVisible(false);
    store.writeGate!.complete();
    await prefs.flush();

    expect(store.maxActiveWrites, 1);
    final stored = jsonDecode(store.value!) as Map<String, dynamic>;
    expect(stored['version'], 1);
    expect(stored['histogramVisible'], isFalse);
    expect(stored['filmstripVisible'], isFalse);
  });
}
