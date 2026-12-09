/// The lightning feed's reconnects and the shared strike buffer.
///
/// No sockets: the client is handed fake channels.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:radar_app/data/lightning.dart';
import 'package:radar_app/state/strike_buffer.dart';

class _FakeChannel implements StrikeChannel {
  final controller = StreamController<dynamic>();
  final sent = <String>[];
  bool closed = false;
  @override
  Stream<dynamic> get messages => controller.stream;
  @override
  void send(String text) => sent.add(text);
  @override
  void close() {
    closed = true;
    unawaited(controller.close());
  }
}

Future<void> _wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  group('Blitzortung client', () {
    late List<_FakeChannel> opened;
    BlitzortungClient client({Duration idle = const Duration(seconds: 60)}) {
      opened = [];
      return BlitzortungClient(
        connect: (_) async {
          final c = _FakeChannel();
          opened.add(c);
          return c;
        },
        idleLimit: idle,
        backoff: () => Duration.zero,
      );
    }

    test('subscribes on connect', () async {
      final c = client();
      c.start();
      await _wait(1);
      expect(opened.single.sent, ['{"a": 111}']);
      c.stop();
    });

    test('a silent connection is closed and replaced', () async {
      final c = client(idle: const Duration(milliseconds: 50));
      c.start();
      await _wait(200);
      expect(opened.length, greaterThan(1),
          reason: 'no message within the idle limit means reconnect');
      expect(opened.first.closed, isTrue);
      c.stop();
    });

    test('a connection that keeps talking is left alone', () async {
      final c = client(idle: const Duration(milliseconds: 80));
      c.start();
      await _wait(1);
      for (var i = 0; i < 6; i++) {
        opened.single.controller.add('not a strike');
        await _wait(30);
      }
      expect(opened, hasLength(1));
      c.stop();
    });

    test('start twice, or stop then start, is one connection', () async {
      final c = client();
      c.start();
      c.start();
      await _wait(1);
      expect(opened, hasLength(1));

      c.stop();
      expect(opened.single.closed, isTrue);
      c.start();
      await _wait(20);
      expect(opened, hasLength(2));
      expect(opened.where((ch) => !ch.closed), hasLength(1));
      c.stop();
    });

    test('a stop during a reconnect leaves nothing running', () async {
      final c = client(idle: const Duration(milliseconds: 20));
      c.start();
      await _wait(10);
      c.stop();
      final n = opened.length;
      await _wait(100);
      expect(opened.length, n);
      expect(c.running, isFalse);
    });

    test('ignores messages that are not strikes', () {
      expect(parseStrikeMessage(null), isNull);
      expect(parseStrikeMessage(''), isNull);
      expect(parseStrikeMessage(42), isNull);
      expect(parseStrikeMessage('{"lat": 1}'), isNull);
    });
  });

  group('strike buffer', () {
    final now = DateTime.utc(2026, 12, 9, 12);
    Strike at(double lat, double lon, {int minutesAgo = 1}) =>
        Strike(now.subtract(Duration(minutes: minutesAgo)), LatLng(lat, lon));

    test('drops strikes past the window', () {
      final list = [at(35, -97, minutesAgo: 25), at(35, -97)];
      expect(pruneStrikes(list, now: now), 1);
      expect(list, hasLength(1));
    });

    test('over the cap, far-off strikes go before old local ones', () {
      final local = at(35, -97, minutesAgo: 19);
      final list = [
        local,
        at(-10, 20), // Africa
        at(-15, -50), // Brazil
        at(36, -98),
      ];
      final dropped = pruneStrikes(
        list,
        now: now,
        focus: const LatLng(35.3, -97.3),
        cap: 2,
      );
      expect(dropped, 2);
      expect(list.first, same(local), reason: 'order is kept');
      expect(list.map((s) => s.pos.latitude), [35, 36]);
    });

    test('with no view yet, the oldest go first', () {
      final list = [at(1, 1, minutesAgo: 3), at(2, 2, minutesAgo: 2), at(3, 3)];
      pruneStrikes(list, now: now, cap: 2);
      expect(list.map((s) => s.pos.latitude), [2, 3]);
    });

    test('ties at the limit still hold the cap exactly', () {
      final list = [for (var i = 0; i < 5; i++) at(35, -97)];
      pruneStrikes(list, now: now, focus: const LatLng(35, -97), cap: 3);
      expect(list, hasLength(3));
    });

    test('distance wraps across the date line', () {
      final near = at(0, 179.5);
      final list = [at(0, 100), near];
      pruneStrikes(list, now: now, focus: const LatLng(0, -179.5), cap: 1);
      expect(list.single, same(near));
    });
  });
}
