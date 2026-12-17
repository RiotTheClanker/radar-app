/// Live location for chasing: the stream, its on/off and follow state, and
/// what to say when the fix goes away.
///
/// Workspace-wide, like [WorkspaceState]'s other shared things: the user is
/// in one place, so every pane draws the same marker, and one GPS stream
/// serves them all. The workspace widget does the camera half — moving the
/// focused pane — because only a widget can see a map.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';

import '../data/live_location.dart';
import '../data/locate.dart';

enum LiveStatus {
  /// Not tracking.
  off,

  /// Switched on, no fix yet. A cold GPS can take half a minute.
  waiting,

  /// Fixes are arriving.
  live,

  /// Was getting fixes and has stopped: a tunnel, a parking garage, location
  /// turned off. The marker stays at the last fix, greyed.
  lost,
}

class LiveTracker extends ChangeNotifier {
  /// [prepare], [positions] and [now] are for tests; the app uses the device.
  LiveTracker({
    Future<LocateFailure?> Function()? prepare,
    Stream<LiveFix> Function()? positions,
    DateTime Function()? now,
    Duration staleAfter = const Duration(seconds: 30),
  })  : _prepare = prepare ?? prepareLiveLocation,
        _positions = positions ?? livePositions,
        _now = now ?? DateTime.now,
        track = LiveTrack(staleAfter: staleAfter);

  final Future<LocateFailure?> Function() _prepare;
  final Stream<LiveFix> Function() _positions;
  final DateTime Function() _now;

  /// The fixes so far, and the heading to draw.
  final LiveTrack track;

  /// Called for every fix, after [track] has it. The workspace moves the map
  /// from here when [following].
  void Function(LiveFix fix)? onFix;

  /// Something the user should be told, as it happens: the fix was lost, or
  /// location was switched off under us.
  void Function(String message)? onMessage;

  bool _on = false;
  bool _following = false;
  bool _paused = false;
  bool _starting = false;
  bool _streamFailed = false;

  /// Whether the user has been told the fix was lost, so the next fix can
  /// say it is back — and only then. Coming back to the app with an old fix
  /// on the map is not news.
  bool _toldLost = false;
  bool _disposed = false;
  StreamSubscription<LiveFix>? _sub;
  Timer? _staleTimer;
  Timer? _waitTimer;

  /// How long to wait for a first fix before saying it is taking a while. A
  /// cold receiver indoors can take minutes; silence that long reads as a
  /// button that did nothing.
  static const firstFixPatience = Duration(seconds: 45);

  /// Whether live location is switched on, fix or not.
  bool get on => _on;

  /// Whether the map should keep the user in view. Only ever true while [on].
  bool get following => _on && _following;

  LiveStatus get status {
    if (!_on) return LiveStatus.off;
    if (track.fix == null) return _streamFailed ? LiveStatus.lost : LiveStatus.waiting;
    if (_streamFailed || track.isStale(_now())) return LiveStatus.lost;
    return LiveStatus.live;
  }

  /// Switch live location on, asking for permission if need be. Returns why
  /// not, or null once the stream is open.
  ///
  /// [follow] starts with the map following, which is what pressing the
  /// button while driving wants.
  Future<LocateFailure?> start({bool follow = true}) async {
    if (_on || _starting) {
      if (follow) setFollowing(true);
      return null;
    }
    _starting = true;
    final failure = await _prepare().whenComplete(() {
      _starting = false;
    });
    if (_disposed) return null;
    if (failure != null) return failure;
    _on = true;
    _following = follow;
    _streamFailed = false;
    track.clear();
    if (!_paused) _subscribe();
    _ping();
    return null;
  }

  /// Switch live location off. The arrow goes with it; the plain
  /// you-are-here marker stays at the last fix, as it does after the
  /// my-location button, since that is still the last place you were seen.
  void stop() {
    if (!_on) return;
    _on = false;
    _following = false;
    _toldLost = false;
    _unsubscribe();
    track.clear();
    _ping();
  }

  void setFollowing(bool v) {
    if (!_on || _following == v) return;
    _following = v;
    _ping();
  }

  /// The app was hidden. The stream closes with it — this is foreground
  /// location, and GPS left running behind a dark screen is the battery a
  /// chaser needs for the drive home.
  void pause() {
    if (_paused) return;
    _paused = true;
    _unsubscribe();
  }

  /// The app is back. Tracking that was on picks up again, still following
  /// if it was. The old fix is kept until a new one lands, drawn as lost if
  /// it has gone stale meanwhile.
  void resume() {
    if (!_paused) return;
    _paused = false;
    if (_on && !_disposed) {
      _streamFailed = false;
      _subscribe();
      _ping();
    }
  }

  void _subscribe() {
    _sub?.cancel();
    _sub = _positions().listen(
      _onFix,
      onError: _onError,
      onDone: _onDone,
      cancelOnError: false,
    );
    _waitTimer?.cancel();
    _waitTimer = track.fix != null
        ? null
        : Timer(firstFixPatience, () {
            if (_on && !_disposed && track.fix == null) {
              onMessage?.call('Still waiting for a GPS fix. A clear view of '
                  'the sky helps.');
            }
          });
  }

  void _unsubscribe() {
    _sub?.cancel();
    _sub = null;
    _staleTimer?.cancel();
    _staleTimer = null;
    _waitTimer?.cancel();
    _waitTimer = null;
  }

  void _onFix(LiveFix fix) {
    if (!_on || _disposed) return;
    _streamFailed = false;
    _waitTimer?.cancel();
    _waitTimer = null;
    track.add(fix, receivedAt: _now());
    _armStaleTimer();
    if (_toldLost) {
      _toldLost = false;
      onMessage?.call('GPS is back.');
    }
    onFix?.call(fix);
    _ping();
  }

  void _onError(Object e) {
    if (!_on || _disposed) return;
    if (e is PermissionDeniedException) {
      onMessage?.call('Location permission was taken away. Live location is off.');
      stop();
      return;
    }
    if (track.fix == null) {
      // Failed before a single fix: a desktop with a location service but
      // no receiver behind it, usually. Staying "on" would be a marker that
      // never comes, so say so and switch off — and do not fall back to an
      // IP lookup in a loop, which would look like tracking and is not.
      onMessage?.call(e is LocationServiceDisabledException
          ? 'Location is turned off for this device.'
          : 'This device is not giving a GPS fix, so live location is off.');
      stop();
      return;
    }
    final before = status;
    _streamFailed = true;
    if (before != LiveStatus.lost) {
      _toldLost = true;
      onMessage?.call(e is LocationServiceDisabledException
          ? 'Location is turned off for this device. Showing your last position.'
          : 'Lost the GPS fix. Showing your last position.');
    }
    _ping();
  }

  void _onDone() {
    if (!_on || _disposed || _paused) return;
    _sub = null;
    _onError(StateError('position stream ended'));
  }

  /// No fix arriving is silent by nature, so a timer is what notices: it
  /// fires once the newest fix goes stale, and the marker greys.
  void _armStaleTimer() {
    _staleTimer?.cancel();
    _staleTimer = Timer(track.staleAfter + const Duration(milliseconds: 50), () {
      if (_on && !_disposed && status == LiveStatus.lost) {
        _toldLost = true;
        onMessage?.call('No GPS fix for ${track.staleAfter.inSeconds} s. '
            'Showing your last position.');
        _ping();
      }
    });
  }

  void _ping() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _unsubscribe();
    super.dispose();
  }
}
