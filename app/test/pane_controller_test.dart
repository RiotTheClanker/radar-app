/// Tests for a pane's state machine, with no widget tree at all.
///
/// That is the point of the split: before [PaneController] existed, every one
/// of these needed `pumpWidget` and a live map, because the state lived in a
/// `State`. Now the pane's logic can be driven directly.
///
/// Kept off the network — anything that reaches `loadFrames` (setProduct,
/// setTilt, setFrameCount, syncTo, toggleTracks) talks to NOAA,
/// so what is covered here is the surrounding state machine.
library;

import 'dart:typed_data';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:radar_app/data/nexrad_sites.g.dart';
import 'package:radar_app/data/storm_motion.dart';
import 'package:radar_app/src/rust/api/radar.dart';
import 'package:radar_app/state/pane_controller.dart';
import 'package:radar_app/ui/pane_models.dart';
import 'package:radar_app/ui/workspace_state.dart';

void main() {
  late WorkspaceState shared;
  late PaneController c;
  var notifications = 0;
  var changed = 0;

  setUp(() {
    shared = WorkspaceState();
    c = PaneController(
      paneId: 0,
      shared: shared,
      site: nexradSites.firstWhere((s) => s.icao == 'KTLX'),
      product: productRef,
      tilt: 0,
    );
    notifications = 0;
    changed = 0;
    c.addListener(() => notifications++);
    c.onChanged = () => changed++;
  });

  tearDown(() {
    c.dispose();
    shared.dispose();
  });

  test('opens on what it was constructed with', () {
    expect(c.site.icao, 'KTLX');
    expect(identical(c.product, productRef), isTrue);
    expect(c.tilt, 0);
    expect(c.frames, isEmpty);
    expect(c.loading, isFalse);
    expect(c.error, isNull);
  });

  group('auto refresh', () {
    /// The refresh clock reaches every pane, including ones still waiting for
    /// geolocation to settle. Those have no frames and no error, and firing a
    /// load into them would fetch the fallback site's data only to throw it
    /// away when the real site arrives — invariant 11, from the other side.
    test('a pane that has never loaded is left alone', () async {
      expect(c.frames, isEmpty);
      expect(c.error, isNull);
      await c.refreshForNewData();
      expect(c.loading, isFalse, reason: 'must not have started a fetch');
      expect(c.frames, isEmpty);
      expect(c.error, isNull);
    });

    // The replay guard (`historyTime != null`) is deliberately not tested
    // here. With no frames loaded the later "never loaded" guard returns
    // early too, so such a test passes whether or not the replay guard
    // exists — it would assert nothing. Reaching it honestly needs a pane
    // with frames, which needs the network.

    /// The clock keeps ticking after a pane is gone; disposal has to be a
    /// hard stop rather than a load that lands on a dead controller.
    test('a disposed pane does not refresh', () async {
      final gone = PaneController(
        paneId: 3,
        shared: shared,
        site: nexradSites.firstWhere((s) => s.icao == 'KTLX'),
        product: productRef,
        tilt: 0,
      );
      gone.dispose();
      await gone.refreshForNewData();
      expect(gone.loading, isFalse);
    });
  });

  /// One clock for the workspace, not one per pane — four panes each running
  /// their own would drift apart and stagger their reloads.
  test('the workspace owns the refresh clock', () {
    expect(WorkspaceState.radarRefreshInterval.inSeconds, greaterThan(0));
    expect(
      WorkspaceState.radarRefreshInterval,
      lessThan(staleAfter),
      reason: 'a pane must be able to refresh before it is called stale',
    );
  });

  test('nothing is on by default', () {
    expect(c.cursorOn, isFalse);
    expect(c.tracksOn, isFalse);
    expect(c.measuringOn, isFalse);
    expect(c.isolated, isFalse);
  });

  test('no frames means no displayed frame, no time and not stale', () {
    expect(c.displayFrame, isNull);
    expect(c.frameTime, isNull);
    expect(c.dataAge, isNull);
    expect(c.isStale, isFalse);
    expect(c.shownFrame, 0);
    expect(c.elevationDeg, isNull);
  });

  test('collections handed out are read-only views', () {
    expect(c.frames.clear, throwsUnsupportedError);
    expect(c.measurePts.clear, throwsUnsupportedError);
    expect(c.stormTracks.clear, throwsUnsupportedError);
    expect(c.mesos.clear, throwsUnsupportedError);
  });

  test('re-selecting the product already shown does nothing', () {
    c.setProduct(productRef);
    expect(notifications, 0);
    expect(changed, 0);
  });

  test('re-selecting the current tilt does nothing', () {
    c.setTilt(0);
    expect(notifications, 0);
  });

  test('re-selecting the current site does nothing', () {
    c.selectSite(nexradSites.firstWhere((s) => s.icao == 'KTLX'));
    expect(notifications, 0);
  });

  group('measuring', () {
    test('collects two points then starts over on the third', () {
      c.toggleMeasure();
      expect(c.measuringOn, isTrue);
      c.addMeasurePoint(const LatLng(35, -97));
      c.addMeasurePoint(const LatLng(36, -98));
      expect(c.measurePts, hasLength(2));
      c.addMeasurePoint(const LatLng(37, -99));
      expect(c.measurePts, hasLength(1));
      expect(c.measurePts.single.latitude, 37);
    });

    test('switching the tool off clears the points', () {
      c.toggleMeasure();
      c.addMeasurePoint(const LatLng(35, -97));
      c.toggleMeasure();
      expect(c.measuringOn, isFalse);
      expect(c.measurePts, isEmpty);
    });
  });

  group('cursor', () {
    test('aiming while off does nothing', () async {
      await c.aimCursor(const LatLng(35, -97));
      expect(c.cursorPos, isNull);
    });

    test('switching off clears the readout and the pin', () {
      c.toggleCursor();
      expect(c.cursorOn, isTrue);
      c.toggleCursor();
      expect(c.cursorOn, isFalse);
      expect(c.cursorPos, isNull);
      expect(c.cursorSample, isNull);
      expect(c.cursorPinned, isFalse);
    });

    test('unpinning an unpinned cursor is a no-op', () {
      final before = notifications;
      c.unpinCursor();
      expect(notifications, before);
    });

    /// The engine session is opened per pane and read back by handle, so a
    /// pane with no frames must not open one at all — the generation guard in
    /// [PaneController.openCursorSession] counts on this early return, and
    /// without it a pane would sample a sweep it never opened.
    test('opening a session with nothing loaded does nothing', () async {
      c.toggleCursor();
      await c.openCursorSession();
      expect(c.frames, isEmpty);
      expect(c.cursorSample, isNull);
      expect(c.cursorSite, isNull);
      expect(c.error, isNull);
    });

    /// A closing pane hands its sweep back to the engine, so dispose now runs
    /// down the cursor session as well as the timers.
    test('disposing with the cursor on closes cleanly', () {
      final closing = PaneController(
        paneId: 2,
        shared: shared,
        site: nexradSites.firstWhere((s) => s.icao == 'KTLX'),
        product: productRef,
        tilt: 0,
      );
      closing.toggleCursor();
      expect(closing.cursorOn, isTrue);
      expect(closing.dispose, returnsNormally);
    });

    /// Two panes each own their cursor. This used to be true of the Dart state
    /// and false of the engine underneath it, which is the whole point of the
    /// per-pane session handle: switching the cursor on in a second pane took
    /// over the first pane's readout, so a reflectivity pane started showing
    /// velocity numbers under a reflectivity label.
    test('one pane switching its cursor on leaves the other alone', () {
      final other = PaneController(
        paneId: 1,
        shared: shared,
        site: nexradSites.firstWhere((s) => s.icao == 'KFWS'),
        product: productVel,
        tilt: 0,
      );
      addTearDown(other.dispose);

      c.toggleCursor();
      expect(c.cursorOn, isTrue);
      expect(other.cursorOn, isFalse);

      other.toggleCursor();
      expect(c.cursorOn, isTrue, reason: 'still on in the first pane');
      expect(other.cursorOn, isTrue);

      other.toggleCursor();
      expect(other.cursorOn, isFalse);
      expect(c.cursorOn, isTrue, reason: 'closing one must not close the other');
    });
  });

  /// The CAPE overlay is pinned to the geographic box it was rendered for,
  /// so whatever is outside that box is empty until the next render lands.
  /// Both bugs here showed up the same way: zoom out, and the layer either
  /// vanishes or keeps showing only where you used to be.
  group('the CAPE render box', () {
    /// It used to reuse the radar's box, which gives up when the pane has no
    /// frames. A model field says where storms could go, which is worth
    /// drawing precisely when there is nothing on the radar yet.
    test('is built even when the pane has no radar frames', () {
      c.viewport = () => const PaneViewport(
            north: 40, south: 35, east: -95, west: -100,
            zoom: 7, pixelWidth: 1000,
          );
      expect(c.frames, isEmpty);
      expect(c.capeBoxForTest, isNotNull,
          reason: 'an empty pane still has a viewport to draw a model into');
    });

    /// The radar box clips to the radar's own coverage. CAPE is a CONUS-wide
    /// field, and clipping it to one radar's circle blanked the map as soon
    /// as you zoomed past that circle.
    test('is not clipped to the radar site coverage', () {
      c.viewport = () => const PaneViewport(
            north: 49, south: 25, east: -67, west: -125,
            zoom: 4, pixelWidth: 1200,
          );
      final box = c.capeBoxForTest!;
      expect(box.n, greaterThan(49.0));
      expect(box.s, lessThan(25.0));
      expect(box.e, greaterThan(-67.0));
      expect(box.w, lessThan(-125.0));
    });

    /// A margin narrower than the viewport does not survive a zoom step out:
    /// the newly revealed edges are outside the rendered box and draw empty
    /// until the next render.
    test('renders well outside the viewport, so zooming out stays covered',
        () {
      c.viewport = () => const PaneViewport(
            north: 40, south: 35, east: -95, west: -100,
            zoom: 7, pixelWidth: 1000,
          );
      final box = c.capeBoxForTest!;
      expect((box.n - box.s) / 5.0, greaterThan(2.0),
          reason: 'a 2x zoom out must land inside what was already rendered');
      expect((box.e - box.w) / 5.0, greaterThan(2.0));
    });

    /// The field is on a 3 km grid, so rendering it at full screen density
    /// over a box two and a half times the viewport is work for detail the
    /// model never had.
    test('does not render finer than the model grid', () {
      c.viewport = () => const PaneViewport(
            north: 40, south: 35, east: -95, west: -100,
            zoom: 7, pixelWidth: 4000,
          );
      final box = c.capeBoxForTest!;
      expect(box.width, lessThanOrEqualTo(1200));
      expect(box.height, lessThanOrEqualTo(1200));
    });

    test('gives up cleanly when the map is not attached', () {
      c.viewport = () => null;
      expect(c.capeBoxForTest, isNull);
    });
  });

  group('clocks', () {
    test('a linked pane reads the shared clock', () {
      expect(c.isolated, isFalse);
      shared.setFrameCount(8);
      expect(c.frameCount, 8);
      expect(c.playing, shared.playing);
      expect(c.loopLength, shared.loopLength);
    });

    test('isolating carries the shared settings across', () {
      shared.setFrameCount(8);
      final wasPlaying = shared.playing;
      c.toggleIsolate();
      expect(c.isolated, isTrue);
      expect(c.frameCount, 8);
      expect(c.playing, wasPlaying);
    });

    test('an isolated pane stops following the shared clock', () {
      c.toggleIsolate();
      final mine = c.frameCount;
      shared.setFrameCount(12);
      expect(c.frameCount, mine, reason: 'isolated pane keeps its own count');
    });

    test('an isolated loop is only as long as the frames it holds', () {
      c.toggleIsolate();
      expect(c.loopLength, 0);
    });
  });

  test('the mosaic hand-over is off in a multi-pane layout', () {
    // No viewport hook either, so this must simply do nothing rather than
    // reach for a camera that is not there.
    c.maybeSwitchMosaic(multiPane: true);
    expect(identical(c.product, productRef), isTrue);
  });

  test('the hand-over reads zoom from a pane that has no width yet', () {
    // Pins the contract the widget's hook relies on: deciding the hand-over
    // must not need a pane width, because only rendering does — and that
    // checks for itself. Not a regression test for the widget; this drives
    // the controller directly and cannot see `_readViewport`.
    c.viewport = () => const PaneViewport(
          north: 36,
          south: 34,
          east: -96,
          west: -98,
          zoom: 5.0,
          pixelWidth: 0,
        );
    c.maybeSwitchMosaic(multiPane: false);
    expect(c.product.isMrms, isTrue);
  });

  test('with no viewport hook the hand-over stays put', () {
    expect(c.viewport, isNull);
    c.maybeSwitchMosaic(multiPane: false);
    expect(identical(c.product, productRef), isTrue);
  });

  test('a snapshot with nothing on screen returns no path', () {
    expect(c.saveFrameSnapshot(), isNull);
  });

  group('the area a loop covers', () {
    DisplayFrame frame(double n, double s, double e, double w) {
      final meta = RadarFrame(
        productCode: 0,
        productName: '',
        unit: '',
        siteLat: (n + s) / 2,
        siteLon: (e + w) / 2,
        timestamp: 0,
        elevationDeg: 0.5,
        vcp: 0,
        width: 1,
        height: 1,
        png: Uint8List(0),
        north: n,
        south: s,
        east: e,
        west: w,
      );
      return DisplayFrame(meta, MemoryImage(Uint8List(0)), Uint8List(0));
    }

    test('a fixed radar covers its one disk', () {
      final b = loopDataBounds([
        frame(36, 34, -96, -98),
        frame(36, 34, -96, -98),
      ])!;
      expect([b.north, b.south, b.east, b.west], [36, 34, -96, -98]);
    });

    test('a moving radar covers everywhere it scanned from', () {
      // A ship steaming east: the newest frame's disk reaches a degree
      // further east than the first one's. Clipping to the first cut the
      // newest frames off along a straight line.
      final b = loopDataBounds([
        frame(29.3, 27.1, -90.5, -92.9),
        frame(29.4, 27.2, -90.0, -92.4),
        frame(29.5, 27.3, -89.5, -91.9),
      ])!;
      expect([b.north, b.south, b.east, b.west], [29.5, 27.1, -89.5, -92.9]);
    });

    test('no frames, no area', () {
      expect(loopDataBounds(const []), isNull);
    });
  });
  group('storm motion (#70)', () {
    test('only a storm-relative pane has one', () {
      expect(c.isStormRelative, isFalse);
      expect(c.stormMotion, isNull);
    });

    test('a motion set by hand on another product is kept, with no reload',
        () {
      const m = StormMotion(220, 30, StormMotionSource.user);
      c.setStormMotion(m);
      expect(c.userStormMotion, m);
      // Reflectivity does not depend on it, so nothing is refetched.
      expect(c.loading, isFalse);
      expect(changed, 1);
      // Setting the same motion again is not a change.
      c.setStormMotion(m);
      expect(changed, 1);
      c.setStormMotion(null);
      expect(c.userStormMotion, isNull);
    });

    test('the user motion wins without touching the network', () async {
      const m = StormMotion(180, 12, StormMotionSource.user);
      c.setStormMotion(m);
      expect(await c.resolveStormMotion(), m);
    });
  });
}
