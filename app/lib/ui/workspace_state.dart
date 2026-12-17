/// State that belongs to the workspace rather than to any one pane.
///
/// Alerts, lightning, the SPC layers, the basemap and the animation clock are
/// all properties of "what we are looking at", not of a single radar view.
/// With one pane that distinction did not matter and everything lived in the
/// screen's [State]. With four it does: four panes each polling api.weather.gov
/// every minute and each holding open a Blitzortung websocket would be four
/// times the network for the same answer, and — worse — four panes stepping
/// their own animation clocks would drift apart, which defeats the point of
/// putting reflectivity and velocity side by side.
///
/// So this owns the shared things once, and panes listen.
library;

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

import '../data/addons.dart';
import '../data/alerts_fetcher.dart';
import '../data/geojson.dart';
import '../data/identity.dart';
import '../data/glm_fetcher.dart';
import '../data/lightning.dart';
import '../data/hrrr_fetcher.dart';
import '../data/nexrad_sites.g.dart';
import '../data/radar_source.dart';
import '../data/spc_fetcher.dart';
import '../data/surface_obs.dart';
import '../src/rust/api/radar.dart';
import '../state/live_tracker.dart';
import '../state/strike_buffer.dart';
import 'pane_models.dart';
import 'request_cache.dart';

typedef AlertLoader = Future<List<WeatherAlert>> Function();
typedef OutlineResolver = Future<void> Function(List<WeatherAlert> alerts);

class WorkspaceState extends ChangeNotifier {
  /// [loadAlerts] and [resolveOutlines] are for tests; the app uses the NWS.
  /// [live] likewise, to stand in for the GPS.
  WorkspaceState({
    AlertLoader? loadAlerts,
    OutlineResolver? resolveOutlines,
    LiveTracker? live,
  })  : _fetchAlerts = loadAlerts ?? fetchActiveAlerts,
        _resolveOutlines = resolveOutlines ?? resolveZoneOutlines,
        live = live ?? LiveTracker() {
    this.live.addListener(_onLive);
    _loadAlerts();
    _startClocks();
  }

  bool _disposed = false;

  /// The polls that run whether or not any layer is switched on.
  void _startClocks() {
    _alertTimer ??= Timer.periodic(
      const Duration(seconds: 60),
      (_) => _loadAlerts(),
    );
    _animTimer ??= Timer.periodic(
      const Duration(milliseconds: 350),
      (_) => _tick(),
    );
    _refreshTimer ??= Timer.periodic(
      radarRefreshInterval,
      (_) => onAutoRefresh?.call(),
    );
  }

  // ------------------------------------------------- in the background ----

  bool _paused = false;
  DateTime? _pausedAt;

  /// True while the app is hidden: minimised, behind another app, or the
  /// phone's screen is off.
  bool get paused => _paused;

  /// Stop every poll, socket and clock until [resume].
  ///
  /// Nobody is looking, so each of these is only spending battery and data:
  /// on a phone left on the radar overnight that was a radar listing every
  /// minute, an alert download every minute and an open lightning socket,
  /// all for a screen that was off. What was fetched stays, so coming back
  /// shows the last picture at once while the new one loads.
  void pause() {
    if (_paused || _disposed) return;
    _paused = true;
    _pausedAt = DateTime.now();
    live.pause();
    for (final t in [
      _alertTimer,
      _animTimer,
      _refreshTimer,
      _obsTimer,
      _capeTimer,
      _strikeTimer,
      ..._overlayTimers.values,
    ]) {
      t?.cancel();
    }
    _alertTimer = _animTimer = _refreshTimer = null;
    _obsTimer = _capeTimer = _strikeTimer = null;
    _overlayTimers.clear();
    _blitz.stop();
    _glm.stop();
  }

  /// Start again what [pause] stopped, and catch up on whatever went stale
  /// while the app was hidden rather than waiting for each timer's next tick.
  void resume() {
    if (!_paused || _disposed) return;
    _paused = false;
    live.resume();
    final away = DateTime.now().difference(_pausedAt ?? DateTime.now());
    _pausedAt = null;

    _startClocks();
    unawaited(_loadAlerts());
    onAutoRefresh?.call();

    if (showObs) {
      _startObsTimer();
      if (away >= _obsInterval) unawaited(_loadObs());
    }
    if (showCape) {
      _startCapeTimer();
      if (away >= _capeInterval || capeStale) unawaited(_loadCape());
    }
    if (lightning != LightningSource.off) _startLightning(lightning);
    for (final o in overlays) {
      _syncOverlay(o);
      if (o.url != null &&
          o.refreshMinutes > 0 &&
          overlayOn(o) &&
          away >= Duration(minutes: o.refreshMinutes)) {
        unawaited(_loadOverlay(o));
      }
    }
  }

