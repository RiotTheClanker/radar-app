/// Storm motion for storm-relative velocity (#70): where it comes from, how
/// several storms average, and what the engine is asked to render.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:radar_app/data/storm_motion.dart';

({double headingDeg, double speedKt, bool tracked}) cell(
  double heading,
  double kt, {
  bool tracked = true,
}) => (headingDeg: heading, speedKt: kt, tracked: tracked);

void main() {
  group('meanTrackedMotion', () {
    test('nothing tracked is no answer, not a zero motion', () {
      expect(meanTrackedMotion([]), isNull);
      // NEW cells have no motion solution yet.
      expect(meanTrackedMotion([cell(0, 0, tracked: false)]), isNull);
    });

    test('one storm heading northeast comes from the southwest', () {
      final m = meanTrackedMotion([cell(45, 30)])!;
      expect(m.fromDeg, closeTo(225, 1e-6));
      expect(m.speedKt, closeTo(30, 1e-6));
      expect(m.source, StormMotionSource.stormTracks);
      expect(m.detail, '1 storm');
    });

    test('headings average as vectors across north', () {
      // 350 and 10 average to north, which a plain mean (180) gets backwards.
      final m = meanTrackedMotion([cell(350, 20), cell(10, 20)])!;
      final from = m.fromDeg;
      expect(from, closeTo(180, 1e-6));
      expect(m.speedKt, closeTo(20 * 0.98481, 1e-3));
      expect(m.detail, '2 storms');
    });

    test('untracked and implausible cells are left out', () {
      final m = meanTrackedMotion([
        cell(90, 20),
        cell(270, 50, tracked: false),
        cell(270, 400),
        cell(270, double.nan),
      ])!;
      expect(m.fromDeg, closeTo(270, 1e-6));
      expect(m.speedKt, closeTo(20, 1e-6));
      expect(m.detail, '1 storm');
    });
  });

  group('pickStormMotion', () {
    const user = StormMotion(200, 15, StormMotionSource.user);
    const tracks = StormMotion(250, 30, StormMotionSource.stormTracks);
    const sounding = StormMotion(260, 25, StormMotionSource.sounding);

    test('the user, then tracks, then the sounding, then assumed', () {
      expect(
        pickStormMotion(user: user, tracks: tracks, sounding: sounding),
        user,
      );
      expect(pickStormMotion(tracks: tracks, sounding: sounding), tracks);
      expect(pickStormMotion(sounding: sounding), sounding);
      expect(pickStormMotion(), assumedStormMotion);
    });

    test('the assumed motion is the old fixed one, and says it is assumed', () {
      expect(assumedStormMotion.fromDeg, 240);
      expect(assumedStormMotion.speedMs, closeTo(12, 1e-9));
      expect(assumedStormMotion.label, contains('assumed'));
    });
  });

  group('engineMoment', () {
    test('carries the motion as from degrees and m/s', () {
      const m = StormMotion(225, 30, StormMotionSource.stormTracks);
      expect(m.engineMoment, 'SRM@225/15.4');
    });

    test('rounds noise away and wraps north', () {
      const a = StormMotion(359.7, 20.01, StormMotionSource.sounding);
      const b = StormMotion(0.2, 20.02, StormMotionSource.sounding);
      expect(a.engineMoment, 'SRM@0/10.3');
      expect(b.engineMoment, a.engineMoment);
    });
  });

  group('label', () {
    test('names the source', () {
      expect(
        const StormMotion(
          240,
          25,
          StormMotionSource.stormTracks,
          detail: '6 storms',
        ).label,
        'Storm motion from 240° at 25 kt (NOAA storm tracks, 6 storms)',
      );
      expect(
        const StormMotion(
          255,
          31.4,
          StormMotionSource.sounding,
          detail: 'OUN 12Z',
        ).label,
        'Storm motion from 255° at 31 kt (sounding estimate, OUN 12Z)',
      );
      expect(
        const StormMotion(200, 15, StormMotionSource.user).label,
        'Storm motion from 200° at 15 kt (set by you)',
      );
    });
  });

  group('parseUserStormMotion', () {
    test('reads the usual ways of writing it', () {
      for (final t in ['240/25', '240 25', '240° at 25 kt', ' 240 / 25.5 ']) {
        final m = parseUserStormMotion(t);
        expect(m, isNotNull, reason: t);
        expect(m!.fromDeg, 240, reason: t);
        expect(m.source, StormMotionSource.user);
      }
      expect(parseUserStormMotion('360/10')!.fromDeg, 0);
    });

    test('refuses what is not a motion', () {
      for (final t in [
        '',
        '240',
        'fast',
        '240/25/3',
        '400/20',
        '240/-5',
        '240/150',
      ]) {
        expect(parseUserStormMotion(t), isNull, reason: t);
      }
    });
  });
}
