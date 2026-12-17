/// Loading a loop's frames: a few at a time, in order, and without letting
/// one bad file take the rest down with it.
library;

import 'dart:math' as math;

/// Runs [load] on every key, at most [concurrency] at once, and returns the
/// ones that succeeded as `(key, value)` pairs in the order of [keys].
///
/// Two things this replaces, both found in the Dec 2026 quality pass:
///
/// - Level 2 and MRMS loops were fetched one file after another, so the first
///   picture waited on the sum of four to six multi-megabyte downloads (#68).
///   Two at a time roughly halves that without asking a phone connection to
///   carry six large transfers at once.
/// - Level 3 loops used `Future.wait`, so one file that NOAA had listed but
///   not finished writing failed the whole loop and blanked the pane (#69).
///   A frame that fails is now left out and the loop shows the rest.
///
/// Only when every key fails does this throw, with the last error, so a pane
/// with nothing to show still reports why.
Future<List<(String, T)>> loadInOrder<T>(
  List<String> keys,
  Future<T> Function(String key) load, {
  int concurrency = 2,
}) async {
  final results = List<(String, T)?>.filled(keys.length, null);
  Object? lastError;
  StackTrace? lastStack;
  // Newest last in [keys], so take them from the end: when the loop is cut
  // short by a slow connection, the frame people look at first is the one
  // already on its way.
  var next = keys.length - 1;

  Future<void> worker() async {
    while (next >= 0) {
      final i = next--;
      try {
        results[i] = (keys[i], await load(keys[i]));
      } catch (e, st) {
        lastError = e;
        lastStack = st;
      }
    }
  }

  await Future.wait([
    for (var w = 0; w < math.min(math.max(concurrency, 1), keys.length); w++)
      worker(),
  ]);
  final loaded = results.whereType<(String, T)>().toList();
  if (loaded.isEmpty && lastError != null) {
    Error.throwWithStackTrace(lastError!, lastStack!);
  }
  return loaded;
}

/// Runs [render] on each of [items], at most [concurrency] at once, and
/// returns the results in the order of [items].
///
/// For re-drawing the rest of a loop after a pan or zoom. That used to start
/// every frame at once, and nothing stopped them when the map moved again:
/// a settle on a twelve-frame loop kept every core busy drawing a view the
/// user had already left, and the next drag stuttered while it finished.
/// Now, once [stillWanted] says the view has moved on, no more are started
/// and the ones not reached come back null, as do any that [render] returned
/// null for.
Future<List<R?>> renderAFewAtATime<T, R>(
  List<T> items,
  Future<R?> Function(T item) render, {
  int concurrency = 2,
  required bool Function() stillWanted,
}) async {
  final out = List<R?>.filled(items.length, null);
  var next = 0;

  Future<void> worker() async {
    while (next < items.length && stillWanted()) {
      final i = next++;
      out[i] = await render(items[i]);
    }
  }

  await Future.wait([
    for (var w = 0; w < math.min(math.max(concurrency, 1), items.length); w++)
      worker(),
  ]);
  return out;
}

/// Pixel box to render, in geographic coordinates.
typedef ViewBox = ({
  double n,
  double s,
  double e,
  double w,
  int width,
  int height,
});

/// Whether the part of the view with data in it (north/south/east/west)
/// shows anything that a finished redraw of [drawn] does not: ground outside
/// it, or more than a tenth more detail than it was drawn with, which
/// [wanted] (the redraw the view would ask for now) says.
bool viewNeedsRedraw({
  required ViewBox drawn,
  required ViewBox wanted,
  required double north,
  required double south,
  required double east,
  required double west,
}) {
  final covered = north <= drawn.n &&
      south >= drawn.s &&
      east <= drawn.e &&
      west >= drawn.w;
  final want = wanted.width / (wanted.e - wanted.w);
  final have = drawn.width / (drawn.e - drawn.w);
  return !covered || want > have * 1.1;
}
