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