  void _ping() {
    if (!_disposed) notifyListeners();
  }

  // ----------------------------------------------------- the refresh clock --

  /// How often panes go looking for a scan they have not got yet.
  ///
  /// Faster than this buys nothing: a Level 2 volume lands every 4-10 minutes,
  /// Level 3 once per elevation scan, and the MRMS mosaic about every two. A
  /// tick with no new scan costs one small listing request and no download,
  /// so the floor is set by how soon we want new weather rather than by what
  /// the poll costs.
  static const radarRefreshInterval = Duration(seconds: 60);

  Timer? _refreshTimer;

  /// Installed by the workspace, which is the layer that knows the panes.
  ///
  /// One clock for the whole workspace rather than one per pane: four panes
  /// each running their own would drift apart and stagger their reloads, and
  /// this is the same reason the animation clock lives here.
  VoidCallback? onAutoRefresh;

  // ------------------------------------------------------------- alerts ----

  List<WeatherAlert> _alerts = const [];
  List<WeatherAlert> get alerts => _alerts;

  /// Which alert categories go on the map. Warnings are what matters in the
  /// moment; watches cover whole counties for hours and would otherwise wash
  /// the map out, so they start off.
  final Set<AlertCategory> alertLayers = {AlertCategory.warning};

  /// Last alert-fetch failure, surfaced rather than swallowed.
  String? alertError;

  Timer? _alertTimer;

  final AlertLoader _fetchAlerts;
  final OutlineResolver _resolveOutlines;

  /// Whether any alert list has been shown yet.
  bool _alertsShown = false;

  Future<void> _loadAlerts() async {
    try {
      final alerts = await _fetchAlerts();
      if (_disposed) return;
      if (!_alertsShown) {
        // First load: show the list now and draw county outlines as they
        // arrive. Waiting would leave the map bare for every zone fetch.
        _alerts = alerts;
        _alertsShown = true;
        alertError = null;
        _ping();
        await resolveAlertOutlines();
        return;
      }
      if (_sameAlerts(alerts, _alerts)) {
        // The usual minute: nothing new. Keep the list that already has its
        // outlines and skip the repaint.
        if (alertError != null) {
          alertError = null;
          _ping();
        }
        return;
      }
      // Every later load: build the outlines first and swap the list in
      // whole. The new list's county-issued alerts come back with no shape,
      // so swapping first made every watch blink off the map once a minute
      // until its zones were looked up again.
      await _resolveFor(alerts);
      if (_disposed) return;
      _alerts = alerts;
      alertError = null;
      _ping();
    } catch (e) {
      // Keep the last good set, but say something. Swallowing this silently
      // is how a broken request looked like "there are no warnings".
      if (_disposed) return;
      alertError = e.toString();
      _ping();
    }
  }

  /// NWS gives an updated alert a new id, so the same ids in the same order
  /// is the same list.
  static bool _sameAlerts(List<WeatherAlert> a, List<WeatherAlert> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }

  /// Build outlines for the county-issued alerts in whichever categories are
  /// switched on. Only those, because resolving every zone nationwide would
  /// be hundreds of requests for shapes nobody asked to see.
  Future<void> resolveAlertOutlines() async {
    if (await _resolveFor(_alerts)) _ping();
  }

  /// Fill in outlines for [alerts] in place. True if there was anything to do.
  Future<bool> _resolveFor(List<WeatherAlert> alerts) async {
    final wanted = [
      for (final a in alerts)
        if (!a.hasPolygon && alertLayers.contains(a.category)) a,
    ];
    if (wanted.isEmpty) return false;
    await _resolveOutlines(wanted);
    return true;
  }

  void toggleAlertLayer(AlertCategory c) {
    if (!alertLayers.remove(c)) alertLayers.add(c);
    _ping();
    unawaited(resolveAlertOutlines());
  }

  Future<void> refreshAlerts() => _loadAlerts();

  // ---------------------------------------------------------------- spc ----

  List<OutlookArea> outlook = const [];
  List<StormReport> reports = const [];
  bool showOutlook = false;
  bool showReports = false;

