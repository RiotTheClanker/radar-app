/// A position that keeps updating, for chasing.
///
/// `locate.dart` answers "where am I" once. Chasing asks it continuously, and
/// that changes what is acceptable: GPS only, never the IP fallback. An IP
/// fix polled in a loop would be a request to a third party every few
/// seconds that says nothing new — it resolves the carrier's gateway, which
/// does not move as the car does — so a device with no GPS gets told so
/// rather than a marker that pretends to follow it.
///
/// Foreground only. The stream is opened while the app is on screen and
/// closed when it is hidden; there is no background permission and no
/// foreground service, and nothing here leaves the device.
library;

import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, immutable;
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';

import 'locate.dart' show LocateFailure;

/// One position report from the device.
@immutable
class LiveFix {
  const LiveFix({
    required this.position,
    required this.time,
    this.accuracyM,
    this.headingDeg,
    this.speedMps,
  });

  factory LiveFix.fromPosition(Position p) => LiveFix(
        position: LatLng(p.latitude, p.longitude),
        time: p.timestamp,
        // Platforms report "unknown" as zero or negative rather than null.
        accuracyM: p.accuracy > 0 ? p.accuracy : null,
        headingDeg: p.heading >= 0 && p.heading <= 360 ? p.heading : null,
        speedMps: p.speed >= 0 ? p.speed : null,
      );

  final LatLng position;
  final DateTime time;

  /// Horizontal accuracy radius in metres, when the device says.
  final double? accuracyM;

  /// Course over the ground, degrees clockwise from north, as reported. Only
  /// meaningful while moving; see [LiveTrack.heading] for the one to draw.
  final double? headingDeg;

  /// Ground speed, metres per second.
  final double? speedMps;
}

/// Check that GPS can be used, asking for permission if it has not been
/// decided. Null means go ahead; otherwise why not.
///
/// Called from the live-location button, so the prompt comes from something
/// the user just pressed.
Future<LocateFailure?> prepareLiveLocation() async {
  try {
    if (!await Geolocator.isLocationServiceEnabled()) {
      return LocateFailure.serviceDisabled;
    }
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    return switch (permission) {
      LocationPermission.deniedForever => LocateFailure.permissionDeniedForever,
      LocationPermission.denied => LocateFailure.permissionDenied,
      _ => null,
    };
  } catch (_) {
    // No location plugin on this platform (a desktop without a location
    // service), or the platform threw. Either way there is no GPS to follow.
    return LocateFailure.unavailable;
  }
}

/// The device's position as it changes.
///
/// High accuracy with a small distance filter: a chaser at a crossroads
/// needs to know which side of the storm they are on, and the filter keeps a
/// parked car from producing a stream of identical fixes.
Stream<LiveFix> livePositions() => Geolocator.getPositionStream(
      locationSettings: liveLocationSettings(defaultTargetPlatform),
    ).map(LiveFix.fromPosition);

/// The stream settings for [platform]. Separate so the choice can be tested.
LocationSettings liveLocationSettings(TargetPlatform platform) {
  const filterM = 5;
  if (platform == TargetPlatform.android) {
    return AndroidSettings(
      accuracy: LocationAccuracy.high,
      distanceFilter: filterM,
      // Once every two seconds is a car's length at highway speed between
      // fixes, which is all the map can show, and half the radio time of
      // the one-second default.
      intervalDuration: const Duration(seconds: 2),
      // No foregroundNotificationConfig: that would start a foreground
      // service and keep GPS on with the screen off, which this does not do.
    );
  }
  return const LocationSettings(
    accuracy: LocationAccuracy.high,
    distanceFilter: filterM,
  );
}

/// What to draw for a stream of fixes: where, which way, and whether it is
/// still current. Pure, so it can be tested without a device.
class LiveTrack {
  LiveTrack({this.staleAfter = const Duration(seconds: 30)});

  /// A fix that arrived longer ago than this is drawn as lost: the marker stays where it was,
  /// greyed, rather than vanishing or claiming to be current.
  final Duration staleAfter;

  LiveFix? _fix;
  DateTime? _receivedAt;
  double? _heading;

  LiveFix? get fix => _fix;

  /// The direction to point the marker, or null to draw a plain dot.
  ///
  /// Held when the car stops: a GPS course at walking pace is noise, and a
  /// marker spinning at a stop light is worse than one that keeps pointing
  /// the way it was going.
  double? get heading => _heading;

  /// Below this a reported course is noise. About 3.4 mph.
  static const minCourseSpeedMps = 1.5;

  /// Below this a move between two fixes is too short to give a bearing.
  static const minBearingMoveM = 15.0;

  static const _distance = Distance();

  /// Take a new fix. [receivedAt] is when it arrived, which is what
  /// staleness is measured from: a fix's own timestamp comes from the
  /// receiver's clock, and some report it in ways that would make a fresh
  /// fix look old.
  void add(LiveFix next, {required DateTime receivedAt}) {
    final prev = _fix;
    final speed = next.speedMps;
    if (speed != null &&
        speed >= minCourseSpeedMps &&
        next.headingDeg != null) {
      _heading = next.headingDeg! % 360;
    } else if (speed == null && prev != null) {
      // Desktops and some receivers give no speed or course at all; the
      // bearing between fixes is the best there is, once the move is longer
      // than the noise.
      final moved = _distance.as(LengthUnit.Meter, prev.position, next.position);
      final noise = next.accuracyM ?? 0;
      if (moved >= minBearingMoveM && moved > noise) {
        _heading = _distance.bearing(prev.position, next.position) % 360;
      }
    }
    _fix = next;
    _receivedAt = receivedAt;
  }

  void clear() {
    _fix = null;
    _receivedAt = null;
    _heading = null;
  }

  /// When the newest fix arrived.
  DateTime? get receivedAt => _receivedAt;

  /// True once the newest fix is older than [staleAfter] at [now].
  bool isStale(DateTime now) {
    final at = _receivedAt;
    if (at == null) return false;
    return now.difference(at) > staleAfter;
  }
}
