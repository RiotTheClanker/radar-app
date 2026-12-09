/// What the workspace does while the app is hidden, and how a fresh alert
/// list replaces the old one.
///
/// State tests, no widgets. The alert source is injected so nothing reaches
/// the NWS.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:radar_app/data/alerts_fetcher.dart';
import 'package:radar_app/ui/workspace_state.dart';

WeatherAlert _watch(String id) => WeatherAlert(
      id: id,
      event: 'Tornado Watch',
      headline: '',
      description: '',
      severity: 'Severe',
      expires: null,
      polygons: [],
      zoneUrls: ['https://api.weather.gov/zones/county/OKC109'],
    );

const _ring = [LatLng(35, -98), LatLng(36, -98), LatLng(36, -97)];

/// Lets the microtasks and zero-delay timers behind an `await` run.
Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  group('in the background', () {
    test('nothing refreshes while paused, and coming back catches up', () async {
      var loads = 0;
      final ws = WorkspaceState(loadAlerts: () async {
        loads++;
        return const [];
      });
      var refreshes = 0;
      ws.onAutoRefresh = () => refreshes++;
      await _settle();
      expect(loads, 1, reason: 'the constructor loads once');

      ws.pause();
      expect(ws.paused, isTrue);
      ws.pause(); // twice is harmless
      await _settle();
      expect(refreshes, 0);
      expect(loads, 1);

      ws.resume();
      await _settle();
      expect(ws.paused, isFalse);
      expect(refreshes, 1, reason: 'the radar is checked at once on return');
      expect(loads, 2, reason: 'and so are the alerts');

      ws.resume(); // twice is harmless
      await _settle();
      expect(refreshes, 1);
      expect(loads, 2);
      ws.dispose();
    });

    test('the loop stops advancing while paused', () async {
      final ws = WorkspaceState(loadAlerts: () async => const []);
      ws.reportFrames(0, 4);
      ws.togglePlay();
      ws.pause();
      final at = ws.frameIndex;
      // Longer than two ticks of the 350 ms animation clock.
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(ws.frameIndex, at);

      ws.resume();
      await Future<void>.delayed(const Duration(milliseconds: 800));
      expect(ws.frameIndex, isNot(at));
      ws.dispose();
    });

    test('dispose after pause cancels cleanly', () async {
      final ws = WorkspaceState(loadAlerts: () async => const []);
      ws.pause();
      ws.dispose();
      ws.resume(); // ignored once disposed
      expect(ws.paused, isTrue);
    });
  });

  group('alert refresh', () {
    test('first list shows at once, later lists arrive with their outlines',
        () async {
      var batch = 0;
      var gate = Completer<void>();
      final ws = WorkspaceState(
        loadAlerts: () async => [_watch('a${batch++}')],
        resolveOutlines: (alerts) async {
          await gate.future;
          for (final a in alerts) {
            a.polygons.add(_ring);
          }
        },
      );
      ws.alertLayers.add(AlertCategory.watch);
      await _settle();

      // First load: listed straight away, outline still on its way.
      expect(ws.alerts.single.id, 'a0');
      gate.complete();
      await _settle();
      expect(ws.alerts.single.hasPolygon, isTrue);

      // A refresh: until its outlines are built, the map keeps the old list
      // with its shapes, rather than a new list with none.
      gate = Completer<void>();
      final done = ws.refreshAlerts();
      await _settle();
      expect(ws.alerts.single.id, 'a0');
      expect(ws.alerts.single.hasPolygon, isTrue);

      gate.complete();
      await done;
      expect(ws.alerts.single.id, 'a1');
      expect(ws.alerts.single.hasPolygon, isTrue);
      ws.dispose();
    });

    test('an unchanged list is kept as it is, outlines and all', () async {
      var resolves = 0;
      final ws = WorkspaceState(
        loadAlerts: () async => [_watch('same')],
        resolveOutlines: (alerts) async {
          resolves++;
          for (final a in alerts) {
            a.polygons.add(_ring);
          }
        },
      );
      ws.alertLayers.add(AlertCategory.watch);
      await _settle();
      await ws.resolveAlertOutlines();
      final first = ws.alerts;
      final before = resolves;
      var notified = 0;
      ws.addListener(() => notified++);

      await ws.refreshAlerts();
      expect(identical(ws.alerts, first), isTrue);
      expect(resolves, before, reason: 'no zone lookups for nothing new');
      expect(notified, 0, reason: 'and no repaint');
      ws.dispose();
    });

    test('a failed refresh keeps the last good list and says why', () async {
      var fail = false;
      final ws = WorkspaceState(
        loadAlerts: () async {
          if (fail) throw Exception('HTTP 503');
          return [_watch('a')];
        },
        resolveOutlines: (_) async {},
      );
      await _settle();
      fail = true;
      await ws.refreshAlerts();
      expect(ws.alerts.single.id, 'a');
      expect(ws.alertError, contains('503'));
      ws.dispose();
    });
  });
}