  Future<void> toggleOutlook() async {
    showOutlook = !showOutlook;
    _ping();
    if (!showOutlook || outlook.isNotEmpty) return;
    try {
      final o = await fetchOutlook();
      if (_disposed) return;
      outlook = o;
      _ping();
    } catch (_) {}
  }

  Future<void> toggleReports() async {
    showReports = !showReports;
    _ping();
    if (!showReports || reports.isNotEmpty) return;
    try {
      final r = await fetchStormReports();
      if (_disposed) return;
      reports = r;
      _ping();
    } catch (_) {}
  }

  // ------------------------------------------------------ surface obs ----

  /// Current surface observations, shared by every pane.
  ///
  /// One fetch covers the whole country, so four panes comparing four
  /// products all read the same list rather than each holding a copy — the
  /// ownership test in docs/ui-contract.md, applied.
  List<SurfaceObs> surfaceObs = const [];
  bool showObs = false;

  /// Surfaced rather than swallowed, the same as [alertError]: a layer that
  /// is switched on and empty should be able to say why.
  String? obsError;

  Timer? _obsTimer;

  Future<void> toggleObs() async {
    showObs = !showObs;
    _ping();
    if (!showObs) {
      // Stop polling, but keep what was fetched: switching the layer back on
      // should not stare at an empty map while a request runs.
      _obsTimer?.cancel();
      _obsTimer = null;
      return;
    }
    _startObsTimer();
    if (surfaceObs.isEmpty) await _loadObs();
  }

  /// Routine METARs are hourly with specials in between, so polling faster
  /// than this only refetches the same readings.
  static const _obsInterval = Duration(minutes: 10);

  void _startObsTimer() {
    if (_paused) return;
    _obsTimer ??= Timer.periodic(_obsInterval, (_) => unawaited(_loadObs()));
  }

  Future<void> _loadObs() async {
    try {
      final obs = await fetchSurfaceObs();
      if (_disposed) return;
      surfaceObs = obs;
      obsError = null;
      _ping();
    } catch (e) {
      if (_disposed) return;
      obsError = e.toString();
      _ping();
    }
  }

  Future<void> refreshObs() => _loadObs();

  // -------------------------------------------------------------- cape ----

  /// The raw GRIB2 message for the current CAPE field, shared by every pane.
  ///
  /// The bytes rather than a picture: each pane renders its own viewport out
  /// of them, the same way it does with a radar volume. One fetch, four
  /// renders.
  HrrrField? cape;
  bool showCape = false;
  String? capeError;

  /// True while a run is being fetched. 800 KB over a phone connection is
  /// several seconds, and a layer that is switched on and simply absent for
  /// that long reads as broken rather than as busy.
  bool capeLoading = false;

  /// The scale the engine actually paints CAPE with.
  ///
  /// From `colorScale`, not from constants here — invariant 7. It never
  /// changes, so it is fetched once and shared rather than per pane.
  ColorScale? capeScale;

  Timer? _capeTimer;

  /// Whether a model run is old enough to be misleading rather than useful.
  ///
  /// HRRR runs hourly. Three hours allows for the publish lag plus a missed
  /// run without the layer vanishing mid-storm.
  bool get capeStale {
    final at = cape?.runTime;
    return at == null ||
        DateTime.now().toUtc().difference(at) > const Duration(hours: 3);
  }

  Future<void> toggleCape() async {
    showCape = !showCape;
    _ping();
    if (!showCape) {
      _capeTimer?.cancel();
      _capeTimer = null;
      return;
    }
    _startCapeTimer();
    if (cape == null) await _loadCape();
  }

  /// Hourly runs, so checking more often than half-hourly just refetches the
  /// same 800 KB.
  static const _capeInterval = Duration(minutes: 30);

  void _startCapeTimer() {
    if (_paused) return;
    _capeTimer ??= Timer.periodic(_capeInterval, (_) => unawaited(_loadCape()));
  }

  Future<void> _loadCape() async {
    capeLoading = true;
    _ping();
    try {
      capeScale ??= await colorScale(productCode: 0, moment: 'CAPE');
      final f = await fetchHrrrField(capeField);
      if (_disposed) return;
      if (f == null) {
        capeError = 'no recent HRRR run';
      } else {
        cape = f;
        capeError = null;
      }
      _ping();
    } catch (e) {
      if (_disposed) return;
      capeError = e.toString();
      _ping();
    } finally {
      if (!_disposed) {
        capeLoading = false;
        _ping();
      }
    }
  }

  // ---------------------------------------------------------- lightning ----

