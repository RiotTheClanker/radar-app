import 'dart:ui' show FrameTiming;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:radar_app/state/perf_log.dart';

FrameTiming _frame({required int buildMs, required int rasterMs}) {
  const us = 1000;
  final buildEnd = buildMs * us;
  final rasterEnd = buildEnd + rasterMs * us;
  return FrameTiming(
    vsyncStart: 0,
    buildStart: 0,
    buildFinish: buildEnd,
    rasterStart: buildEnd,
    rasterFinish: rasterEnd,
    rasterFinishWallTime: rasterEnd,
  );
}

void main() {
  test('off unless asked for', () {
    expect(perfLogOn, isFalse);
  });

  test('sums up build and raster times and counts the slow frames', () {
    final line = summariseFrames([
      _frame(buildMs: 2, rasterMs: 4),
      _frame(buildMs: 4, rasterMs: 20),
    ]);
    expect(
      line,
      'frames 2: build avg 3.0 max 4.0 ms, raster avg 12.0 max 20.0 ms, '
      '1 over 16 ms',
    );
  });

  test('an empty batch says so', () {
    expect(summariseFrames(const []), 'frames 0');
  });

  test('names the slow parts, worst first, and leaves out the quick ones', () {
    SectionTime t(List<double> ms) {
      final s = SectionTime();
      ms.forEach(s.add);
      return s;
    }

    final line = summariseSections({
      'sites paint': t([0.5, 1.0]),
      'alerts build': t([180, 10]),
      'lightning build': t([4]),
    });
    expect(
      line,
      'slow parts: alerts build max 180.0 ms (2x, 190.0 total), '
      'lightning build max 4.0 ms (1x, 4.0 total)',
    );
    expect(summariseSections({'sites paint': t([1])}), isEmpty);
  });

  testWidgets('a section times its build, layout and paint', (tester) async {
    perfSections.clear();
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: PerfSection('box', child: SizedBox(width: 10, height: 10)),
      ),
    );
    expect(
      perfSections.keys,
      containsAll(['box build', 'box layout', 'box paint']),
    );
    perfSections.clear();
  });

  test('wrapping is free when the readout is off', () {
    const child = SizedBox();
    expect(identical(perfWrap('x', child), child), isTrue);
  });
}
