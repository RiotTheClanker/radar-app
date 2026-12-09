import 'package:flutter_test/flutter_test.dart';
import 'package:radar_app/state/tile_health.dart';

void main() {
  test('a few failed tiles are not called out', () {
    final h = TileHealth(threshold: 3);
    h.failed();
    h.failed();
    expect(h.failing, isFalse);
    expect(h.hasFailures, isTrue);
  });

  test('a run of failures is, and one loaded tile clears it', () {
    final h = TileHealth(threshold: 3);
    var notified = 0;
    h.addListener(() => notified++);
    for (var i = 0; i < 5; i++) {
      h.failed();
    }
    expect(h.failing, isTrue);
    expect(notified, 1, reason: 'once, when it starts failing');
    h.loaded();
    expect(h.failing, isFalse);
    expect(h.hasFailures, isFalse);
    expect(notified, 2);
  });

  test('a success between failures resets the count', () {
    final h = TileHealth(threshold: 3);
    h.failed();
    h.failed();
    h.loaded();
    h.failed();
    h.failed();
    expect(h.failing, isFalse);
  });

  test('switching basemap starts afresh', () {
    final h = TileHealth(threshold: 2);
    h.watch('a');
    h.failed();
    h.failed();
    expect(h.failing, isTrue);
    h.watch('a');
    expect(h.failing, isTrue, reason: 'same source, nothing changes');
    h.watch('b');
    expect(h.failing, isFalse);
  });
}
