/// Live location for chasing: what a stream of fixes is drawn as, how the
/// tracker switches on, loses and regains the fix, and when a map move ends
/// following.
///
/// State tests, no widgets and no device. The GPS is a stream the test
/// writes to.
library;

import 'dart:async';

import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_map/flutter_map.dart' show MapEventSource;
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:radar_app/data/live_location.dart';
import 'package:radar_app/data/locate.dart';
import 'package:radar_app/state/live_tracker.dart';
import 'package:radar_app/ui/radar_pane.dart' show breaksFollow;
import 'package:radar_app/ui/workspace_state.dart';

final _t0 = DateTime.utc(2026, 5, 20, 22);

LiveFix _fix(
  double lat,
  double lon, {
  double? speed,
  double? heading,
  double? acc = 5,
}) =>
    LiveFix(
      position: LatLng(lat, lon),
      time: _t0,
      speedMps: speed,
      headingDeg: heading,
      accuracyM: acc,
    );

/// Lets the microtasks behind an `await` and a stream event run.
Future<void> _settle() => Future<void>.delayed(Duration.zero);

/// A GPS the test drives, counting how many times it was opened and closed.
class _Gps {
  StreamController<LiveFix>? _ctl;
  int opened = 0;
  int closed = 0;

  Stream<LiveFix> open() {
    opened++;
    _ctl = StreamController<LiveFix>(onCancel: () => closed++);
    return _ctl!.stream;
  }

  bool get listening => _ctl?.hasListener ?? false;
  void send(LiveFix f) => _ctl!.add(f);
  void fail(Object e) => _ctl!.addError(e);
}

