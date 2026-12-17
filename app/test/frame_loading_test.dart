/// Loading a loop's frames (#68, #69): bounded concurrency, order kept, and
/// one bad file dropped rather than failing the loop.
library;

import 'dart:async';
import 'dart:math' as math;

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

  group('renderAFewAtATime', () {
    test('returns every result in order', () async {
      final got = await renderAFewAtATime<int, int>(
        [5, 1, 4, 2],
        (i) async {
          await Future<void>.delayed(Duration(milliseconds: i));
          return i * 10;
        },
        stillWanted: () => true,
      );
      expect(got, [50, 10, 40, 20]);
    });

    test('never has more than the limit running', () async {
      var running = 0, most = 0;
      await renderAFewAtATime<int, int>(
        List.generate(12, (i) => i),
        (i) async {
          most = math.max(most, ++running);
          await Future<void>.delayed(const Duration(milliseconds: 2));
          running--;
          return i;
        },
        concurrency: 2,
        stillWanted: () => true,
      );
      expect(most, 2);
    });

    test('starts no more once the map has moved on', () async {
      final started = <int>[];
      var wanted = true;
      final got = await renderAFewAtATime<int, int>(
        List.generate(12, (i) => i),
        (i) async {
          started.add(i);
          // The user pans again while the third frame is drawing.
          if (i == 2) wanted = false;
          await Future<void>.delayed(const Duration(milliseconds: 1));
          return i;
        },
        concurrency: 2,
        stillWanted: () => wanted,
      );
      expect(started, [0, 1, 2]);
      expect(got.whereType<int>(), [0, 1, 2]);
      expect(got.length, 12);
    });

    test('a frame that failed stays null', () async {
      final got = await renderAFewAtATime<int, String>(
        [1, 2, 3],
        (i) async => i == 2 ? null : '$i',
        stillWanted: () => true,
      );
      expect(got, ['1', null, '3']);
    });
  });

  group('whether a pan needs a redraw', () {
    // Drawn: a 2 x 2 degree box at 1000 px a degree.
    const drawn = (n: 37.0, s: 35.0, e: -96.0, w: -98.0, width: 2000, height: 2000);
    const sameDetail =
        (n: 36.5, s: 35.5, e: -96.5, w: -97.5, width: 1000, height: 1000);

    test('a short drag inside what was drawn needs none', () {
      expect(
        viewNeedsRedraw(
          drawn: drawn,
          wanted: sameDetail,
          north: 36.4,
          south: 35.6,
          east: -96.6,
          west: -97.4,
        ),
        isFalse,
      );
    });

    test('a drag past the drawn edge does', () {
      expect(
        viewNeedsRedraw(
          drawn: drawn,
          wanted: sameDetail,
          north: 37.2,
          south: 36.4,
          east: -96.6,
          west: -97.4,
        ),
        isTrue,
      );
    });

    test('zooming in past its detail does, zooming in a little does not', () {
      bool at(int pxPerDeg) => viewNeedsRedraw(
            drawn: drawn,
            wanted: (
              n: 36.2,
              s: 35.8,
              e: -96.8,
              w: -97.2,
              width: (0.4 * pxPerDeg).round(),
              height: (0.4 * pxPerDeg).round(),
            ),
            north: 36.1,
            south: 35.9,
            east: -96.9,
            west: -97.1,
          );
      expect(at(1050), isFalse);
      expect(at(2000), isTrue);
    });
  });
}
