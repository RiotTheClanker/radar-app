/// One radar view: a map, a product, and the overlays that go on it.
///
/// This is everything that used to be `_RadarScreenState` minus the chrome.
/// The split is what makes multiple panes possible at all: a pane owns its
/// site, product, tilt and decoded frames, while the things that are true of
/// the whole workspace — alerts, lightning, the animation clock, the replay
/// time — live in [WorkspaceState] and are read from there.
///
/// The workspace drives a pane through its [RadarPaneState], reached with a
/// [GlobalKey]. That is a blunter instrument than a callback interface, but
/// the toolbar genuinely does need to reach into whichever pane has focus and
/// change its product, and routing every one of those through the parent's
/// [State] would be the same coupling with more indirection.
library;

import 'dart:async';
import 'dart:io' show File;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';

import '../data/addons.dart';
import '../data/alerts_fetcher.dart';
import '../data/geojson.dart';
import '../data/hydrometeor.dart';
import '../data/identity.dart';
import '../data/lightning.dart';
import '../data/live_location.dart';
import '../data/nexrad_sites.g.dart';
import '../data/radar_source.dart';
import '../data/storm_motion.dart';
import '../data/surface_obs.dart';
import '../src/rust/api/radar.dart';
import 'addon_ui.dart';
import 'alert_sheets.dart';
import 'color_key.dart';
import 'geo.dart';
import 'hydro_legend.dart';
import '../state/live_tracker.dart';
import '../state/pane_controller.dart';
import '../state/perf_log.dart';
import '../state/tile_health.dart';
import 'pane_models.dart';
import 'volume3d_screen.dart';
import 'workspace_state.dart';
import 'wx_theme.dart';


class RadarPane extends StatefulWidget {
  const RadarPane({
    super.key,
    required this.paneId,
    required this.shared,
    required this.initialSite,
    required this.initialProduct,
    this.initialTilt = 0,
    required this.focused,
    required this.onFocus,
    required this.onChanged,
    required this.onCameraMoved,
    required this.onSitePicked,
    required this.onIsolateToggled,
    required this.showHeader,
    required this.autoLoad,
    this.initialCenter,
    this.initialZoom,
    this.onUserPanned,
  });

  /// Stable index within the workspace, used to key this pane's contribution
  /// to the shared animation clock.
  final int paneId;
  final WorkspaceState shared;
  final NexradSite initialSite;
  final RadarProduct initialProduct;

  /// The cut a pane opens on. Panes added by growing the layout inherit the
  /// group's, so they arrive matching rather than at 0.5 while the rest are
  /// somewhere else.
  final int initialTilt;

  /// Whether the toolbar's actions currently land here.
  final bool focused;
  final VoidCallback onFocus;

  /// Something the toolbar displays changed — product, tilt, site, frame
  /// time, load state.
  final VoidCallback onChanged;

  /// A user gesture moved this pane's map. The workspace decides whether to
  /// pass that on to the others.
  final void Function(int paneId, LatLng center, double zoom) onCameraMoved;

  /// A radar site marker on this pane's map was tapped. Routed up rather
  /// than applied here so it goes through the same site linking as the
  /// toolbar's picker — tapping a site on the map is the same request as
  /// choosing it from the list, and should reach the same panes.
  final void Function(NexradSite) onSitePicked;

  /// The pane's link button was pressed. Routed up because rejoining the
  /// group means adopting the group's site, tilt and view, and only the
  /// workspace knows what the rest of the group is doing.
  final VoidCallback onIsolateToggled;

  /// Panes label themselves once there is more than one of them; with a
  /// single pane the toolbar already says all of this.
  final bool showHeader;

  /// Whether this pane may fetch yet. Held false until the workspace has
  /// finished working out where we are, so a cold start does not fetch the
  /// fallback site's data and then immediately throw it away — which for a
  /// Level 2 product is a wasted 10 MB per pane.
  final bool autoLoad;

  /// Where a newly built pane opens. Panes added by growing the layout are
  /// born looking at what the others are looking at, rather than jumping
  /// there a frame later.
  final LatLng? initialCenter;
  final double? initialZoom;

  /// The user dragged this pane's map somewhere — a pan, not a zoom. The
  /// workspace uses it to stop live location following: once someone has
  /// moved the map to look at something, snapping it back on the next fix
  /// would be the map fighting them.
  final void Function(int paneId)? onUserPanned;

  @override
  State<RadarPane> createState() => RadarPaneState();
}

/// Whether a map move from [source] that took the centre from [from] to [to]
/// is the user panning away.
///
/// Drags, flings and arrow keys pan. Zooming does not count, even though a
/// pinch or a scroll-wheel zoom can shift the centre a little around the
/// fingers or the cursor: zooming in on the storm while following is the
/// normal thing to do, and should not end the follow. The next fix puts the
/// centre back at the new zoom.
bool breaksFollow(MapEventSource source, LatLng from, LatLng to) {
  final pans = switch (source) {
    MapEventSource.dragStart ||
    MapEventSource.onDrag ||
    MapEventSource.flingAnimationController ||
    MapEventSource.keyboard =>
      true,
    _ => false,
  };
  if (!pans) return false;
  const eps = 1e-9;
  return (from.latitude - to.latitude).abs() > eps ||
      (from.longitude - to.longitude).abs() > eps;
}

/// Draws one pane. Everything it draws lives in [PaneController]; this class
/// owns only the things that need a `BuildContext` or the map camera — the
/// map itself, the pane's measured size, the chrome, the sheets and the
/// marker caches.
///
/// The public methods below are the workspace's handle on a pane (it holds
/// `GlobalKey<RadarPaneState>`), and forward straight to the controller.
class RadarPaneState extends State<RadarPane> {
  /// Height of the per-pane label strip.
  static const _headerH = 22.0;

  /// Ceiling on lightning glyphs drawn at once, per pane.
  static const _maxStrikeMarkers = 1500;

  /// Below this the key stops being a legend and starts being the view: in a
  /// 2x2 on a phone each pane is about 180x310, and a full-height key eats a
  /// third of the width it is supposed to be explaining. Short panes are the
  /// harder case — a landscape phone gives each pane ~155px, less than the
  /// key's natural height, so it overflowed its own pane.
  static const _keyMinPaneWidth = 210.0;
  static const _keyMinPaneHeight = 200.0;

  /// Chrome the key has to share the pane with: label strip, the key's own
  /// padding and unit caption, and a margin so it does not touch the edges.
  static const _keyChrome = 76.0;

  late final PaneController _c = PaneController(
    paneId: widget.paneId,
    shared: widget.shared,
    site: widget.initialSite,
    product: widget.initialProduct,
    tilt: widget.initialTilt,
  );

  final _mapController = MapController();
  bool _mapReady = false;

  final LayerHitNotifier<WeatherAlert> _alertHit = ValueNotifier(null);

  /// The radar site dots. Two hundred-odd markers that only change when the
  /// selected site does, so they are built once rather than on every rebuild
  /// — and shared state notifies often enough for that to matter.
  List<Marker>? _siteMarkers;
  String? _siteMarkersFor;

  /// Ceiling on GeoJSON point markers drawn per pane, after culling to the
  /// view. Somebody's overlay can be a hundred thousand points; the map is
  /// not the place to find that out.
  static const _maxOverlayPoints = 1500;

  Timer? _viewDebounce;

  /// The pane's own size, in logical pixels. Viewport re-rendering used to
  /// read this off [MediaQuery], which was the same thing while the map was
  /// the whole window. In a 2x2 it is four times too many pixels.
  Size _paneSize = Size.zero;

