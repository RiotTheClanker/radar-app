/// Active NWS alerts from api.weather.gov (free, no key).
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui';

import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'identity.dart';
import 'timed_get.dart';

/// How urgent an alert is, which is also how it gets drawn.
///
/// The NWS does not label this directly, but its event names are strictly
/// conventional: every product ends in Warning, Watch, Advisory or Statement.
enum AlertCategory {
  /// Happening or imminent. Drawn solid, on by default.
  warning,

  /// Conditions are favourable but nothing is happening yet. A watch covers a
  /// large area for hours, so it is drawn faintly and is off by default.
  watch,

  /// Advisories and statements — the least pertinent of the three.
  advisory,
}

extension AlertCategoryLabel on AlertCategory {
  String get label => switch (this) {
        AlertCategory.warning => 'Warnings',
        AlertCategory.watch => 'Watches',
        AlertCategory.advisory => 'Advisories & statements',
      };
}

class WeatherAlert {
  final String id;
  final String event;
  final String headline;
  final String description;
  final String severity;
  final DateTime? expires;
  final List<List<LatLng>> polygons;

  /// Plain-English list of the counties or zones covered.
  final String areaDesc;

  /// API URLs of the zones this alert covers. County-issued alerts arrive
  /// with no drawn shape at all; these are what their outline has to be
  /// built from.
  final List<String> zoneUrls;

  WeatherAlert({
    required this.id,
    required this.event,
    required this.headline,
    required this.description,
    required this.severity,
    required this.expires,
    required this.polygons,
    this.areaDesc = '',
    this.zoneUrls = const [],
  });

  /// Warnings come with a drawn polygon; watches and advisories are issued
  /// for whole counties and usually arrive without one.
  bool get hasPolygon => polygons.isNotEmpty;

  AlertCategory get category => categoryOf(event);

  Color get color => switch (event) {
        'Tornado Warning' => const Color(0xFFFF2A2A),
        'Severe Thunderstorm Warning' => const Color(0xFFFFB300),
        'Flash Flood Warning' => const Color(0xFF00C853),
        'Flood Warning' => const Color(0xFF2E7D32),
        'Special Marine Warning' => const Color(0xFF00B0FF),
        'Snow Squall Warning' => const Color(0xFF80DEEA),
        'Extreme Wind Warning' => const Color(0xFFFF6D00),
        'Tornado Watch' => const Color(0xFFFF8A80),
        'Severe Thunderstorm Watch' => const Color(0xFFFFD54F),
        'Flash Flood Watch' => const Color(0xFF69F0AE),
        _ => switch (categoryOf(event)) {
            AlertCategory.warning => const Color(0xFFB388FF),
            AlertCategory.watch => const Color(0xFF9FA8DA),
            AlertCategory.advisory => const Color(0xFF90A4AE),
          },
      };
}

/// Classify by the last word of the event name, which the NWS keeps strictly
/// conventional across every product it issues.
AlertCategory categoryOf(String event) {
  final e = event.toLowerCase();
  if (e.endsWith('warning')) return AlertCategory.warning;
  if (e.endsWith('watch')) return AlertCategory.watch;
  return AlertCategory.advisory;
}

/// NWS asks for a descriptive User-Agent; requests without one get blocked.
const _headers = {
  ...userAgentHeader,
  'Accept': 'application/geo+json',
};

/// Fetch every active alert.
///
/// The URL is left exactly as the API wants it. An earlier attempt added
/// `&limit=500` to force pagination, but /alerts/active does not take that
/// parameter — only the /alerts archive endpoint does — and it answered 400,
/// which threw and left the map with no alerts at all. If the response does
/// carry a cursor it is followed, and if it does not that is the whole set.
Future<List<WeatherAlert>> fetchActiveAlerts({int maxPages = 6}) async {
  var url = 'https://api.weather.gov/alerts/active?status=actual';
  final all = <WeatherAlert>[];
  final seen = <String>{};

  for (var page = 0; page < maxPages; page++) {
    final resp = await timedGet(Uri.parse(url), headers: _headers);
    if (resp.statusCode != 200) {
      if (page == 0) {
        throw Exception('alerts fetch failed: HTTP ${resp.statusCode}');
      }
      break; // keep what we already have
    }
    // A page is megabytes of JSON once a minute; decoding it on the UI
    // thread froze the map for tens of milliseconds every poll.
    final body = resp.body;
    final (alerts, next) = await Isolate.run(() => _parsePage(body));
    for (final a in alerts) {
      // Only de-duplicate on a real id. Keying on an empty one would fold
      // every id-less alert into a single entry.
      if (a.id.isEmpty || seen.add(a.id)) all.add(a);
    }
    if (next == null || next == url) break;
    url = next;
  }
  return all;
}

