/// The storm motion that storm-relative velocity subtracts, and where it
/// came from.
///
/// The NWS's own storm-relative product uses the mean motion of the storms
/// its storm-tracking algorithm (SCIT) is following, from the same scan. This
/// does the same, from the published Level 3 STI product, and falls back to
/// the sounding's Bunkers right-mover estimate when no storm is being
/// tracked. Only when neither is available does it use a fixed motion, and
/// then it says so (#70).
library;

import 'dart:math' as math;

/// Where a [StormMotion] came from, best first.
enum StormMotionSource {
  /// Set by hand in the pane.
  user,

  /// The mean motion of the storms NOAA's storm tracking is following.
  stormTracks,

  /// The Bunkers right-mover estimate from the nearest weather balloon.
  sounding,

  /// Nothing better was available.
  assumed,
}

const _msPerKt = 0.514444;

class StormMotion {
  /// Degrees true the storm moves FROM, the way wind is quoted.
  final double fromDeg;
  final double speedKt;
  final StormMotionSource source;

  /// A few words on the source, e.g. `6 storms` or `OUN 12Z`.
  final String? detail;

  const StormMotion(this.fromDeg, this.speedKt, this.source, {this.detail});

  double get speedMs => speedKt * _msPerKt;

  /// The moment name the engine renders: `SRM@<from_deg>/<speed_ms>`.
  ///
  /// Rounded to a whole degree and a tenth of a m/s — finer than any storm
  /// motion is known to — so that two estimates which differ only in noise
  /// render, and cache, as the same product.
  String get engineMoment =>
      'SRM@${fromDeg.round() % 360}/${speedMs.toStringAsFixed(1)}';

  /// `from 240° at 23 kt`.
  String get motionText =>
      'from ${fromDeg.round() % 360}° at ${speedKt.round()} kt';

  /// What the pane shows: the motion and where it came from.
  String get label => switch (source) {
    StormMotionSource.user => 'Storm motion $motionText (set by you)',
    StormMotionSource.stormTracks =>
      'Storm motion $motionText (NOAA storm tracks'
          '${detail == null ? '' : ', $detail'})',
    StormMotionSource.sounding =>
      'Storm motion $motionText (sounding estimate'
          '${detail == null ? '' : ', $detail'})',
    StormMotionSource.assumed =>
      'Storm motion $motionText (assumed: no tracks or sounding)',
  };

  @override
  bool operator ==(Object other) =>
      other is StormMotion &&
      other.fromDeg == fromDeg &&
      other.speedKt == speedKt &&
      other.source == source &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(fromDeg, speedKt, source, detail);

  @override
  String toString() => label;
}

/// The last resort, and the motion every storm-relative view used before
/// #70: from the southwest at 12 m/s.
const assumedStormMotion = StormMotion(
  240,
  12 / _msPerKt,
  StormMotionSource.assumed,
);

/// Fastest storm motion believed, knots. The engine refuses much past this.
const maxStormKt = 100.0;

/// Mean motion of the tracked cells in one STI product.
///
/// [cells] are (heading toward, degrees true; speed, kt; tracked). Cells
/// with no movement solution yet — the product's `NEW` — have no motion and
/// are skipped. Averaged as vectors: a storm heading 350° and one heading
/// 10° average to north, not south. Null when nothing is tracked.
StormMotion? meanTrackedMotion(
  Iterable<({double headingDeg, double speedKt, bool tracked})> cells,
) {
  var u = 0.0, v = 0.0;
  var n = 0;
  for (final c in cells) {
    if (!c.tracked || !c.speedKt.isFinite || !c.headingDeg.isFinite) continue;
    // Past this it is a tracking error, not a storm.
    if (c.speedKt < 0 || c.speedKt > maxStormKt) continue;
    final r = c.headingDeg * math.pi / 180;
    u += c.speedKt * math.sin(r);
    v += c.speedKt * math.cos(r);
    n++;
  }
  if (n == 0) return null;
  u /= n;
  v /= n;
  final toward = math.atan2(u, v) * 180 / math.pi;
  return StormMotion(
    (toward + 180) % 360,
    math.sqrt(u * u + v * v),
    StormMotionSource.stormTracks,
    detail: n == 1 ? '1 storm' : '$n storms',
  );
}

/// The motion to use, from what is available, best first: the user's own,
/// then NOAA's storm tracks, then the sounding, then [assumedStormMotion].
StormMotion pickStormMotion({
  StormMotion? user,
  StormMotion? tracks,
  StormMotion? sounding,
}) => user ?? tracks ?? sounding ?? assumedStormMotion;

/// A motion typed by the user: `240/25`, `240 25` or `240° at 25 kt`, the
/// direction it comes FROM and the speed in knots. Null when it does not
/// read as one.
StormMotion? parseUserStormMotion(String text) {
  final nums = RegExp(
    r'-?\d+(?:\.\d+)?',
  ).allMatches(text).map((m) => double.parse(m.group(0)!)).toList();
  if (nums.length != 2) return null;
  final (deg, kt) = (nums[0], nums[1]);
  if (deg < 0 || deg > 360 || kt < 0 || kt > maxStormKt) return null;
  return StormMotion(deg % 360, kt, StormMotionSource.user);
}