  final _blitz = BlitzortungClient();
  final _glm = GlmClient();
  final List<Strike> strikes = [];
  LightningSource lightning = LightningSource.off;
  StreamSubscription<Strike>? _strikeSub;
  StreamSubscription<Strike>? _glmSub;
  Timer? _strikeTimer;
  bool _strikesDirty = false;

  bool get showLightning => lightning != LightningSource.off;

  /// Where the panes are looking, so the strike cap drops far-off strikes
  /// first. Set by the workspace as the camera moves; no repaint needed.
  LatLng? viewCenter;

  void setLightning(LightningSource src) {
    lightning = src;
    _ping();
    if (src == LightningSource.off) {
      _blitz.stop();
      _glm.stop();
      _strikeTimer?.cancel();
      _strikeTimer = null;
      strikes.clear();
      return;
    }
    // Hidden: remember the choice, and [resume] connects.
    if (_paused) return;
    _startLightning(src);
  }

  void _startLightning(LightningSource src) {
    if (src.usesBlitzortung) {
      _blitz.start();
      _strikeSub ??= _blitz.strikes.listen((s) {
        strikes.add(s);
        _strikesDirty = true;
      });
    } else {
      _blitz.stop();
    }
    if (src.usesGlm) {
      _glm.start();
      _glmSub ??= _glm.strikes.listen((s) {
        strikes.add(s);
        _strikesDirty = true;
      });
    } else {
      _glm.stop();
    }

    // Repaint on a slow tick instead of per strike (tens per second).
    _strikeTimer ??= Timer.periodic(const Duration(seconds: 2), (_) {
      final dropped =
          pruneStrikes(strikes, now: DateTime.now(), focus: viewCenter);
      if (_strikesDirty || dropped > 0) {
        _strikesDirty = false;
        _ping();
      }
    });
  }

  // -------------------------------------------------------- volume cache ----

  /// Level 2 bytes, shared by every pane. This was per-pane, which was four
  /// copies of the same thing: the L2 products a 2x2 compares all read the
  /// same Archive II volume, so four linked panes on one site downloaded each
  /// 5-15 MB file four times over.
  ///
  /// The mosaic and Level 3 files sit beside them, so switching between the
  /// mosaic and a local radar re-uses what was already downloaded.
  final files = RadarFiles();

  /// Recent-scan listings, shared while in flight but not retained — they go
  /// stale as new volumes land.
  final _listings = Coalescer<List<String>>();

  Future<Uint8List> volume(String key, Future<Uint8List> Function() fetch) =>
      files.volumes.get(key, fetch);

  Uint8List? cachedVolume(String key) => files.volumes[key];

  /// An MRMS mosaic, downloaded once however often the view zooms out to it.
  Future<Uint8List> mosaic(String key, Future<Uint8List> Function() fetch) =>
      files.mosaics.get(key, fetch);

  /// A Level 3 file, downloaded once however often the view comes back to it.
  Future<Uint8List> level3(String key, Future<Uint8List> Function() fetch) =>
      files.level3.get(key, fetch);

  Future<List<String>> listing(
    String key,
    Future<List<String>> Function() fetch,
  ) =>
      _listings.run(key, fetch);

  // ------------------------------------------------------------- layers ----

  Basemap basemap = basemaps[0];
  bool showKey = true;

  /// Where we are, if we found out. Shared: it is a property of the user, not
  /// of a pane, and every pane draws the same marker for it.
  LatLng? myLocation;

  void setMyLocation(LatLng p) {
    myLocation = p;
    _ping();
  }

  /// Live location for chasing. While it is on, its fixes are [myLocation]
  /// too, so the sounding and anything else that asks where you are gets the
  /// current answer rather than the one from startup.
  final LiveTracker live;

  void _onLive() {
    final fix = live.track.fix;
    if (fix != null) myLocation = fix.position;
    _ping();
  }

  /// Bumped when a `.pal` is imported, so every pane's colour key rebuilds.
  int paletteGeneration = 0;

  void setBasemap(Basemap b) {
    basemap = b;
    _ping();
  }

  void toggleKey() {
    showKey = !showKey;
    _ping();
  }

  void bumpPalette() {
    paletteGeneration++;
    _ping();
  }

  // ------------------------------------------------------------ addons ----

  /// Every addon found, enabled or not — the addon manager lists them all.
  List<Addon> addons = const [];

  /// Files in the addons folder that could not be read as addons, by path.
  Map<String, String> addonErrors = const {};

  /// Problems that span addons (two defining one site), shown with them.
  List<String> addonConflicts = const [];