(List<WeatherAlert>, String?) _parsePage(String body) =>
    (parseAlerts(body), nextPageUrl(body));

/// The cursor for the next page, or null at the end.
String? nextPageUrl(String body) {
  // The body is not always JSON — a gateway error page will arrive here too,
  // and throwing would lose the pages already fetched.
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final pagination = decoded['pagination'];
  if (pagination is! Map) return null;
  final next = pagination['next'];
  return (next is String && next.isNotEmpty) ? next : null;
}

/// Zone outlines, keyed by API URL. Zone geography does not change, so this
/// only ever grows and a refresh costs nothing for zones already seen.
final Map<String, List<List<LatLng>>> _zoneCache = {};

/// Give county-issued alerts an outline to draw.
///
/// A watch covers dozens of counties and carries no polygon of its own, so
/// without this it can only ever be listed, never shown on the map. Zones are
/// fetched once each and cached; [maxFetches] bounds a cold start, and
/// anything that fails just leaves that alert list-only.
Future<void> resolveZoneOutlines(
  List<WeatherAlert> alerts, {
  int maxFetches = 240,
}) async {
  final wanted = <String>{};
  for (final a in alerts) {
    if (a.hasPolygon) continue;
    for (final z in a.zoneUrls) {
      if (!_zoneCache.containsKey(z)) wanted.add(z);
    }
  }

  for (final batch in _chunks(wanted.take(maxFetches).toList(), 12)) {
    await Future.wait([for (final z in batch) _fetchZone(z)]);
  }

  for (final a in alerts) {
    if (a.hasPolygon) continue;
    for (final z in a.zoneUrls) {
      final rings = _zoneCache[z];
      if (rings != null) a.polygons.addAll(rings);
    }
  }
}

Iterable<List<T>> _chunks<T>(List<T> list, int size) sync* {
  for (var i = 0; i < list.length; i += size) {
    yield list.sublist(i, math.min(i + size, list.length));
  }
}

Future<void> _fetchZone(String url) async {
  try {
    final resp = await http
        .get(Uri.parse(url), headers: _headers)
        .timeout(const Duration(seconds: 12));
    if (resp.statusCode != 200) {
      _zoneCache[url] = const []; // remember the miss, do not retry forever
      return;
    }
    final body = resp.body;
    _zoneCache[url] = await Isolate.run(() => zoneRings(body));
  } catch (_) {
    _zoneCache[url] = const [];
  }
}

/// How far, in degrees, a county outline may be moved to drop points from
/// it: about 50 m, under a pixel until zoom 11.
///
/// The NWS zone shapes are surveyed boundaries, thousands of points a county,
/// and a watch covers dozens of counties. The map projects and simplifies
/// every point again whenever the alert set changes and at each new zoom
/// level, on the UI thread; that was the 100-200 ms stalls on a desktop.
const zoneToleranceDeg = 0.0005;

/// A zone document's outer rings, thinned to [zoneToleranceDeg]. Runs in a
/// background isolate.
List<List<LatLng>> zoneRings(String body) => [
      for (final r in ringsOfFeature(jsonDecode(body)))
        simplifyRing(r, zoneToleranceDeg),
    ];

