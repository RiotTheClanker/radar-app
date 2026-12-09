/// Keeping the shared strike list to a size the map can draw.
library;

import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../data/lightning.dart';

/// How long a strike stays on the map.
const strikeWindow = Duration(minutes: 20);

/// The most strikes held at once.
const maxStrikes = 8000;

/// Drop strikes older than [strikeWindow], then, if more than [cap] are left,
/// the ones farthest from [focus]. Returns how many were dropped.
///
/// The feed is worldwide. Capping by age alone meant a busy day in Africa or
/// South America filled the buffer, and the twenty-minute window over a
/// quiet storm in Kansas shrank to a few minutes. Dropping by distance keeps
/// the whole window where someone is looking. With no [focus] yet, the
/// oldest go first. [strikes] stays in arrival order, which the map relies on
/// to draw the newest on top.
int pruneStrikes(
  List<Strike> strikes, {
  required DateTime now,
  LatLng? focus,
  int cap = maxStrikes,
}) {
  final before = strikes.length;
  final cutoff = now.toUtc().subtract(strikeWindow);
  strikes.removeWhere((s) => s.time.isBefore(cutoff));
  if (strikes.length > cap) {
    if (focus == null) {
      strikes.removeRange(0, strikes.length - cap);
    } else {
      final d = [for (final s in strikes) _distance2(focus, s.pos)];
      final sorted = List.of(d)..sort();
      final limit = sorted[cap - 1];
      // Ties at the limit could keep a few over the cap; the oldest of those
      // go, so the cap holds exactly.
      var keepAtLimit = cap - sorted.where((v) => v < limit).length;
      var i = 0;
      strikes.removeWhere((_) {
        final v = d[i++];
        if (v < limit) return false;
        if (v > limit) return true;
        return keepAtLimit-- <= 0;
      });
    }
  }
  return before - strikes.length;
}

/// Squared distance in degrees, with longitude shrunk by latitude. Only used
/// to rank strikes, so the square root and the earth's radius are left out.
double _distance2(LatLng a, LatLng b) {
  var dLon = (a.longitude - b.longitude).abs();
  if (dLon > 180) dLon = 360 - dLon;
  dLon *= math.cos((a.latitude + b.latitude) / 2 * math.pi / 180);
  final dLat = a.latitude - b.latitude;
  return dLat * dLat + dLon * dLon;
}
