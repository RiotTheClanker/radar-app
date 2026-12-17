<!-- version: v0.3.5 -->
<!--
  The notes for the NEXT release. CI reads this file at tag time and refuses
  to publish if the version marker above does not match the tag, so update
  both in the pull request that ships the change rather than afterwards.
  GitHub's generated commit list is appended below whatever is written here.
-->

### The Linux .deb starts on older computers and distros again

The `.deb` in 0.3.3 and 0.3.4 was built on a newer Ubuntu than before, and it
picked up two requirements by accident:

- glibc 2.43, so it would not start on Debian 13, Debian 12, Ubuntu 24.04 or
  older ("version `GLIBC_2.43' not found");
- a CPU with AVX2, so it would not start on most PCs from before about 2013
  ("CPU ISA level is lower than required").

The package is built on Ubuntu 22.04 again and needs glibc 2.35 or newer and
any 64-bit x86 CPU. A check in the build now stops a package with either
problem from being released again (#93, #94).

### Zooming out and back in no longer downloads everything again

Zooming out to the national mosaic used to download the last six mosaics
every time, and zooming back in downloaded the local radar's loop again. The
app now keeps what it has already downloaded, so switching back and forth only
fetches scans that are new since last time. Storm tracks and mesocyclones reuse
the same files too (#96).

### Dragging and zooming the map is much faster

On a laptop with local radar, the map lagged behind the mouse and the radar
took about a second to redraw after the map stopped. Now:

- the radar redraws while you are still dragging or zooming, not only once you
  let go, and the frame on screen is drawn first with the rest of the loop
  filling in after it;
- the radar picture is drawn on all CPU cores, and mosaic scans are decoded
  once and kept (drawing a Level 2 view went from about 103 ms to 45 ms, and a
  mosaic view from about 120 ms to 12 ms);
- warning outlines are no longer rebuilt every time anything on screen
  updates, and county outlines are read in the background and simplified, so
  the map no longer freezes for 100–200 ms at a time;
- small drags inside the area already drawn no longer start a redraw (#100).

Run the app with `RADAR_PERF=1` set to print a speed readout to the terminal.

### Live location for storm chasing

A live-location button next to My location keeps your position updating as an
arrow pointing the way you are driving, and the map follows you. Drag the map
to look around and it stops following; press the button again to be followed,
and once more to turn it off. The status bar shows your speed, `GPS…` while
waiting for a first fix, or `GPS LOST` when fixes stop. It uses GPS only and
only while the app is open (#97).

### Addons can open a web page

An addon can give a place, a place group or a GeoJSON overlay a `page`. Tapping
the item then shows an **Open page** button. On Windows and Linux the page
opens in a window of its own; on Android it opens in a panel over the map that
you can drag and resize (#98).

### Addon overlays follow replay, and points can be icons

An overlay URL can carry `{time}`, `{unix}` or `{yyyy}{MM}{dd}{HH}{mm}`, which
the app fills with the scan on screen in replay and with now when live.
GeoJSON points can be drawn as icons, including a new `arrow` or the addon's
own images, and turned by a heading property. `docs/addons.md` has a new
"Running your own backend" section with a worked example (#99).