  @override
  void initState() {
    super.initState();
    _c
      ..viewport = _readViewport
      ..onMoveMap = _moveCamera
      // Read through `widget` each time rather than captured once, so the
      // callback stays correct across a parent rebuild.
      ..onChanged = (() => widget.onChanged())
      ..addListener(_onPane);
    widget.shared.addListener(_onShared);
    // Deferred: [PaneController.loadFrames] notifies before its first await,
    // and rebuilding while the State is still being constructed is an error.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.autoLoad) unawaited(_c.loadFrames());
    });
  }

  @override
  void didUpdateWidget(RadarPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The workspace has settled on a site; this is the first honest load.
    if (widget.autoLoad &&
        !oldWidget.autoLoad &&
        _c.frameCountLoaded == 0 &&
        !_c.loading) {
      unawaited(_c.loadFrames());
    }
  }

  /// Whether the basemap is reaching its tile server.
  final _tiles = TileHealth();

  @override
  void dispose() {
    _tiles.dispose();
    widget.shared.removeListener(_onShared);
    _c.removeListener(_onPane);
    // Also cancels the pane's own ticker and drops it from the shared clock.
    _c.dispose();
    _viewDebounce?.cancel();
    _alertHit.dispose();
    _mapController.dispose();
    super.dispose();
  }

  /// Shared state moved. Alerts, lightning, the clock and the basemap all
  /// just repaint; anything needing a refetch is reloaded by the workspace,
  /// which is the only side that knows a reload is warranted.
  /// Whether the shared CAPE layer was on and rendered last time round, so a
  /// toggle or a fresh model run can be told from any other shared change.
  bool _capeWanted = false;
  Object? _capeSource;

  void _onShared() {
    if (!mounted) return;
    // The overlay is rendered per pane from shared bytes, so this pane has to
    // notice both the switch and a new run arriving. Compared rather than
    // re-rendered every notify: the workspace pings on alert polls, lightning
    // strikes and every animation tick, and re-rendering a 3 km field on each
    // of those would be constant work for an unchanged picture.
    final wanted = widget.shared.showCape;
    final source = widget.shared.cape;
    if (wanted != _capeWanted || !identical(source, _capeSource)) {
      _capeWanted = wanted;
      _capeSource = source;
      unawaited(_c.renderCape());
    }
    setState(() {});
  }

  /// This pane's own state moved.
  void _onPane() {
    if (mounted) setState(() {});
  }

  /// What the controller can see of the map. Null until the map is attached
  /// and the pane has been measured, which is the controller's cue to skip
  /// viewport work rather than guess at a size.
  /// An unmeasured pane still reports. [PaneController] reads `zoom` off this
  /// for the site-change recentre and the mosaic hand-over, neither of which
  /// cares how wide the pane is, and `_viewBox` already refuses to render at
  /// a `pixelWidth` of zero, so a width guard here would be both redundant
  /// and reaching into decisions it has no part in.
  ///
  /// Nothing is broken today — `_mapReady` is set in `onMapReady`, which
  /// cannot fire before the `LayoutBuilder` has set `_paneSize` — so this is
  /// a trap removed rather than a bug fixed.
  PaneViewport? _readViewport() {
    if (!mounted || !_mapReady) return null;
    try {
      final cam = _mapController.camera;
      final vis = cam.visibleBounds;
      return PaneViewport(
        north: vis.north,
        south: vis.south,
        east: vis.east,
        west: vis.west,
        zoom: cam.zoom,
        pixelWidth: _paneSize.width * MediaQuery.of(context).devicePixelRatio,
      );
    } catch (_) {
      return null;
    }
  }

  void _moveCamera(LatLng center, double zoom) {
    if (_mapReady) _mapController.move(center, zoom);
  }

  // ------------------------------------------------- the pane's handle ----
  // The workspace drives panes through these; they are the controller's API
  // with the camera-shaped parts kept here, where the camera is.

  PaneController get controller => _c;
  WorkspaceState get shared => widget.shared;
  MapController get mapController => _mapController;

  NexradSite get site => _c.site;
  RadarProduct get product => _c.product;
  int get tilt => _c.tilt;
  bool get loading => _c.loading;
  String? get error => _c.error;
  bool get isolated => _c.isolated;
  bool get cursorOn => _c.cursorOn;
  bool get tracksOn => _c.tracksOn;
  bool get measuringOn => _c.measuringOn;
  int get frameCountLoaded => _c.frameCountLoaded;
  int get loopLength => _c.loopLength;
  int get frameIndex => _c.frameIndex;
  bool get playing => _c.playing;
  int get frameCount => _c.frameCount;
  DateTime? get frameTime => _c.frameTime;
  Duration? get dataAge => _c.dataAge;
  bool get isStale => _c.isStale;
  double? get elevationDeg => _c.elevationDeg;

  void togglePlay() => _c.togglePlay();
  void step(int delta) => _c.step(delta);
  void setFrameCount(int n) => _c.setFrameCount(n);
  void setProduct(RadarProduct p) => _c.setProduct(p);
  void setTilt(int t) => _c.setTilt(t);
  void selectSite(NexradSite s, {bool moveMap = false}) =>
      _c.selectSite(s, moveMap: moveMap);
  void toggleCursor() => _c.toggleCursor();
  void toggleTracks() => _c.toggleTracks();
  void rebindSite(NexradSite s) => _c.rebindSite(s);
  void syncTo({NexradSite? site, int? tilt}) =>
      _c.syncTo(site: site, tilt: tilt);
  void toggleIsolate() => _c.toggleIsolate();
  void toggleMeasure() => _c.toggleMeasure();
  Future<void> loadFrames() => _c.loadFrames();
  Future<void> refreshForNewData() => _c.refreshForNewData();
  String? saveFrameSnapshot() => _c.saveFrameSnapshot();

  /// Where this pane is looking, or null before the map is attached.
  ({LatLng center, double zoom})? get cameraOrNull {
    if (!_mapReady) return null;
    final c = _mapController.camera;
    return (center: c.center, zoom: c.zoom);
  }

  /// Move this pane's camera without echoing the move back to the workspace.
  /// Used for view linking; guarded so a pane that is already there does not
  /// start a ping-pong of moves between panes.
  ///
  /// A locked pane ignores this. [force] is for the explicit "take me there"
  /// commands aimed at this pane in particular — a button the user just
  /// pressed has to do something, even when the pane is locked.
  void applyCamera(LatLng center, double zoom, {bool force = false}) {
    if (!mounted || !_mapReady) return;
    if (_c.isolated && !force) return;
    final cam = _mapController.camera;
    const eps = 1e-7;
    if ((cam.center.latitude - center.latitude).abs() < eps &&
        (cam.center.longitude - center.longitude).abs() < eps &&
        (cam.zoom - zoom).abs() < eps) {
      return;
    }
    _mapController.move(center, zoom);
  }

  void frameBounds(LatLngBounds bounds, {bool force = false}) {
    if (!_mapReady) return;
    if (_c.isolated && !force) return;
    _mapController.fitCamera(
      CameraFit.bounds(bounds: bounds, padding: const EdgeInsets.all(48)),
    );
  }

  /// Open the 3D volume view on the Level 2 volume for this site, at the
  /// moment currently being shown. The controller fetches; navigating is the
  /// widget's half of the job.
  Future<void> open3D() async {
    final bytes = await _c.prepareVolume();
    if (bytes == null || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Volume3DScreen(
          volumeBytes: bytes,
          siteId: _c.site.icao,
          basemapUrl: widget.shared.basemap.url,
          // The motion on screen if this pane is storm-relative, so the 3D
          // field matches the map; otherwise worked out the same way.
          resolveStormMotion: () async =>
              _c.stormMotion ?? await _c.resolveStormMotion(),
        ),
      ),
    );
  }

  /// A tap with the cursor active either releases the pin (when it landed on
  /// the pin itself) or re-aims. The 24 px hit test needs the camera, which
  /// is why it lives here rather than in the controller.
  void _onCursorTap(LatLng p) {
    final existing = _c.cursorPos;
    if (_c.cursorPinned && existing != null && _mapReady) {
      final cam = _mapController.camera;
      final d =
          (cam.latLngToScreenOffset(existing) - cam.latLngToScreenOffset(p))
              .distance;
      if (d < 24) {
        _c.unpinCursor();
        return;
      }
    }
    _c.aimCursor(p, fromTap: true);
  }

  /// Zoomed out past a single radar's useful range, hand over to the
  /// national mosaic.
  ///
  /// Labelled panes means there is more than one of them. Asking the
  /// workspace which layout it wants would be the wrong question: what
  /// matters is how many panes are actually on screen, which is what the
  /// label strip already tracks.
  void _maybeSwitchMosaic() => _c.maybeSwitchMosaic(multiPane: widget.showHeader);

  // ------------------------------------------------------ chrome sizing ----

  /// Whether there is room for a colour key in this pane at all. A pane too
  /// small for one is better off showing the weather.
  bool get _keyFits =>
      widget.shared.showKey &&
      (_paneSize == Size.zero ||
          (_paneSize.width >= _keyMinPaneWidth &&
              _paneSize.height >= _keyMinPaneHeight));

  /// The key shrinks to fit before it disappears, so a merely snug pane keeps
  /// its legend rather than losing it at a cliff edge.
  double get _keyBarHeight {
    if (_paneSize == Size.zero) return 168;
    final room = _paneSize.height - _headerH - _keyChrome;
    return room.clamp(70.0, 168.0);
  }

  static String _ageLabel(Duration age) =>
      age.inHours >= 1 ? '${age.inHours}h' : '${age.inMinutes}m';


  /// Colour for a strike by age: bright white-yellow when fresh, fading to
  /// dim orange over twenty minutes.
  Color _strikeColor(Strike s) {
    final ageMin = DateTime.now().toUtc().difference(s.time).inSeconds / 60.0;
    final t = (ageMin / 20.0).clamp(0.0, 1.0);
    return Color.lerp(
      const Color(0xFFFFF59D),
      const Color(0x66E65100),
      t,
    )!;
  }

  /// Strikes drawn as bolts rather than dots — a circle on a radar map reads
  /// as a range ring or a storm cell, and lightning is the one layer whose
  /// shape everyone already knows.
  ///
  /// Culled to the visible bounds and capped: twenty minutes of an active
  /// squall line is thousands of strikes, and a marker apiece across four
  /// panes is the most expensive thing on screen.
  List<Marker> _strikeMarkers(WorkspaceState shared) {
    if (!_mapReady) return const [];
    final visible = _mapController.camera.visibleBounds;
    final out = <Marker>[];
    // Newest first, so the cap drops the faintest rather than the freshest.
    for (var i = shared.strikes.length - 1; i >= 0; i--) {
      final s = shared.strikes[i];
      if (!visible.contains(s.pos)) continue;
      final fresh = DateTime.now().toUtc().difference(s.time).inMinutes < 2;
      out.add(
        Marker(
          point: s.pos,
          width: 14,
          height: 14,
          child: IgnorePointer(
            child: Icon(
              Icons.bolt,
              size: fresh ? 14 : 11,
              color: _strikeColor(s),
            ),
          ),
        ),
      );
      if (out.length >= _maxStrikeMarkers) break;
    }
    return out;
  }

  // ----------------------------------------------------------------- ui ----

  @override
  Widget build(BuildContext context) {
    final shared = widget.shared;
    final frame = _c.displayFrame;

    return LayoutBuilder(builder: (context, constraints) {
      // Recording the pane's size here is what lets viewport re-renders ask
      // for the right number of pixels. A changed size also invalidates the
      // current render, so kick off a fresh one.
      final size = Size(constraints.maxWidth, constraints.maxHeight);
      if (size != _paneSize) {
        final had = _paneSize;
        _paneSize = size;
        if (had != Size.zero) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(_c.renderViewport());
          });
        }
      }

      return RepaintBoundary(
        child: Listener(
        // Click to focus, deliberately not hover. Focus decides which pane
        // the toolbar acts on, and following the pointer meant that reaching
        // for a control retargeted it on the way: crossing a neighbouring
        // pane to get to the bar handed that pane the focus, so the setting
        // landed somewhere you were only passing over.
        onPointerDown: (_) {
          if (!widget.focused) widget.onFocus();
        },
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(
              color: widget.focused && widget.showHeader ? Wx.accent : Wx.line,
            ),
          ),
          child: Stack(
              children: [
                Positioned.fill(child: perfWrap('map', _map(shared, frame))),
                if (widget.showHeader)
                  Positioned(top: 0, left: 0, right: 0, child: _header(shared)),
                if (_c.loading)
                  Positioned(
                    // Under the label strip rather than through it.
                    top: widget.showHeader ? _headerH : 0,
                    left: 0,
                    right: 0,
                    child: const LinearProgressIndicator(minHeight: 2),
                  ),
                // Same edge, same toggle. A classified field gets a list of
                // classes rather than a colour scale: the scale would be
                // labelled with class ids, which are not a quantity and mean
                // nothing to read off. The colours are the NWS's own, not our
                // 3D classifier's, because this is their product on screen.
                if (_keyFits && (_c.product.short == 'HCA' || _c.keyScale != null))
                  Positioned(
                    right: 4,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          // CAPE reads left of the product's key, because the
                          // product's is the one this pane is chiefly about.
                          // It needs its own: J/kg on a reflectivity scale
                          // would be unreadable, and a key built from Dart
                          // constants is what invariant 7 forbids.
                          //
                          // Two keys need roughly twice the room, so on a
                          // pane that only just fits one this drops and the
                          // product keeps its scale.
                          if (shared.showCape &&
                              shared.capeScale != null &&
                              _paneSize.width > 320)
                            Padding(
                              padding: const EdgeInsets.only(right: 6),
                              child: ColorKey(
                                scale: shared.capeScale!,
                                barHeight: _keyBarHeight,
                              ),
                            ),
                          _c.product.short == 'HCA'
                              ? const HydroLegend(
                                  classes: nwsHydrometeorClasses)
                              : ColorKey(
                                  scale: _c.keyScale!,
                                  barHeight: _keyBarHeight,
                                  rangeFolded:
                                      _c.product.short.contains('VEL') ||
                                          _c.product.short.contains('SRM'),
                                ),
                        ],
                      ),
                    ),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: _readouts(),
                ),
                if (_c.stormMotion != null)
                  Positioned(
                    left: 4,
                    top: (widget.showHeader ? _headerH : 0) + 4,
                    child: _stormMotionChip(_c.stormMotion!),
                  ),
                Positioned(
                  left: 0,
                  right: 0,
                  top: (widget.showHeader ? _headerH : 0) +
                      (_c.stormMotion != null ? 36 : 8),
                  child: _tilesNote(shared),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }

  /// Which storm motion storm-relative velocity is subtracting, and from
  /// where. The picture depends on it entirely, so it is on the map rather
  /// than in a menu; a tap sets it by hand (#70).
  Widget _stormMotionChip(StormMotion m) {
    final assumed = m.source == StormMotionSource.assumed;
    return Semantics(
      button: true,
      label: '${m.label}. Change storm motion',
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => unawaited(_editStormMotion()),
          child: Container(
            constraints: BoxConstraints(
              minHeight: Wx.touch ? Wx.minTouch : 0,
              maxWidth: math.max(120, _paneSize.width - 60),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(
              color: Wx.bg1.withValues(alpha: 0.88),
              border: Border.all(color: assumed ? Wx.warn : Wx.line),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.navigation,
                  size: 12,
                  color: assumed ? Wx.warn : Wx.textDim,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    m.label,
                    style: Wx.labelDim,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _editStormMotion() async {
    final current = _c.stormMotion ?? assumedStormMotion;
    final text = TextEditingController(
      text: '${current.fromDeg.round() % 360}/${current.speedKt.round()}',
    );
    String? problem;
    // null: cancelled. A motion: use it. [_automatic]: go back to NOAA's.
    final chosen = await showDialog<Object>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) {
          void submit() {
            final m = parseUserStormMotion(text.text);
            if (m == null) {
              setDialog(() => problem =
                  'Type the direction it comes from and the speed in knots, '
                  'like 240/25');
              return;
            }
            Navigator.of(context).pop(m);
          }

          return AlertDialog(
            backgroundColor: Wx.bg1,
            shape: RoundedRectangleBorder(
              side: BorderSide(color: Wx.line),
              borderRadius: BorderRadius.zero,
            ),
            title: Text('Storm motion', style: Wx.label),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Storm-relative velocity subtracts this from the wind. '
                  'Normally it is the mean motion of the storms NOAA is '
                  'tracking, or the sounding\'s estimate when none are.',
                  style: Wx.labelDim,
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: text,
                  autofocus: true,
                  style: Wx.label,
                  decoration: InputDecoration(
                    labelText: 'From degrees / knots',
                    hintText: '240/25',
                    errorText: problem,
                    errorMaxLines: 3,
                  ),
                  onSubmitted: (_) => submit(),
                ),
              ],
            ),
            actions: [
              if (_c.userStormMotion != null)
                WxButton(
                  label: 'Automatic',
                  onTap: () => Navigator.of(context).pop(_automatic),
                ),
              WxButton(
                label: 'Cancel',
                onTap: () => Navigator.of(context).pop(),
              ),
              WxButton(label: 'Use', color: Wx.accent, onTap: submit),
            ],
          );
        },
      ),
    );
    text.dispose();
    if (!mounted || chosen == null) return;
    _c.setStormMotion(chosen is StormMotion ? chosen : null);
  }

  /// Said over the map when its tiles are not loading, which otherwise looks
  /// like an empty black pane and reads as the app being broken.
  Widget _tilesNote(WorkspaceState shared) {
    _tiles.watch(shared.basemap.url);
    return ListenableBuilder(
      listenable: _tiles,
      builder: (context, _) {
        if (!_tiles.failing) return const SizedBox.shrink();
        return IgnorePointer(
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: Wx.bg1.withValues(alpha: 0.9),
                border: Border.all(color: Wx.warn),
                borderRadius: BorderRadius.circular(3),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.cloud_off, size: 14, color: Wx.warn),
                  const SizedBox(width: 6),
                  Text(
                    "Map tiles aren't loading. Check your connection.",
                    style: Wx.label,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// The pane's own label: which radar, which product, what time. Without
  /// this a 2x2 is four anonymous maps.
  Widget _header(WorkspaceState shared) {
    final t = frameTime;
    final el = elevationDeg;
    final stale = isStale;

    return Container(
      height: _headerH,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: Wx.bg1.withValues(alpha: 0.88),
        border: Border(
          // Lit edge on the strip that carries this pane's own controls —
          // easier to pick out across a 2x2 than a hairline outline.
          top: BorderSide(
            color: widget.focused ? Wx.accent : Colors.transparent,
            width: 2,
          ),
        ),
      ),
      child: Row(
        children: [
          Text(
            _c.product.isMrms ? 'CONUS' : _c.site.icao,
            style: Wx.label.copyWith(
              fontWeight: FontWeight.w700,
              color: widget.focused ? Wx.accent : Wx.text,
            ),
          ),
          const SizedBox(width: 6),
          Text(_c.product.bareShort, style: Wx.labelDim),
          if (el != null) ...[
            const SizedBox(width: 5),
            Text('${el.toStringAsFixed(1)}°', style: Wx.labelDim),
          ],
          const Spacer(),
          if (stale)
            Tooltip(
              // Says whose fault it is. The app is showing everything it has
              // been given; the radar has not published since this scan.
              message: 'No new scan for '
                  '${_ageLabel(dataAge ?? Duration.zero)} — the radar or the '
                  'NOAA feed is behind, not the app',
              child: Padding(
                padding: EdgeInsets.only(right: 5),
                child: Icon(Icons.cloud_off, size: 12, color: Wx.danger),
              ),
            ),
          if (_c.error != null)
            Tooltip(
              message: _c.error!,
              child: Padding(
                padding: EdgeInsets.only(right: 5),
                child: Icon(Icons.error_outline, size: 12, color: Wx.warn),
              ),
            ),
          Text(
            t == null ? '—' : DateFormat('HH:mm').format(t.toLocal()),
            style: Wx.mono.copyWith(
              color: stale ? Wx.danger : Wx.textDim,
              fontWeight: stale ? FontWeight.w700 : FontWeight.w400,
            ),
          ),
          // Trailing edge, where a window's controls live. Lit when engaged
          // so a glance across the grid says which panes are out of the
          // group. Same link/link-off vocabulary as the workspace's Link
          // menu, because this is the per-pane half of the same idea.
          WxButton(
            icon: _c.isolated ? Icons.link_off : Icons.link,
            tooltip: _c.isolated
                ? 'Isolated — this pane ignores the others and does not move '
                    'them. Click to rejoin the linked panes.'
                : 'Isolate this pane from the linked panes',
            height: _headerH,
            dense: true,
            color: _c.isolated ? Wx.accent : Wx.textFaint,
            onTap: widget.onIsolateToggled,
          ),
        ],
      ),
    );
  }

  Widget _map(WorkspaceState shared, DisplayFrame? frame) {
    return FlutterMap(
      mapController: _mapController,
      options: MapOptions(
        initialCenter: widget.initialCenter ?? LatLng(_c.site.lat, _c.site.lon),
        initialZoom: widget.initialZoom ?? 7,
        minZoom: 3,
        maxZoom: 15,
        onMapReady: () => _mapReady = true,
        onTap: (tapPos, latlng) {
          if (_c.measuringOn) _c.addMeasurePoint(latlng);
          if (_c.cursorOn) _onCursorTap(latlng);
        },
        onPointerHover: (event, latlng) {
          if (_c.cursorOn) unawaited(_c.aimCursor(latlng));
        },
        onLongPress: (tapPos, latlng) => unawaited(_c.inspect(latlng)),
        // Pinch-zoom and drag, but no accidental two-finger rotation:
        // a twisted radar map is disorienting and hard to undo on touch.
        interactionOptions: const InteractionOptions(
          flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
        ),
        onMapEvent: (evt) {
          _maybeSwitchMosaic();
          if (evt is MapEventWithMove &&
              breaksFollow(
                evt.source,
                evt.oldCamera.center,
                evt.camera.center,
              )) {
            widget.onUserPanned?.call(widget.paneId);
          }
          // Only a real gesture propagates to the linked panes. Echoing a
          // move that arrived from another pane is how view linking turns
          // into an infinite loop between two maps. A locked pane says
          // nothing either — it is out of the group in both directions.
          if (!_c.isolated &&
              evt.source != MapEventSource.mapController &&
              evt.source != MapEventSource.fitCamera) {
            widget.onCameraMoved(
              widget.paneId,
              evt.camera.center,
              evt.camera.zoom,
            );
          }
          // While the map is still moving, keep the radar up with it once it
          // leaves the area already drawn.
          if (evt is MapEventWithMove) _c.redrawWhileMoving();
          _viewDebounce?.cancel();
          // Only the radar image depends on the viewport. Storm tracks are
          // positioned by azimuth and range from the site, so panning and
          // zooming cannot change where they are — and refetching on every
          // gesture would be network for nothing.
          // 150 ms: long enough that a drag in progress does not start a
          // redraw at every pause of the mouse, short enough not to read as
          // the radar lagging. Most short drags need no redraw at all.
          _viewDebounce = Timer(
            const Duration(milliseconds: 150),
            () {
              unawaited(_c.renderViewportIfMoved());
              if (widget.shared.showCape) unawaited(_c.renderCape());
              // Station plots are filtered to what this pane can see, and
              // nothing else here rebuilds on a gesture — renderViewport
              // notifies, but it returns early when there are no frames, so
              // panning an empty pane would leave the old set on screen.
              // Once per settled gesture, and only when the layer is on.
              if (mounted &&
                  (widget.shared.showObs || _addonLayersNeedCamera)) {
                setState(() {});
              }
            },
          );
        },
        backgroundColor: Wx.bg0,
      ),
      children: [
        perfWrap('basemap', TileLayer(
          urlTemplate: shared.basemap.url,
          userAgentPackageName: appId,
          errorTileCallback: (_, _, _) => _tiles.failed(),
          // flutter_map has no "tile loaded" callback, but every drawn tile
          // passes through here. Only looked at after a failure, and
          // reported after the frame, since the note it clears is a widget.
          tileBuilder: (context, child, tile) {
            if (_tiles.hasFailures &&
                tile.loadFinishedAt != null &&
                !tile.loadError) {
              WidgetsBinding.instance
                  .addPostFrameCallback((_) => _tiles.loaded());
            }
            return child;
          },
        )),
        // Addon layers that asked to sit under the radar: imagery, model
        // fields, shaded areas — things the echoes should be read on top of.
        for (final l in _addonLayers(shared, above: false))
          perfWrap('addons under', l),
        if (shared.showCape &&
            _c.capeImage != null &&
            _c.capeBounds != null)
          OverlayImageLayer(
            overlayImages: [
              OverlayImage(
                bounds: _c.capeBounds!,
                imageProvider: _c.capeImage!,
                // Under the radar and over the basemap. The model says where
                // storms could go; the radar says where they are, and the
                // measurement belongs on top of the forecast.
                opacity: 0.55,
                gaplessPlayback: true,
              ),
            ],
          ),
        if (frame != null)
          perfWrap('radar image', OverlayImageLayer(
            overlayImages: [
              OverlayImage(
                bounds: frame.bounds,
                imageProvider: frame.image,
                gaplessPlayback: true,
              ),
            ],
          )),
        if (shared.showOutlook) perfWrap('outlook', _outlookLayer(shared)),
        GestureDetector(
          onTap: () {
            final hit = _alertHit.value;
            if (hit != null && hit.hitValues.isNotEmpty) {
              // Every polygon under the tap, not just the first. Alerts
              // stack — a tornado warning inside a severe thunderstorm watch
              // is two shapes over the same ground — and taking `.first` was
              // choosing by draw order, which is nobody's intent. The picker
              // goes straight to the text when there is only one thing there.
              showAlertPicker(context, hit.hitValues);
            }
          },
          child: perfWrap('alerts', _alertLayer(shared)),
        ),
        if (shared.showLightning)
          perfWrap('lightning', MarkerLayer(markers: _strikeMarkers(shared))),
        if (shared.showObs)
          perfWrap('obs', MarkerLayer(markers: _obsMarkers(shared))),
        if (shared.showReports)
          MarkerLayer(
            markers: [
              for (final r in shared.reports)
                Marker(
                  point: r.pos,
                  width: 16,
                  height: 16,
                  child: GestureDetector(
                    onTap: () => ScaffoldMessenger.of(context)
                      ..clearSnackBars()
                      ..showSnackBar(
                        SnackBar(
                          duration: const Duration(seconds: 5),
                          content: Text(
                            '${r.time}Z  ${r.detail} — ${r.location}',
                          ),
                        ),
                      ),
                    child: Icon(
                      r.kind == 'tornado'
                          ? Icons.cyclone
                          : r.kind == 'hail'
                              ? Icons.ac_unit
                              : Icons.air,
                      size: 15,
                      color: r.color,
                      shadows: const [
                        Shadow(blurRadius: 3, color: Colors.black),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        // The range ring and radial need a radar to measure from; an
        // open-format grid has none, but still gets the crosshair.
        if (_c.cursorOn && _c.cursorPos != null && _c.cursorSite != null)
          PolylineLayer(
            polylines: [
              Polyline(
                // Geometric, so the ring passes exactly through the
                // crosshair at every bearing — even outside radar coverage,
                // where there is no sample to take a distance from.
                points: geodesicRing(
                  _c.cursorSite!,
                  distanceBearing(_c.cursorSite!, _c.cursorPos!).$1,
                ),
                color: Wx.warn.withValues(alpha: 0.85),
                strokeWidth: 1.5,
              ),
              Polyline(
                points: [_c.cursorSite!, _c.cursorPos!],
                color: Wx.warn.withValues(alpha: 0.9),
                strokeWidth: 1.5,
              ),
            ],
          ),
        if (_c.cursorOn && _c.cursorPos != null)
          MarkerLayer(
            markers: [
              Marker(
                point: _c.cursorPos!,
                width: 26,
                height: 26,
                child: IgnorePointer(
                  child: Icon(
                    _c.cursorPinned ? Icons.gps_fixed : Icons.add,
                    size: _c.cursorPinned ? 22 : 26,
                    color: Wx.warn,
                    shadows: const [
                      Shadow(blurRadius: 3, color: Colors.black),
                    ],
                  ),
                ),
              ),
            ],
          ),
        if (_c.measurePts.length == 2)
          PolylineLayer(
            polylines: [
              Polyline(
                points: _c.measurePts,
                color: Wx.accent,
                strokeWidth: 2,
              ),
            ],
          ),
        if (_c.measuringOn)
          MarkerLayer(
            markers: [
              for (final p in _c.measurePts)
                Marker(
                  point: p,
                  width: 12,
                  height: 12,
                  child: Icon(Icons.circle, size: 10, color: Wx.accent),
                ),
            ],
          ),
        if (_c.samplePos != null)
          MarkerLayer(
            markers: [
              Marker(
                point: _c.samplePos!,
                width: 18,
                height: 18,
                child: const Icon(
                  Icons.add_circle_outline,
                  size: 18,
                  color: Colors.white,
                ),
              ),
            ],
          ),
        if (_c.tracksOn) ...[
          // Projected path, then the cell itself on top of it.
          PolylineLayer(
            polylines: [
              for (final s in _c.stormTracks)
                if (s.forecast.isNotEmpty)
                  Polyline(
                    points: [
                      LatLng(s.lat, s.lon),
                      for (final f in s.forecast) LatLng(f.lat, f.lon),
                    ],
                    color: Colors.white.withValues(alpha: 0.85),
                    strokeWidth: 2,
                  ),
            ],
          ),
          MarkerLayer(
            markers: [
              for (final s in _c.stormTracks) ...[
                for (final f in s.forecast)
                  Marker(
                    point: LatLng(f.lat, f.lon),
                    width: 30,
                    height: 14,
                    child: Text(
                      '${f.minutes.round()}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 10,
                        color: Colors.white,
                        shadows: [Shadow(blurRadius: 3, color: Colors.black)],
                      ),
                    ),
                  ),
                Marker(
                  point: LatLng(s.lat, s.lon),
                  width: 108,
                  height: 34,
                  child: GestureDetector(
                    onTap: () => _showTrackSheet(s),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          s.tracked
                              ? Icons.change_history
                              : Icons.circle_outlined,
                          size: 14,
                          color: Wx.warn,
                        ),
                        Text(
                          s.tracked
                              ? '${s.id} · ${s.speedKt.round()} kt'
                              : '${s.id} · new',
                          style: const TextStyle(
                            fontSize: 10,
                            color: Colors.white,
                            shadows: [
                              Shadow(blurRadius: 3, color: Colors.black),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
          MarkerLayer(
            markers: [
              for (final m in _c.mesos)
                Marker(
                  point: LatLng(m.lat, m.lon),
                  width: 74,
                  height: 40,
                  child: GestureDetector(
                    onTap: () => _showMesoSheet(m),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          m.tvs ? Icons.warning : Icons.rotate_right,
                          size: 20,
                          color: m.tvs ? Wx.danger : Colors.pinkAccent,
                        ),
                        Text(
                          m.tvs ? 'TVS' : 'MESO ${m.rank}',
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                            color: m.tvs ? Wx.danger : Colors.pinkAccent,
                            shadows: const [
                              Shadow(blurRadius: 3, color: Colors.black),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ],
        // Boundaries and roads that want to be read through the echoes, then
        // the places, which are what someone is watching the storm *for*.
        for (final l in _addonLayers(shared, above: true))
          perfWrap('addons over', l),
        if (shared.placeGroups.any(shared.placesOn))
          perfWrap('places', MarkerLayer(markers: _placeMarkers(shared))),
        perfWrap('sites', MarkerLayer(markers: _sites())),
        if (shared.live.track.fix case final fix? when shared.live.on)
          ..._liveLayers(shared, fix)
        else if (shared.myLocation != null)
          MarkerLayer(
            markers: [
              Marker(
                point: shared.myLocation!,
                width: 14,
                height: 14,
                child: const Icon(
                  Icons.my_location,
                  size: 14,
                  color: _youColor,
                ),
              ),
            ],
          ),
      ],
    );
  }

  static const _youColor = Color(0xFF64B5F6);

  /// The live-location marker: an accuracy circle, and an arrow pointing the
  /// way you are going (a dot when there is no heading yet). Greyed when the
  /// fix has gone stale, so a marker stuck at the last good position cannot
  /// be mistaken for where you are now.
  List<Widget> _liveLayers(WorkspaceState shared, LiveFix fix) {
    final lost = shared.live.status == LiveStatus.lost;
    final color = lost ? const Color(0xFF9E9E9E) : _youColor;
    final heading = shared.live.track.heading;
    final acc = fix.accuracyM;
    return [
      // Only worth drawing once it is bigger than the marker; a 5 m circle
      // is a ring around the arrow that says nothing.
      if (acc != null && acc >= 15)
        CircleLayer(
          circles: [
            CircleMarker(
              point: fix.position,
              radius: acc,
              useRadiusInMeter: true,
              color: color.withValues(alpha: 0.12),
              borderColor: color.withValues(alpha: 0.5),
              borderStrokeWidth: 1,
            ),
          ],
        ),
      MarkerLayer(
        markers: [
          Marker(
            point: fix.position,
            width: 26,
            height: 26,
            child: heading == null
                ? Center(
                    child: Container(
                      width: 14,
                      height: 14,
                      decoration: BoxDecoration(
                        color: color,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: const [
                          BoxShadow(blurRadius: 3, color: Colors.black54),
                        ],
                      ),
                    ),
                  )
                // The map never rotates (rotation is switched off above), so
                // screen-up is north and the course can be applied as is.
                : Transform.rotate(
                    angle: heading * math.pi / 180,
                    child: Icon(
                      Icons.navigation,
                      size: 26,
                      color: color,
                      shadows: const [
                        Shadow(blurRadius: 3, color: Colors.black),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    ];
  }

  /// Station plots: temperature over dewpoint, at each reporting station.
  ///
  /// Not cached like [_sites] — these change on every poll, and the list is
  /// short enough that rebuilding it is cheaper than working out whether it
  /// went stale.
  List<Marker> _obsMarkers(WorkspaceState shared) {
    final now = DateTime.now().toUtc();
    // Only what this pane can see. One fetch covers CONUS, which is a couple
    // of thousand stations, and a continental view of all of them is both
    // slow to lay out and unreadable — the numbers collide into a smear long
    // before the country fits on screen. The margin keeps stations just off
    // the edge from popping in as you pan.
    final vis = _mapReady ? _mapController.camera.visibleBounds : null;
    const margin = 0.5;
    return [
      for (final o in shared.surfaceObs)
        if (vis == null ||
            (o.pos.latitude > vis.south - margin &&
                o.pos.latitude < vis.north + margin &&
                o.pos.longitude > vis.west - margin &&
                o.pos.longitude < vis.east + margin))
        Marker(
          point: o.pos,
          width: Wx.obsHit,
          height: Wx.obsHit,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => ScaffoldMessenger.of(context)
              ..clearSnackBars()
              ..showSnackBar(
                SnackBar(
                  duration: const Duration(seconds: 6),
                  content: Text(_obsDetail(o, now)),
                ),
              ),
            child: _StationPlot(obs: o, stale: o.staleAt(now)),
          ),
        ),
    ];
  }

  /// Everything the station reported, for the tap readout. The plot itself
  /// stays two numbers; wind and pressure live here rather than crowding a
  /// map that already has weather on it.
  String _obsDetail(SurfaceObs o, DateTime now) {
    final parts = <String>[
      '${o.stationId} — ${o.name}',
      if (o.tempC != null) '${o.tempC!.toStringAsFixed(0)}°C',
      if (o.dewpointC != null) 'dew ${o.dewpointC!.toStringAsFixed(0)}°C',
      if (o.windKt != null)
        'wind ${o.windDirDeg == null ? 'variable' : '${o.windDirDeg!.round()}°'}'
            ' ${o.windKt!.round()} kt'
            '${o.gustKt == null ? '' : ' gusting ${o.gustKt!.round()}'}',
      if (o.altimeterHpa != null)
        'altimeter ${o.altimeterHpa!.toStringAsFixed(1)} hPa',
      _obsAge(o, now),
    ];
    return parts.join('  ·  ');
  }

  static String _obsAge(SurfaceObs o, DateTime now) {
    final mins = now.difference(o.time).inMinutes;
    if (mins < 1) return 'just now';
    if (mins < 60) return '$mins min ago';
    final h = (mins / 60).floor();
    return '${h}h ${mins - h * 60}m ago';
  }

  /// The alert and outlook layers, kept while what they draw is unchanged.
  ///
  /// flutter_map drops a polygon layer's projected, simplified shapes
  /// whenever the layer widget is replaced, even by an equal one, and the
  /// pane rebuilds on every workspace ping: an alert poll, each lightning
  /// strike, the animation clock, a finished redraw. Every county outline of
  /// every watch was being projected and simplified again each time. Handing
  /// back the same widget lets Flutter skip the layer altogether.
  PolygonLayer<WeatherAlert>? _alertLayerCache;
  Object? _alertLayerFor;
  PolygonLayer? _outlookLayerCache;
  Object? _outlookLayerFor;

  PolygonLayer<WeatherAlert> _alertLayer(WorkspaceState shared) {
    final layers = AlertCategory.values
        .where(shared.alertLayers.contains)
        .map((c) => c.index)
        .join(',');
    // The first load draws its list at once and fills in county outlines as
    // they arrive, into the same alerts; counting the rings sees that.
    var rings = 0;
    for (final a in shared.alerts) {
      rings += a.polygons.length;
    }
    final key = (shared.alerts, rings, layers, wxPaletteGeneration.value);
    final cached = _alertLayerCache;
    if (cached != null && _alertLayerFor == key) return cached;
    _alertLayerFor = key;
    return _alertLayerCache = PolygonLayer<WeatherAlert>(
      hitNotifier: _alertHit,
      polygons: [
        for (final a in shared.alerts)
          if (shared.alertLayers.contains(a.category))
            for (final ring in a.polygons)
              Polygon(
                points: ring,
                hitValue: a,
                // Watches and advisories sit under the warnings rather than
                // competing with them.
                color: a.color.withValues(
                  alpha: a.category == AlertCategory.warning ? 0.12 : 0.07,
                ),
                borderColor: a.color.withValues(
                  alpha: a.category == AlertCategory.warning ? 1.0 : 0.75,
                ),
                borderStrokeWidth:
                    a.category == AlertCategory.warning ? 2 : 1.2,
              ),
      ],
    );
  }

  PolygonLayer _outlookLayer(WorkspaceState shared) {
    final key = (shared.outlook, wxPaletteGeneration.value);
    final cached = _outlookLayerCache;
    if (cached != null && _outlookLayerFor == key) return cached;
    _outlookLayerFor = key;
    return _outlookLayerCache = PolygonLayer(
      polygons: [
        for (final a in shared.outlook)
          for (final ring in a.polygons)
            Polygon(
              points: ring,
              color: a.color.withValues(alpha: 0.16),
              borderColor: a.color.withValues(alpha: 0.9),
              borderStrokeWidth: 1.5,
            ),
      ],
    );
  }

  List<Marker> _sites() {
    // Keyed on the theme and the addon site list as well as the selection:
    // either changes what the dots look like or which dots there are.
    final key = '${_c.site.icao}|${widget.shared.siteGeneration}'
        '|${wxPaletteGeneration.value}';
    final cached = _siteMarkers;
    if (cached != null && _siteMarkersFor == key) return cached;
    final built = [
      for (final s in widget.shared.radarSites)
        if (isSelectableSite(s))
          Marker(
            point: LatLng(s.lat, s.lon),
            width: Wx.siteHit,
            height: Wx.siteHit,
            child: GestureDetector(
              // The box is transparent and the whole of it is tappable, so
              // the dot can stay the size it needs to be to read as a dot.
              behavior: HitTestBehavior.opaque,
              onTap: () => widget.onSitePicked(s),
              child: Center(
                // An addon's radar is a diamond rather than a dot: its data
                // comes from somebody other than NOAA, and that should be
                // visible before anyone taps it.
                child: Transform.rotate(
                  angle: s is AddonSite ? math.pi / 4 : 0,
                  child: Container(
                    width: s is AddonSite ? Wx.siteDot - 1 : Wx.siteDot,
                    height: s is AddonSite ? Wx.siteDot - 1 : Wx.siteDot,
                    decoration: BoxDecoration(
                      shape: s is AddonSite
                          ? BoxShape.rectangle
                          : BoxShape.circle,
                      // Was white at 24% — under a translucent radar
                      // overlay, on a dark basemap, at night, which is when
                      // this app gets used. The dark ring is what keeps it
                      // legible on the satellite and topographic basemaps
                      // too, where a pale dot on pale ground would otherwise
                      // disappear.
                      color: s.icao == _c.site.icao ? Wx.accent : Wx.text,
                      border: Border.all(color: Wx.bg0, width: 1.5),
                    ),
                  ),
                ),
              ),
            ),
          ),
    ];
    _siteMarkers = built;
    _siteMarkersFor = key;
    return built;
  }

  // ------------------------------------------------------ addon layers ----

  /// Whether a settled gesture should rebuild the pane for addon layers:
  /// point overlays and places are culled to the view, and zoom-limited
  /// overlays come and go with the zoom.
  bool get _addonLayersNeedCamera {
    final sh = widget.shared;
    return sh.placeGroups.any(sh.placesOn) ||
        sh.overlays.any((o) =>
            sh.overlayOn(o) &&
            (o.minZoom != null ||
                o.maxZoom != null ||
                (sh.overlayShapes[o.key]?.points.isNotEmpty ?? false)));
  }

  bool _inZoom(AddonOverlay o) {
    if (!_mapReady) return true;
    final z = _mapController.camera.zoom;
    return (o.minZoom == null || z >= o.minZoom!) &&
        (o.maxZoom == null || z <= o.maxZoom!);
  }

  /// The map layers for the switched-on addon overlays on one side of the
  /// radar, in the order the addons list them.
  List<Widget> _addonLayers(WorkspaceState shared, {required bool above}) {
    final out = <Widget>[];
    final now = DateTime.now();
    // What a timed overlay asks its server for in replay: this pane's scan
    // on screen, so it lines up with the radar under it even when another
    // pane is on a different site or frame. Null live.
    final replay = shared.historyTime == null
        ? null
        : (_c.frameTime ?? shared.historyTime);
    for (final o in shared.overlays) {
      if (o.aboveRadar != above || !shared.overlayOn(o) || !_inZoom(o)) {
        continue;
      }
      final b = o.bounds;
      final tileBounds = b == null
          ? null
          : LatLngBounds(LatLng(b.south, b.west), LatLng(b.north, b.east));
      switch (o.kind) {
        case OverlayKind.tiles:
          out.add(Opacity(
            opacity: o.opacity,
            child: TileLayer(
              urlTemplate: o.tileUrlAt(now, replay: replay),
              userAgentPackageName: appId,
              tileBounds: tileBounds,
              // Transparent where the server has nothing, rather than the
              // grey "tile failed" square over the whole country.
              evictErrorTileStrategy: EvictErrorTileStrategy.dispose,
            ),
          ));
        case OverlayKind.wms:
          final w = o.wms!;
          out.add(Opacity(
            opacity: o.opacity,
            child: TileLayer(
              wmsOptions: WMSTileLayerOptions(
                baseUrl: _wmsBase(o.urlAt(now, replay: replay)!),
                layers: w.layers,
                styles: w.styles,
                format: w.format,
                version: w.version,
                transparent: w.transparent,
                // Time tokens filled in, or a refresh stamp: tiles are
                // cached by URL; see AddonOverlay.tileUrlAt.
                otherParameters: o.wmsParamsAt(now, replay: replay),
              ),
              userAgentPackageName: appId,
              tileBounds: tileBounds,
              evictErrorTileStrategy: EvictErrorTileStrategy.dispose,
            ),
          ));
        case OverlayKind.geojson:
          final shapes = shared.overlayShapesAt(o, frameTime: replay);
          if (shapes == null) continue;
          out.addAll(_geoLayers(o, shapes));
      }
    }
    return out;
  }

  /// A WMS server's URL, ready to have the request's own query appended —
  /// flutter_map writes its parameters straight after it.
  static String _wmsBase(String url) {
    if (!url.contains('?')) return '$url?';
    return url.endsWith('?') || url.endsWith('&') ? url : '$url&';
  }

  /// The polygon and line lists built for each loaded shape set.
  ///
  /// The pane rebuilds on every workspace tick — the animation clock alone
  /// is three times a second — and flutter_map throws away a polygon or
  /// line layer's projected, simplified shapes whenever its widget is
  /// replaced, however equal. So the layers themselves are kept per shape
  /// set, and Flutter skips them when nothing about them changed.
  final _geoPolys = Expando<List<Polygon>>();
  final _geoLines = Expando<List<Polyline>>();
  final _geoLayerCache = Expando<(AddonOverlay, List<Widget>)>();

  List<Widget> _geoLayers(AddonOverlay o, GeoShapes shapes) {
    Widget faded(Widget w) =>
        o.opacity >= 1 ? w : Opacity(opacity: o.opacity, child: w);
    final polys = _geoPolys[shapes] ??= [
      for (final p in shapes.polygons)
        Polygon(
          points: p.outer,
          holePointsList: p.holes.isEmpty ? null : p.holes,
          color: p.style.fill ?? o.fill,
          borderColor: p.style.stroke ?? o.stroke,
          borderStrokeWidth: p.style.width ?? o.width,
        ),
    ];
    final lines = _geoLines[shapes] ??= [
      for (final l in shapes.lines)
        Polyline(
          points: l.points,
          color: l.style.stroke ?? o.stroke,
          strokeWidth: l.style.width ?? o.width,
        ),
    ];
    final cached = _geoLayerCache[shapes];
    final List<Widget> shapeLayers;
    if (cached != null && identical(cached.$1, o)) {
      shapeLayers = cached.$2;
    } else {
      shapeLayers = [
        if (polys.isNotEmpty) faded(PolygonLayer(polygons: polys)),
        if (lines.isNotEmpty) faded(PolylineLayer(polylines: lines)),
      ];
      _geoLayerCache[shapes] = (o, shapeLayers);
    }
    return [
      ...shapeLayers,
      // Points are culled to the view here, so they are rebuilt each time.
      if (shapes.points.isNotEmpty)
        faded(MarkerLayer(markers: _geoPointMarkers(o, shapes.points))),
    ];
  }

  List<Marker> _geoPointMarkers(AddonOverlay o, List<GeoPoint> points) {
    final vis = _mapReady ? _mapController.camera.visibleBounds : null;
    final out = <Marker>[];
    for (final p in points) {
      if (vis != null && !vis.contains(p.pos)) continue;
      final color = p.style.stroke ?? o.stroke;
      final icon = o.iconFor(p);
      final size = p.style.size ?? 20.0;
      final box = math.max(Wx.minTouch, size + 4);
      out.add(Marker(
        point: p.pos,
        width: box,
        height: box,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => showFeatureDetail(context, o, p),
          child: Center(
            child: icon == null
                ? Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: color,
                      border: Border.all(color: Colors.black54),
                    ),
                  )
                : _pointIcon(o, p, icon, color, size),
          ),
        ),
      ));
      if (out.length >= _maxOverlayPoints) break;
    }
    return out;
  }

  /// An overlay point drawn as an icon: one of the built-in glyphs in the
  /// point's colour, or an image the addon brought, as drawn. Turned to the
  /// point's heading when it has one. The map never rotates (two-finger
  /// rotation is off), so screen up is north and the angle is the heading.
  Widget _pointIcon(
    AddonOverlay o,
    GeoPoint p,
    String icon,
    Color color,
    double size,
  ) {
    final src = o.icons[icon];
    final Widget glyph;
    if (src == null) {
      glyph = Icon(
        placeIconData(icon),
        size: size,
        color: color,
        shadows: const [Shadow(color: Colors.black87, blurRadius: 3)],
      );
    } else {
      Widget broken(BuildContext context, Object error, StackTrace? st) =>
          Icon(Icons.place, size: size, color: color);
      glyph = src.startsWith('http://') || src.startsWith('https://')
          ? Image.network(src,
              width: size, height: size, errorBuilder: broken)
          : Image.file(File(src),
              width: size, height: size, errorBuilder: broken);
    }
    final deg = pointRotation(p, key: o.rotateKey, offset: o.rotateOffset);
    if (deg == null) return glyph;
    return Transform.rotate(angle: deg * math.pi / 180, child: glyph);
  }

  /// Ground locations from every switched-on place group.
  ///
  /// Not cached: they are few, and culling to the view keeps a county's
  /// worth of shelters from all being laid out at a continental zoom.
  List<Marker> _placeMarkers(WorkspaceState shared) {
    final vis = _mapReady ? _mapController.camera.visibleBounds : null;
    final out = <Marker>[];
    for (final g in shared.placeGroups) {
      if (!shared.placesOn(g)) continue;
      for (final p in g.places) {
        if (vis != null && !vis.contains(p.pos)) continue;
        out.add(Marker(
          point: p.pos,
          width: Wx.minTouch,
          height: Wx.minTouch,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => showPlaceDetail(
              context,
              group: g,
              place: p,
              site: _c.site,
              elevationDeg: _c.elevationDeg,
            ),
            child: Tooltip(
              message: p.name,
              child: Icon(
                placeIconData(g.icon),
                size: 18,
                color: g.color,
                shadows: const [Shadow(blurRadius: 3, color: Colors.black)],
              ),
            ),
          ),
        ));
      }
    }
    return out;
  }

  /// Tool readouts, stacked at the foot of the pane. Each only appears while
  /// its tool is on, so an idle pane is all map.
  Widget _readouts() {
    final rows = <Widget>[];

    if (_c.cursorOn && _c.cursorPos != null && _c.cursorSample != null) {
      final c = _c.cursorSample!;
      final value = c.rangeFolded
          ? 'RF'
          : c.value == null
              ? '—'
              : '${c.value!.toStringAsFixed(1)} ${c.unit}'.trim();
      // Range and heading come from the cursor's actual position so they
      // always agree with the ring; the sample supplies the value and the
      // sweep's elevation.
      final site = _c.cursorSite;
      final (km, brg) = site == null
          ? (c.distanceKm, c.azimuthDeg)
          : distanceBearing(site, _c.cursorPos!);
      final kft = beamHeightM(km * 1000, c.elevationDeg) * 3.28084 / 1000.0;
      rows.add(
        _readoutBar(
          accent: Wx.warn,
          leading: _c.cursorPinned ? Icons.push_pin : Icons.ads_click,
          value: value,
          // An open-format grid has no radar, so no range, bearing or
          // beam — just where the cursor is.
          detail: site == null && c.distanceKm <= 0
              ? '${_c.cursorPos!.latitude.toStringAsFixed(3)}, '
                  '${_c.cursorPos!.longitude.toStringAsFixed(3)}'
              : '${km.toStringAsFixed(1)} km '
                  '(${(km * 0.621371).toStringAsFixed(1)} mi)'
                  '  ·  ${brg.round()}°'
                  '  ·  ${kft.toStringAsFixed(1)} kft'
                  '  @ ${c.elevationDeg.toStringAsFixed(1)}°',
        ),
      );
    }

    if (_c.measurePts.length == 2) {
      final (d, b) = distanceBearing(_c.measurePts[0], _c.measurePts[1]);
      rows.add(
        _readoutBar(
          accent: Wx.accent,
          leading: Icons.straighten,
          value: '${d.toStringAsFixed(1)} km',
          detail: '(${(d * 0.621371).toStringAsFixed(1)} mi)  ·  ${b.round()}°',
        ),
      );
    }

    final sample = _c.sampleText;
    if (sample != null) {
      rows.add(
        _readoutBar(
          accent: Wx.textDim,
          leading: Icons.center_focus_weak,
          value: '',
          detail: sample,
        ),
      );
    }

    if (rows.isEmpty) return const SizedBox.shrink();
    return Column(mainAxisSize: MainAxisSize.min, children: rows);
  }

  Widget _readoutBar({
    required Color accent,
    required IconData leading,
    required String value,
    required String detail,
  }) {
    return Container(
      height: 24,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: Wx.bg1.withValues(alpha: 0.92),
        border: Border(top: BorderSide(color: accent.withValues(alpha: 0.6))),
      ),
      child: Row(
        children: [
          Icon(leading, size: 12, color: accent),
          const SizedBox(width: 6),
          if (value.isNotEmpty) ...[
            Text(
              value,
              style: Wx.mono.copyWith(color: accent, fontWeight: FontWeight.w700),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Text(
              detail,
              overflow: TextOverflow.ellipsis,
              style: Wx.mono,
            ),
          ),
        ],
      ),
    );
  }

  /// Detail for one storm cell.
  void _showTrackSheet(StormTrack s) {
    final dir = ((s.headingDeg / 22.5).round() % 16);
    const pts = [
      'N', 'NNE', 'NE', 'ENE', 'E', 'ESE', 'SE', 'SSE', //
      'S', 'SSW', 'SW', 'WSW', 'W', 'WNW', 'NW', 'NNW',
    ];
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Storm cell ${s.id}',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: Wx.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                s.tracked
                    ? 'Moving toward ${pts[dir]} '
                        '(${s.headingDeg.round()}°) at '
                        '${s.speedKt.round()} kt'
                    : 'The NWS has no movement solution for this cell yet, '
                        'so it has no track.',
                style: TextStyle(
                  color: Wx.text,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 6),
              if (s.tracked && s.errorNm > 0)
                Text(
                  'NWS forecast track error: ${s.errorNm} NM',
                  style: TextStyle(color: Wx.textDim, fontSize: 12.5),
                ),
              if (s.tracked) ...[
                const SizedBox(height: 10),
                Text(
                  'Positions are the NWS forecast, which assumes the cell '
                  'keeps its current speed and direction. Storms turn, split '
                  'and decay; treat the far end of the track as a hint.',
                  style: TextStyle(
                    color: Wx.textFaint,
                    fontSize: 11.5,
                    height: 1.35,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Detail for one mesocyclone.
  void _showMesoSheet(MesoHit m) {
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                m.tvs
                    ? 'Tornado vortex signature'
                    : 'Mesocyclone · rank ${m.rank}',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: m.tvs ? Wx.danger : Colors.pinkAccent,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Circulation ${m.id}'
                '${m.stormId.isEmpty ? '' : ' · storm ${m.stormId}'}',
                style: TextStyle(color: Wx.text, fontSize: 12.5),
              ),
              const SizedBox(height: 4),
              Text(
                'Peak rotational velocity ${m.maxRvKt.round()} kt'
                '${m.msi >= 0 ? '  ·  strength index ${m.msi}' : ''}',
                style: TextStyle(color: Wx.text, fontSize: 12.5),
              ),
              if (m.motion.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  'Motion ${m.motion} (deg/kt, as the product reports it)',
                  style: TextStyle(color: Wx.text, fontSize: 12.5),
                ),
              ],
              const SizedBox(height: 10),
              Text(
                m.tvs
                    ? 'The NWS tornado vortex signature algorithm fired on '
                        'this circulation. That is a radar signature, not a '
                        'confirmed tornado, and it is not a warning — always '
                        'follow official NWS warnings.'
                    : 'Detected by the NWS Mesocyclone Detection Algorithm, '
                        'which requires rotation to persist through depth and '
                        'between volumes. Rank 5 and above is treated as '
                        'significant.',
                style: TextStyle(
                  color: Wx.textFaint,
                  fontSize: 11.5,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One station's reading: temperature over dewpoint.
///
/// Two numbers rather than a full station plot with a wind barb and a
/// pressure corner. There can be two thousand of these on screen at once,
/// over weather that is the actual subject, so the plot says the two things
/// that matter most for whether a storm goes up and leaves the rest to the
/// tap readout. Temperature and dewpoint together are also the pair that
/// reads as a boundary when it changes between neighbours, which is the
/// thing worth seeing on a map.
class _StationPlot extends StatelessWidget {
  const _StationPlot({required this.obs, required this.stale});

  final SurfaceObs obs;
  final bool stale;

  @override
  Widget build(BuildContext context) {
    // A stale station keeps its position and loses its colour, so a quiet
    // patch of the network reads as quiet rather than as fair weather.
    final tempColor = stale ? Wx.obsStale : Wx.obsTemp;
    final dewColor = stale ? Wx.obsStale : Wx.obsDewpoint;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _num(obs.tempC, tempColor),
          _num(obs.dewpointC, dewColor),
        ],
      ),
    );
  }

  /// Whole degrees: a tenth of a degree is below what anyone reads off a map
  /// at this size, and the extra glyph is what makes neighbours collide.
  Widget _num(double? v, Color color) => Text(
        v == null ? '·' : v.round().toString(),
        style: TextStyle(
          color: color,
          fontSize: 10,
          height: 1.05,
          fontWeight: FontWeight.w600,
          // The map underneath is arbitrary — a dark outline is what keeps
          // these legible over the satellite basemap and over the radar.
          shadows: [Shadow(blurRadius: 2.5, color: Wx.bg0)],
        ),
      );
}

/// The storm motion dialog's answer for "work it out again".
const _automatic = Object();