  AddonSettings _addonSettings = AddonSettings();

  /// Where addons and their settings live. Null until [reloadAddons] is first
  /// called, which the workspace does at startup — so a [WorkspaceState]
  /// built in a test never touches the real config folder.
  Directory? _addonDir;
  File? _addonSettingsFile;

  List<NexradSite> _radarSites = mergeSites(const []);

  /// Every radar the app can show: the built-in list, with enabled addons'
  /// sites added and any they re-define swapped in.
  List<NexradSite> get radarSites => _radarSites;

  /// The site with id [icao] as currently defined, or null.
  NexradSite? siteById(String icao) {
    for (final s in _radarSites) {
      if (s.icao == icao) return s;
    }
    return null;
  }

  bool isAddonEnabled(Addon a) => _addonSettings.isEnabled(a);

  Iterable<Addon> get activeAddons => addons.where(isAddonEnabled);

  Directory? get addonFolder => _addonDir;

  /// (Re)read the addons folder. Called at startup and from the addon
  /// manager; safe to call again at any time.
  void reloadAddons({Directory? dir, File? settings}) {
    if (dir != null) _addonDir = dir;
    if (settings != null) _addonSettingsFile = settings;
    final d = _addonDir;
    if (d == null) return;
    final f = _addonSettingsFile;
    if (f != null) _addonSettings = AddonSettings.load(f);
    final result = loadAddons(d);
    addons = result.addons;
    addonErrors = result.errors;
    // A reload is how edited files are picked up, so nothing fetched from the
    // old versions survives it.
    overlayShapes.clear();
    overlayErrors.clear();
    _timedShapes.clear();
    _timedFailedAt.clear();
    _applyAddons();
  }

  /// Seam for tests, which hand in addons without a folder.
  @visibleForTesting
  void setAddons(List<Addon> list, {AddonSettings? settings}) {
    addons = list;
    addonErrors = const {};
    if (settings != null) _addonSettings = settings;
    _applyAddons();
  }

  void setAddonEnabled(Addon a, bool on) {
    _addonSettings.setEnabled(a, on);
    _saveAddonSettings();
    _applyAddons();
  }

  void _saveAddonSettings() {
    final f = _addonSettingsFile;
    if (f != null) _addonSettings.save(f);
  }

  /// Rebuild everything derived from the enabled addons, and fetch what the
  /// visible overlays need.
  void _applyAddons() {
    final active = activeAddons.toList();
    addonConflicts = siteCollisions(active);
    _radarSites = mergeSites([for (final a in active) ...a.sites]);
    overlays = [for (final a in active) ...a.overlays];
    placeGroups = [for (final a in active) ...a.places];
    themes = [for (final a in active) ...a.themes];
    addonPalettes = [for (final a in active) ...a.palettes];
    siteGeneration++;
    // Drop shapes, timers and errors for overlays no longer present.
    final keys = {for (final o in overlays) o.key};
    overlayShapes.removeWhere((k, _) => !keys.contains(k));
    overlayErrors.removeWhere((k, _) => !keys.contains(k));
    _timedShapes.removeWhere((k, _) => !keys.contains(k));
    for (final k in _overlayTimers.keys.toList()) {
      if (!keys.contains(k)) _overlayTimers.remove(k)?.cancel();
    }
    for (final o in overlays) {
      _syncOverlay(o);
    }
    _ping();
  }

  /// Bumped whenever the site list changes, so the panes' cached site dots
  /// and anything else built from [radarSites] knows to rebuild.
  int siteGeneration = 0;

  // ------------------------------------------------------ addon layers ----

  List<AddonOverlay> overlays = const [];
  List<PlaceGroup> placeGroups = const [];

  /// `.pal` files from enabled addons, for the colour-table menu.
  List<String> addonPalettes = const [];

  /// Parsed GeoJSON per overlay key. Shared: four panes draw one overlay
  /// from one fetch, the same as the alerts.
  final Map<String, GeoShapes> overlayShapes = {};

  /// Why an overlay that is switched on is not showing, by key.
  final Map<String, String> overlayErrors = {};

  final Map<String, Timer> _overlayTimers = {};
  final Set<String> _overlayLoading = {};

  bool isLayerOn(String key, {required bool byDefault}) =>
      _addonSettings.layers[key] ?? byDefault;

  bool overlayOn(AddonOverlay o) =>
      isLayerOn(o.key, byDefault: o.visibleByDefault);

