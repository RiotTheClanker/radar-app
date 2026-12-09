/// Whether the basemap is loading at all.
library;

import 'package:flutter/foundation.dart';

/// Counts basemap tile failures since the last tile that loaded.
///
/// One failed tile is ordinary (a server hiccup, a tile off the edge of the
/// world). A run of them with none succeeding means the tile server cannot be
/// reached, and the map is a black rectangle that looks like the app is
/// broken rather than offline. [failing] says which, so the pane can say so.
class TileHealth extends ChangeNotifier {
  TileHealth({this.threshold = 6});

  /// Failures in a row before the map counts as not loading. Under a pane's
  /// worth of tiles, so a fully offline map is called out on its first
  /// screen, and above the odd failure at the edge of a view.
  final int threshold;

  int _failures = 0;
  String? _source;

  bool get failing => _failures >= threshold;

  /// Whether anything has failed since the last success. The pane only looks
  /// for loaded tiles while this is true, so a healthy map costs nothing.
  bool get hasFailures => _failures > 0;

  void failed() {
    final was = failing;
    _failures++;
    if (failing != was) notifyListeners();
  }

  void loaded() {
    if (_failures == 0) return;
    final was = failing;
    _failures = 0;
    if (was) notifyListeners();
  }

  /// Start counting afresh when the basemap changes: the failures belonged to
  /// the old tile server.
  ///
  /// Silent, because it is called while the pane builds, and the pane is
  /// rebuilding anyway when the basemap changes.
  void watch(String source) {
    if (source == _source) return;
    _source = source;
    _failures = 0;
  }
}
