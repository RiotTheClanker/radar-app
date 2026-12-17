import 'dart:ui' show FrameTiming;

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
}