  bool placesOn(PlaceGroup g) =>
      isLayerOn(g.key, byDefault: g.visibleByDefault);

  void toggleOverlay(AddonOverlay o) {
    _addonSettings.layers[o.key] = !overlayOn(o);
    _saveAddonSettings();
    _syncOverlay(o);
    _ping();
  }

  void togglePlaces(PlaceGroup g) {
    _addonSettings.layers[g.key] = !placesOn(g);
    _saveAddonSettings();
    _ping();
  }

  /// Start or stop what [o] needs: its first fetch when switched on, its
  /// refresh timer while on, nothing at all while off.
  void _syncOverlay(AddonOverlay o) {
    if (o.kind != OverlayKind.geojson) return;
    final on = overlayOn(o);
    if (!on) {
      _overlayTimers.remove(o.key)?.cancel();
      return;
    }
    if (!overlayShapes.containsKey(o.key)) unawaited(_loadOverlay(o));
    if (o.url != null && o.refreshMinutes > 0 && !_paused) {
      _overlayTimers[o.key] ??= Timer.periodic(
        Duration(minutes: math.max(1, o.refreshMinutes)),
        (_) {
          // A timed layer in replay is showing the past, which does not
          // change; its live picture is fetched again on the way back.
          if (o.timed && historyTime != null) return;
          unawaited(_loadOverlay(o));
        },
      );
    }
  }

  /// Seam for tests: what overlay GeoJSON is fetched with. Null is a fresh
  /// client per request.
  @visibleForTesting
  http.Client? overlayClient;

  /// The text of a GeoJSON overlay: inline, from its file, or fetched from
  /// [url] — the overlay's own, with any time tokens already filled in.
  Future<GeoShapes> _fetchShapes(AddonOverlay o, String? url) async {
    final String text;
    if (o.inline != null) {
      text = o.inline!;
    } else if (o.file != null) {
      text = await File(o.file!).readAsString();
    } else {
      final c = overlayClient ?? http.Client();
      try {
        final resp = await c
            .get(Uri.parse(url!), headers: userAgentHeader)
            .timeout(const Duration(seconds: 20));
        if (resp.statusCode != 200) {
          throw Exception('HTTP ${resp.statusCode}');
        }
        text = resp.body;
      } finally {
        if (overlayClient == null) c.close();
      }
    }
    // Off the UI thread: a live feed can be megabytes, and it is parsed
    // again on every refresh while someone is watching the map.
    return compute(
      _parseOverlay,
      (text, o.labelKey, o.simplifyMeters / 111320.0),
    );
  }

  /// Fetch and parse one GeoJSON overlay as it is now.
  Future<void> _loadOverlay(AddonOverlay o) async {
    if (!_overlayLoading.add(o.key)) return;
    try {
      final shapes = await _fetchShapes(o, o.urlAt(DateTime.now()));
      if (_disposed) return;
      overlayShapes[o.key] = shapes;
      overlayErrors.remove(o.key);
      _ping();
    } catch (e) {
      if (_disposed) return;
      // Keep the last good shapes; a refresh that fails should not blank a
      // layer that was showing a moment ago.
      overlayErrors[o.key] = e is FormatException ? e.message : '$e';
      _ping();
    } finally {
      _overlayLoading.remove(o.key);
    }
  }

  // ----------------------------------------------- overlays in replay ----

  /// GeoJSON a timed overlay returned for moments in replay, by overlay key
  /// and then by the URL asked for, least recently shown first.
  ///
  /// A replay loop steps through the same few scans again and again, so each
  /// is fetched once and then drawn from here; [_timedKeep] per layer is a
  /// long loop's worth without holding a storm's whole afternoon of a heavy
  /// feed in memory.
  final Map<String, Map<String, ({DateTime at, GeoShapes shapes})>>
      _timedShapes = {};
  final Set<String> _timedLoading = {};
  final Map<String, DateTime> _timedFailedAt = {};
  static const _timedKeep = 12;

  /// The most requests one timed layer has out at once. A pane asks again
  /// on its next redraw, so one left out is only late.
  static const _timedConcurrent = 3;

