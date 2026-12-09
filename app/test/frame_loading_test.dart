/// Loading a loop's frames (#68, #69): bounded concurrency, order kept, and
/// one bad file dropped rather than failing the loop.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:radar_app/state/frame_loading.dart';

void main() {
  test('keeps the order of the keys whatever order loads finish in', () async {
    final delays = {'a': 30, 'b': 5, 'c': 15, 'd': 0};
    final got = await loadInOrder(['a', 'b', 'c', 'd'], (k) async {
      await Future<void>.delayed(Duration(milliseconds: delays[k]!));
      return k.toUpperCase();
    }, concurrency: 4);
    expect(got, [('a', 'A'), ('b', 'B'), ('c', 'C'), ('d', 'D')]);
  });

  test('never runs more than the limit at once', () async {
    var running = 0;
    var peak = 0;
    await loadInOrder(List.generate(6, (i) => '$i'), (k) async {
      running++;
      peak = running > peak ? running : peak;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      running--;
      return k;
    });
    expect(peak, 2);
  });

  test('loads more than one at a time', () async {
    final started = <String>[];
    final gate = Completer<void>();
    final done = loadInOrder(['a', 'b', 'c'], (k) async {
      started.add(k);
      await gate.future;
      return k;
    });
    await Future<void>.delayed(Duration.zero);
    expect(started.length, 2);
    gate.complete();
    await done;
  });

  test('starts with the newest key', () async {
    final started = <String>[];
    await loadInOrder(['old', 'mid', 'new'], (k) async {
      started.add(k);
      return k;
    }, concurrency: 1);
    expect(started.first, 'new');
  });

  test('drops a frame that fails and keeps the rest', () async {
    final got = await loadInOrder(['a', 'b', 'c'], (k) async {
      if (k == 'b') throw Exception('listed but not written yet');
      return k;
    });
    expect(got.map((e) => e.$1), ['a', 'c']);
  });

  test('throws when every frame fails, with the reason', () async {
    await expectLater(
      loadInOrder(['a', 'b'], (k) async => throw StateError('HTTP 503')),
      throwsA(isA<StateError>()),
    );
  });

  test('no keys means no frames, not an error', () async {
    expect(await loadInOrder<String>([], (k) async => k), isEmpty);
  });
}
