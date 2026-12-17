/// A plain-text speed readout for finding what makes the map slow, on a
/// real machine, in a release build.
///
/// Off unless the app is started with `RADAR_PERF=1` in its environment (on
/// Linux: `RADAR_PERF=1 radar-app` in a terminal). Then, every two seconds
/// that frames were drawn, it prints how long they took to build (Dart: the
/// widgets and layers) and to raster (the GPU thread: painting them), and how
/// many missed a 60 Hz frame; and after each pan or zoom settles, how long
/// the radar took to redraw. Which of those is large says where the lag is.
///
/// It also names the parts of the map that were slow ([PerfSection]: the
/// alert shapes, the lightning, the site dots...) and how long the UI thread
/// was ever stuck without drawing, which catches work done between frames.
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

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
  // A timer that should fire every 50 ms; when it fires late, the UI thread
  // was busy for that long, in a frame or between frames.
  final tick = Stopwatch()..start();
  Timer.periodic(const Duration(milliseconds: 50), (_) {
    final gap = tick.elapsedMicroseconds / 1000 - 50;
    tick.reset();
    if (gap > _worstStall) _worstStall = gap;
  });
  SchedulerBinding.instance.addTimingsCallback((timings) {
    pending.addAll(timings);
    final now = DateTime.now();
    if (now.difference(last) < const Duration(seconds: 2)) return;
    last = now;
    // ignore: avoid_print
    print(summariseFrames(pending));
    final parts = summariseSections(_sections);
    // ignore: avoid_print
    if (parts.isNotEmpty) print(parts);
    if (_worstStall > 50) {
      // ignore: avoid_print
      print('UI thread stuck up to ${_worstStall.toStringAsFixed(0)} ms');
    }
    pending.clear();
    _sections.clear();
    _worstStall = 0;
  });
}

double _worstStall = 0;

/// Time spent in one part of the screen since the last readout.
class SectionTime {
  int count = 0;
  double totalMs = 0;
  double maxMs = 0;

  void add(double ms) {
    count++;
    totalMs += ms;
    if (ms > maxMs) maxMs = ms;
  }
}

final Map<String, SectionTime> _sections = {};

/// What has been timed since the last readout, for tests.
@visibleForTesting
Map<String, SectionTime> get perfSections => _sections;

/// Record [micros] spent on [label], e.g. `alerts build`.
void perfSection(String label, int micros) =>
    (_sections[label] ??= SectionTime()).add(micros / 1000);

/// One line naming the parts that took 2 ms or more at their worst, slowest
/// first, e.g. `slow parts: alerts build max 180.0 ms (3x, 190.0 total)`.
/// Empty when nothing was slow.
String summariseSections(Map<String, SectionTime> sections) {
  final slow = sections.entries.where((e) => e.value.maxMs >= 2).toList()
    ..sort((a, b) => b.value.maxMs.compareTo(a.value.maxMs));
  if (slow.isEmpty) return '';
  String f1(double v) => v.toStringAsFixed(1);
  return 'slow parts: ${[
    for (final e in slow.take(8))
      '${e.key} max ${f1(e.value.maxMs)} ms '
          '(${e.value.count}x, ${f1(e.value.totalMs)} total)',
  ].join(', ')}';
}

/// [child], timed under [label] when the readout is on, and as it is when
/// not.
Widget perfWrap(String label, Widget child) =>
    perfLogOn ? PerfSection(label, child: child) : child;

/// Times the building, layout and painting of [child] under [label].
///
/// Building is counted when this section is rebuilt from above (the pane
/// rebuilding), which is when a whole layer is redone; layout and paint
/// every time they run.
class PerfSection extends StatelessWidget {
  const PerfSection(this.label, {super.key, required this.child});

  final String label;
  final Widget child;

  @override
  StatelessElement createElement() => _PerfElement(this);

  @override
  Widget build(BuildContext context) => _PerfBox(label: label, child: child);
}

class _PerfElement extends StatelessElement {
  _PerfElement(PerfSection super.widget);

  @override
  void performRebuild() {
    final sw = Stopwatch()..start();
    super.performRebuild();
    perfSection('${(widget as PerfSection).label} build',
        sw.elapsedMicroseconds);
  }
}

class _PerfBox extends SingleChildRenderObjectWidget {
  const _PerfBox({required this.label, super.child});

  final String label;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPerfBox(label);

  @override
  void updateRenderObject(BuildContext context, _RenderPerfBox r) =>
      r.label = label;
}

class _RenderPerfBox extends RenderProxyBox {
  _RenderPerfBox(this.label);

  String label;

  @override
  void performLayout() {
    final sw = Stopwatch()..start();
    super.performLayout();
    perfSection('$label layout', sw.elapsedMicroseconds);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final sw = Stopwatch()..start();
    super.paint(context, offset);
    perfSection('$label paint', sw.elapsedMicroseconds);
  }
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