  /// What a GeoJSON overlay draws in a pane whose scan on screen is
  /// [frameTime].
  ///
  /// Live, and for any layer without a time token, that is the one shared
  /// fetch in [overlayShapes]. A timed layer in replay asks its server for
  /// the scan's own minute instead, so lightning or reports line up with the
  /// radar beside them. Until that arrives the nearest moment already held
  /// is drawn, so a loop does not blink; with nothing held, nothing — the
  /// live picture over a 2013 storm would be wrong, not merely late.
  ///
  /// Called while panes build: it may start a fetch, but never notifies
  /// before returning.
  GeoShapes? overlayShapesAt(AddonOverlay o, {DateTime? frameTime}) {
    final replay = historyTime;
    if (!o.timed || replay == null || o.url == null) {
      return overlayShapes[o.key];
    }
    final at = o.tokenTime(DateTime.now(), replay: frameTime ?? replay);
    final url = o.urlAt(DateTime.now(), replay: at)!;
    final held = _timedShapes[o.key];
    final hit = held?.remove(url);
    if (hit != null) {
      held![url] = hit; // most recently shown goes last
      return hit.shapes;
    }
    _requestTimed(o, url, at);
    if (held == null || held.isEmpty) return null;
    var best = held.values.first;
    for (final e in held.values) {
      if (e.at.difference(at).abs() < best.at.difference(at).abs()) best = e;
    }
    return best.shapes;
  }

  void _requestTimed(AddonOverlay o, String url, DateTime at) {
    if (_disposed) return;
    final k = '${o.key} $url';
    if (_timedLoading.contains(k)) return;
    final failed = _timedFailedAt[k];
    // Panes ask on every redraw; a server that said no is not asked again
    // three times a second.
    if (failed != null &&
        DateTime.now().difference(failed) < const Duration(minutes: 1)) {
      return;
    }
    final prefix = '${o.key} ';
    if (_timedLoading.where((x) => x.startsWith(prefix)).length >=
        _timedConcurrent) {
      return;
    }
    _timedLoading.add(k);
    unawaited(_loadTimed(o, url, at, k));
  }

  Future<void> _loadTimed(
    AddonOverlay o,
    String url,
    DateTime at,
    String k,
  ) async {
    // Past the build that asked: nothing below may notify inside it.
    await Future<void>.delayed(Duration.zero);
    try {
      final shapes = await _fetchShapes(o, url);
      if (_disposed) return;
      final held = _timedShapes.putIfAbsent(o.key, () => {});
      held.remove(url);
      held[url] = (at: at, shapes: shapes);
      while (held.length > _timedKeep) {
        held.remove(held.keys.first);
      }
      _timedFailedAt.remove(k);
      overlayErrors.remove(o.key);
      _ping();
    } catch (e) {
      if (_disposed) return;
      _timedFailedAt[k] = DateTime.now();
      overlayErrors[o.key] = e is FormatException ? e.message : '$e';
      _ping();
    } finally {
      _timedLoading.remove(k);
    }
  }

  // ------------------------------------------------------------ themes ----

  List<ThemeSpec> themes = const [];

  /// The theme in use, or null for the built-in look. A theme whose addon
  /// has been switched off or removed reads as null, so the app falls back
  /// rather than holding colours nobody can switch away from.
  ThemeSpec? get theme {
    final key = _addonSettings.theme;
    if (key == null) return null;
    for (final t in themes) {
      if (t.key == key) return t;
    }
    return null;
  }

  void setTheme(ThemeSpec? t) {
    _addonSettings.theme = t?.key;
    _saveAddonSettings();
    if (t?.basemap != null) {
      for (final b in basemaps) {
        if (b.label.toLowerCase() == t!.basemap!.toLowerCase()) basemap = b;
      }
    }
    _ping();
  }

  // -------------------------------------------------------------- time ----

  /// Historical replay. Shared, because panes showing the same storm at
  /// different times is never what anyone means.
  DateTime? historyTime;

  void setHistoryTime(DateTime? t) {
    final wasReplay = historyTime != null;
    historyTime = t;
    if (wasReplay && t == null) {
      // Back to live: timed layers ask for now again rather than showing
      // whatever "now" was when replay started.
      for (final o in overlays) {
        if (o.kind == OverlayKind.geojson && o.timed && overlayOn(o)) {
          unawaited(_loadOverlay(o));
        }
      }
    }
    _ping();
  }

  // --------------------------------------------------------- animation ----

  /// The animation clock. Panes clamp this to their own frame list rather
  /// than each running a timer, so reflectivity and velocity stay on the
  /// same volume as the loop plays.
  int frameIndex = 0;
  bool playing = false;

  /// How many frames to load per pane. 1 = just the latest scan (default,
  /// fastest); more enables the loop.
  int frameCount = 1;

  Timer? _animTimer;