void main() {
  group('LiveFix.fromPosition', () {
    Position pos({double acc = 8, double heading = 90, double speed = 20}) =>
        Position(
          latitude: 35.2,
          longitude: -97.4,
          timestamp: _t0,
          accuracy: acc,
          altitude: 0,
          altitudeAccuracy: 0,
          heading: heading,
          headingAccuracy: 0,
          speed: speed,
          speedAccuracy: 0,
        );

    test('keeps what the device measured', () {
      final f = LiveFix.fromPosition(pos());
      expect(f.position, const LatLng(35.2, -97.4));
      expect(f.accuracyM, 8);
      expect(f.headingDeg, 90);
      expect(f.speedMps, 20);
    });

    test('reads the platforms\' "unknown" values as unknown', () {
      final f = LiveFix.fromPosition(pos(acc: 0, heading: -1, speed: -1));
      expect(f.accuracyM, isNull);
      expect(f.headingDeg, isNull);
      expect(f.speedMps, isNull);
    });
  });

  group('LiveTrack heading', () {
    test('follows the course while moving', () {
      final t = LiveTrack()
        ..add(_fix(35, -97, speed: 25, heading: 45), receivedAt: _t0);
      expect(t.heading, 45);
    });

    test('is held through a stop, not spun by noise', () {
      final t = LiveTrack()
        ..add(_fix(35, -97, speed: 25, heading: 45), receivedAt: _t0)
        ..add(_fix(35, -97, speed: 0.3, heading: 210), receivedAt: _t0);
      expect(t.heading, 45);
    });

    test('is null until there is a direction to show', () {
      final t = LiveTrack()
        ..add(_fix(35, -97, speed: 0, heading: 0), receivedAt: _t0);
      expect(t.heading, isNull);
    });

    test('comes from the move between fixes when there is no speed', () {
      // About 1.1 km due east: a desktop receiver that reports no course.
      final t = LiveTrack()
        ..add(_fix(35, -97, speed: null), receivedAt: _t0)
        ..add(_fix(35, -96.988, speed: null), receivedAt: _t0);
      expect(t.heading, closeTo(90, 1));
    });

    test('ignores a move shorter than the fix is accurate', () {
      // ~20 m, with a 50 m accuracy circle: jitter, not travel.
      final t = LiveTrack()
        ..add(_fix(35, -97, speed: null), receivedAt: _t0)
        ..add(_fix(35.00018, -97, speed: null, acc: 50), receivedAt: _t0);
      expect(t.heading, isNull);
    });
  });

  test('a fix goes stale by when it arrived', () {
    final t = LiveTrack(staleAfter: const Duration(seconds: 30))
      ..add(_fix(35, -97), receivedAt: _t0);
    expect(t.isStale(_t0.add(const Duration(seconds: 29))), isFalse);
    expect(t.isStale(_t0.add(const Duration(seconds: 31))), isTrue);
  });

  group('liveLocationSettings', () {
    test('Android: high accuracy every two seconds, no foreground service', () {
      final s = liveLocationSettings(TargetPlatform.android);
      expect(s, isA<AndroidSettings>());
      final a = s as AndroidSettings;
      expect(a.accuracy, LocationAccuracy.high);
      expect(a.intervalDuration, const Duration(seconds: 2));
      expect(a.foregroundNotificationConfig, isNull);
    });

    test('desktop: high accuracy with a distance filter', () {
      final s = liveLocationSettings(TargetPlatform.windows);
      expect(s.accuracy, LocationAccuracy.high);
      expect(s.distanceFilter, greaterThan(0));
    });
  });

  group('LiveTracker', () {
    late _Gps gps;
    late DateTime now;
    late List<String> said;

    LiveTracker tracker({
      LocateFailure? refuse,
      Duration staleAfter = const Duration(seconds: 30),
    }) {
      final t = LiveTracker(
        prepare: () async => refuse,
        positions: gps.open,
        now: () => now,
        staleAfter: staleAfter,
      )..onMessage = said.add;
      addTearDown(t.dispose);
      return t;
    }

    setUp(() {
      gps = _Gps();
      now = _t0;
      said = [];
    });

    test('a refused permission leaves it off and opens nothing', () async {
      final t = tracker(refuse: LocateFailure.permissionDenied);
      expect(await t.start(), LocateFailure.permissionDenied);
      expect(t.on, isFalse);
      expect(gps.opened, 0);
    });

    test('switches on following, waits, then goes live', () async {
      final t = tracker();
      LiveFix? seen;
      t.onFix = (f) => seen = f;
      expect(await t.start(), isNull);
      expect(t.on, isTrue);
      expect(t.following, isTrue);
      expect(t.status, LiveStatus.waiting);

      gps.send(_fix(35.1, -97.2, speed: 20, heading: 10));
      await _settle();
      expect(t.status, LiveStatus.live);
      expect(seen?.position, const LatLng(35.1, -97.2));
      expect(t.track.heading, 10);
    });

    test('greys out when fixes stop, and says so once it comes back', () async {
      final t = tracker(staleAfter: const Duration(milliseconds: 30));
      await t.start();
      gps.send(_fix(35, -97));
      await _settle();

      now = now.add(const Duration(seconds: 1));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(t.status, LiveStatus.lost);
      expect(said, hasLength(1));

      gps.send(_fix(35.01, -97));
      await _settle();
      expect(t.status, LiveStatus.live);
      expect(said.last, 'GPS is back.');
    });

    test('a stream error after a fix keeps the last position, marked lost',
        () async {
      final t = tracker();
      await t.start();
      gps.send(_fix(35, -97));
      await _settle();
      gps.fail(const LocationServiceDisabledException());
      await _settle();
      expect(t.on, isTrue);
      expect(t.status, LiveStatus.lost);
      expect(t.track.fix?.position, const LatLng(35, -97));
      expect(said.single, contains('turned off'));

      // A second error is not a second toast.
      gps.fail(const LocationServiceDisabledException());
      await _settle();
      expect(said, hasLength(1));
    });

    test('an error before any fix switches off rather than waiting forever',
        () async {
      final t = tracker();
      await t.start();
      gps.fail(Exception('no receiver'));
      await _settle();
      expect(t.on, isFalse);
      expect(gps.closed, 1);
      expect(said.single, contains('not giving a GPS fix'));
    });

    test('losing the permission mid-drive switches off', () async {
      final t = tracker();
      await t.start();
      gps.send(_fix(35, -97));
      await _settle();
      gps.fail(const PermissionDeniedException('revoked'));
      await _settle();
      expect(t.on, isFalse);
    });

    test('closes the GPS while hidden and reopens it after, still following',
        () async {
      final t = tracker();
      await t.start();
      expect(gps.listening, isTrue);

      t.pause();
      expect(gps.listening, isFalse);
      expect(gps.closed, 1);

      t.resume();
      expect(gps.opened, 2);
      expect(gps.listening, isTrue);
      expect(t.following, isTrue);
    });

    test('switched on while hidden waits for the app to come back', () async {
      final t = tracker()..pause();
      await t.start();
      expect(t.on, isTrue);
      expect(gps.opened, 0);
      t.resume();
      expect(gps.opened, 1);
    });

    test('follow can be dropped and picked up; stop drops both', () async {
      final t = tracker();
      await t.start();
      t.setFollowing(false);
      expect(t.on, isTrue);
      expect(t.following, isFalse);
      t.setFollowing(true);
      expect(t.following, isTrue);

      gps.send(_fix(35, -97));
      await _settle();
      t.stop();
      expect(t.on, isFalse);
      expect(t.following, isFalse);
      expect(t.track.fix, isNull);
      expect(gps.listening, isFalse);
      expect(t.status, LiveStatus.off);
    });

    test('following is never true while off', () {
      final t = tracker()..setFollowing(true);
      expect(t.following, isFalse);
    });
  });

  group('breaksFollow', () {
    const a = LatLng(35, -97);
    const b = LatLng(35.2, -97.1);

    test('a drag, fling or arrow key that moves the map does', () {
      expect(breaksFollow(MapEventSource.onDrag, a, b), isTrue);
      expect(breaksFollow(MapEventSource.dragStart, a, b), isTrue);
      expect(breaksFollow(MapEventSource.flingAnimationController, a, b),
          isTrue);
      expect(breaksFollow(MapEventSource.keyboard, a, b), isTrue);
    });

    test('zooming does not, even when it shifts the centre', () {
      expect(breaksFollow(MapEventSource.scrollWheel, a, b), isFalse);
      expect(breaksFollow(MapEventSource.onMultiFinger, a, b), isFalse);
      expect(breaksFollow(MapEventSource.doubleTap, a, b), isFalse);
    });

    test('nor does the app moving the map itself', () {
      expect(breaksFollow(MapEventSource.mapController, a, b), isFalse);
    });

    test('a drag that has not moved anything yet does not', () {
      expect(breaksFollow(MapEventSource.onDrag, a, a), isFalse);
    });
  });

  group('in the workspace', () {
    test('live fixes become my location, and hiding the app closes the GPS',
        () async {
      final gps = _Gps();
      final ws = WorkspaceState(
        loadAlerts: () async => const [],
        live: LiveTracker(prepare: () async => null, positions: gps.open),
      );
      addTearDown(ws.dispose);

      await ws.live.start();
      var pings = 0;
      ws.addListener(() => pings++);
      gps.send(_fix(36.1, -95.9));
      await _settle();
      expect(ws.myLocation, const LatLng(36.1, -95.9));
      expect(pings, greaterThan(0));

      ws.pause();
      expect(gps.listening, isFalse);
      ws.resume();
      expect(gps.listening, isTrue);
    });
  });
}