/// [ring] with points dropped that lie within [tolerance] degrees of the
/// line through their neighbours (Douglas-Peucker). The first and last points
/// are kept, so a closed ring stays closed; a ring too small to thin is
/// returned as it is.
List<LatLng> simplifyRing(List<LatLng> ring, double tolerance) {
  if (ring.length <= 4 || tolerance <= 0) return ring;
  final keep = List<bool>.filled(ring.length, false);
  keep[0] = keep[ring.length - 1] = true;
  final tol2 = tolerance * tolerance;
  final stack = <(int, int)>[(0, ring.length - 1)];
  while (stack.isNotEmpty) {
    final (a, b) = stack.removeLast();
    if (b - a < 2) continue;
    final ax = ring[a].longitude, ay = ring[a].latitude;
    final dx = ring[b].longitude - ax, dy = ring[b].latitude - ay;
    final len2 = dx * dx + dy * dy;
    var worst = -1.0;
    var at = -1;
    for (var i = a + 1; i < b; i++) {
      final px = ring[i].longitude - ax, py = ring[i].latitude - ay;
      double d2;
      if (len2 == 0) {
        d2 = px * px + py * py;
      } else {
        final t = ((px * dx + py * dy) / len2).clamp(0.0, 1.0);
        final ex = px - t * dx, ey = py - t * dy;
        d2 = ex * ex + ey * ey;
      }
      if (d2 > worst) {
        worst = d2;
        at = i;
      }
    }
    if (worst > tol2) {
      keep[at] = true;
      stack
        ..add((a, at))
        ..add((at, b));
    }
  }
  final out = [
    for (var i = 0; i < ring.length; i++)
      if (keep[i]) ring[i],
  ];
  // A ring needs at least a triangle and its closing point to be drawn.
  return out.length >= 4 ? out : ring;
}

/// Outer rings of a GeoJSON Feature's Polygon or MultiPolygon geometry.
List<List<LatLng>> ringsOfFeature(Object? decoded) {
  if (decoded is! Map) return const [];
  final geom = decoded['geometry'];
  if (geom is! Map) return const [];
  final coords = geom['coordinates'];
  if (coords is! List || coords.isEmpty) return const [];

  List<LatLng> ring(List r) => [
        for (final c in r)
          if (c is List && c.length >= 2)
            LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()),
      ];

  if (geom['type'] == 'Polygon') {
    return [ring(coords[0] as List)];
  }
  if (geom['type'] == 'MultiPolygon') {
    return [for (final p in coords) ring((p as List)[0] as List)];
  }
  return const [];
}

/// Parse an alerts GeoJSON document.
///
/// Alerts without a polygon are kept. They used to be dropped, which silently
/// threw away nearly every watch and advisory: those are issued for lists of
/// counties rather than as drawn polygons, so they have no geometry at all.
/// They cannot go on the map, but they can be listed.
List<WeatherAlert> parseAlerts(String body) {
  final decoded = jsonDecode(body);
  if (decoded is! Map<String, dynamic>) return const [];
  final features = (decoded['features'] as List?) ?? [];

  final alerts = <WeatherAlert>[];
  for (final f in features) {
    if (f is! Map) continue;
    final props = f['properties'];
    if (props is! Map) continue;

    final polygons = <List<LatLng>>[];
    void addRing(List ring) {
      polygons.add([
        for (final c in ring)
          LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()),
      ]);
    }

    final geom = f['geometry'];
    if (geom is Map) {
      final coords = geom['coordinates'];
      if (coords is List && coords.isNotEmpty) {
        if (geom['type'] == 'Polygon') {
          addRing(coords[0] as List);
        } else if (geom['type'] == 'MultiPolygon') {
          for (final poly in coords) {
            addRing((poly as List)[0] as List);
          }
        }
      }
    }

    alerts.add(WeatherAlert(
      id: (props['id'] ?? f['id'] ?? '').toString(),
      event: (props['event'] ?? 'Alert').toString(),
      headline: (props['headline'] ?? '').toString(),
      description: (props['description'] ?? '').toString(),
      severity: (props['severity'] ?? '').toString(),
      expires: DateTime.tryParse(props['expires']?.toString() ?? ''),
      polygons: polygons,
      areaDesc: (props['areaDesc'] ?? '').toString(),
      zoneUrls: [
        for (final z in (props['affectedZones'] as List?) ?? const [])
          z.toString(),
      ],
    ));
  }
  return alerts;
}