  /// How many frames each pane actually managed to load. Products cap out
  /// differently — MRMS at 6, Level 2 at 4 — so the loop runs over the
  /// longest of them and short panes hold on their last frame.
  final Map<int, int> _loaded = {};

  int get loopLength {
    var n = 0;
    for (final v in _loaded.values) {
      if (v > n) n = v;
    }
    return n;
  }

  void reportFrames(int paneId, int n) {
    if (_loaded[paneId] == n) return;
    _loaded[paneId] = n;
    if (frameIndex >= loopLength) frameIndex = loopLength - 1;
    _ping();
  }

  void forgetPane(int paneId) {
    if (_loaded.remove(paneId) != null) _ping();
  }

  void _tick() {
    if (!playing) return;
    final n = loopLength;
    if (n < 2) return;
    // Dwell on the newest frame for a few ticks before looping.
    frameIndex = frameIndex >= n - 1 + 3 ? 0 : frameIndex + 1;
    _ping();
  }

  void togglePlay() {
    playing = !playing;
    _ping();
  }

  void setFrameIndex(int i) {
    final n = loopLength;
    if (n == 0) return;
    frameIndex = i.clamp(0, n - 1);
    playing = false;
    _ping();
  }

  void step(int delta) {
    final n = loopLength;
    if (n == 0) return;
    playing = false;
    frameIndex = (frameIndex.clamp(0, n - 1) + delta) % n;
    if (frameIndex < 0) frameIndex += n;
    _ping();
  }

  /// Set the loop length. Returns true if it changed, meaning panes need to
  /// reload — the caller does that, since only it knows the panes.
  bool setFrameCount(int n) {
    if (frameCount == n) return false;
    frameCount = n;
    playing = n > 1;
    _ping();
    return true;
  }

  // ------------------------------------------------------------- panes ----

  /// Whether panning one pane pans the rest, and whether choosing a radar
  /// site applies to every pane. Both default on: the reason to open four
  /// panes is almost always one storm in four products, and un-linking is
  /// there for the times it isn't.
  bool linkViews = true;
  bool linkSite = true;

  /// Whether a radar picked in one pane should reach the others.
  ///
  /// Site follows the view. Panes that are not panning together are not
  /// looking at the same weather, so dragging them onto a different radar is
  /// as likely to throw away the view someone set up as to help — and a pane
  /// moved to a radar that cannot see where it is pointed shows nothing at
  /// all. Unlinking the views therefore unlinks the sites with them, and
  /// [linkSite] becomes the finer control for the case where the views *are*
  /// linked but each pane should keep its own radar — two radars on one
  /// storm, for comparing coverage.
  bool get propagatesSite => linkViews && linkSite;

  /// Whether the elevation cut is shared. Tied to the views because a tilt is
  /// part of *where* a pane is looking, not what it is measuring: linked
  /// panes comparing reflectivity against velocity have to be cutting the
  /// storm at the same height or the comparison says nothing. The product is
  /// the one thing linked panes are meant to differ on.
  bool get propagatesTilt => linkViews;

  /// Whether a command issued in one pane should reach the rest of the group.
  ///
  /// Isolation is symmetric: a pane out of the group neither follows the
  /// others nor drives them. Getting only half of that gave a control that
  /// looked broken from one side — an isolated pane ignored everyone else's
  /// radar changes but still forced its own onto them.
  static bool reachesGroup({
    required bool sourceIsolated,
    required bool linked,
  }) =>
      linked && !sourceIsolated;

  void setLinkViews(bool v) {
    linkViews = v;
    _ping();
  }

  void setLinkSite(bool v) {
    linkSite = v;
    _ping();
  }

  PaneLayout layout = PaneLayout.single;

  void setLayout(PaneLayout l) {
    layout = l;
    _ping();
  }

  @override
  void dispose() {
    _disposed = true;
    live.removeListener(_onLive);
    live.dispose();
    _alertTimer?.cancel();
    _obsTimer?.cancel();
    _capeTimer?.cancel();
    _animTimer?.cancel();
    _refreshTimer?.cancel();
    _strikeTimer?.cancel();
    _strikeSub?.cancel();
    _glmSub?.cancel();
    _blitz.stop();
    _glm.stop();
    for (final t in _overlayTimers.values) {
      t.cancel();
    }
    super.dispose();
  }
}

/// Top level, so [compute] sends it nothing but the text.
GeoShapes _parseOverlay((String, String?, double) job) {
  final (text, labelKey, tolerance) = job;
  return simplifyShapes(parseGeoJson(text, labelKey: labelKey), tolerance);
}
