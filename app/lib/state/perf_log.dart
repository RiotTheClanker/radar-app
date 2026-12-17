/// A plain-text speed readout for finding what makes the map slow, on a
/// real machine, in a release build.
///
/// Off unless the app is started with `RADAR_PERF=1` in its environment (on
/// Linux: `RADAR_PERF=1 radar-app` in a terminal). Then, every two seconds
/// that frames were drawn, it prints how long they took to build (Dart: the
/// widgets and layers) and to raster (the GPU thread: painting them), and how
/// many missed a 60 Hz frame; and after each pan or zoom settles, how long
/// the radar took to redraw. Which of those is large says where the lag is.
library;

import 'dart:io' show Platform;

import 'package:flutter/scheduler.dart';

final bool perfLogOn = _envOn();

bool _envOn() {
  try {
    return Platform.environment['RADAR_PERF'] == '1';
  } catch (_) {
    return false;
  }
}

/// Start the frame readout, if switched on.
void startPerfLog() {
  if (!perfLogOn) return;
  final pending = <FrameTiming>[];
  var last = DateTime.now();
  SchedulerBinding.instance.addTimingsCallback((timings) {
    pending.addAll(timings);
    final now = DateTime.now();
    if (now.difference(last) < const Duration(seconds: 2)) return;
    last = now;
    // ignore: avoid_print
    print(summariseFrames(pending));
    pending.clear();
  });
}

/// One line about a batch of frames, e.g.
/// `frames 118: build avg 3.1 max 9.8 ms, raster avg 6.0 max 21.4 ms, 4 over 16 ms`.
String summariseFrames(List<FrameTiming> frames) {
  if (frames.isEmpty) return 'frames 0';
  double ms(Duration d) => d.inMicroseconds / 1000;
  final build = [for (final f in frames) ms(f.buildDuration)];
  final raster = [for (final f in frames) ms(f.rasterDuration)];
  final total = [for (final f in frames) ms(f.totalSpan)];
  double avg(List<double> v) => v.reduce((a, b) => a + b) / v.length;
  double most(List<double> v) => v.reduce((a, b) => a > b ? a : b);
  final slow = total.where((t) => t > 16.7).length;
  String f1(double v) => v.toStringAsFixed(1);
  return 'frames ${frames.length}: '
      'build avg ${f1(avg(build))} max ${f1(most(build))} ms, '
      'raster avg ${f1(avg(raster))} max ${f1(most(raster))} ms, '
      '$slow over 16 ms';
}

/// Print a line about a radar redraw, if switched on.
void perfNote(String line) {
  // ignore: avoid_print
  if (perfLogOn) print(line);
}
