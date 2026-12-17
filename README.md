# Taa'a Yuku Radar

<img src="branding/icon.svg" width="96" align="right" alt="">

[![build](https://github.com/RiotTheClanker/radar-app/actions/workflows/build.yml/badge.svg)](https://github.com/RiotTheClanker/radar-app/actions/workflows/build.yml)

A free, open-source, professional-grade **NEXRAD weather radar** app for
**Windows, Android, and Debian Linux**. Full Level 2 and Level 3, 3D storm
volumes you can fly through, NWS warnings, soundings and replay back to 1991.
(If you're searching without the apostrophe: Taaa Yuku.)

**[Download](https://github.com/RiotTheClanker/radar-app/releases/latest)** ·
**[Website and screenshots](https://riot-the-clanker.com/radar/)** ·
**[Addons](https://riot-the-clanker.com/radar/addons/)**

<p>
  <img src="https://riot-the-clanker.com/radar/shots/reflectivity-sm.webp" width="49%" alt="Level 2 reflectivity on the map">
  <img src="https://riot-the-clanker.com/radar/shots/3d-volume-sm.webp" width="49%" alt="A storm as a 3D volume you can fly through">
</p>

The name is Yaqui (Yoeme): **taa'a**, the sun — close to **ta'a**, to know —
and **yuku**, the rain. Used with the blessing of a Yaqui speaker.

**No subscription. No accounts. No servers.** Radar data comes straight from
free NOAA/NWS open-data sources, and every calculation — Level 2 decoding,
derived products, 3D volume rendering — happens on your device.

## Features

**Radar data**
- Full **NEXRAD Level 2**: every moment (REF, VEL, SW, ZDR, PHI, RHO), every
  elevation cut, super-resolution, decoded on-device
- All the common **Level 3** products with tilt selection
- **National MRMS mosaic**, which takes over automatically when you zoom out
- Sharp at any zoom: the visible area is re-rendered at screen resolution
  rather than stretching one fixed image

**Derived on-device**
- Composite reflectivity, VIL, echo tops
- Storm-relative velocity and rotation (azimuthal shear)

**3D**
- GPU-raymarched storm volumes you can **fly through** (WASD + mouse, or an
  on-screen stick on touch)
- Slice planes, a basemap draped on the ground, compass and radar pin
- Optional **3D terrain** under the storm, and an optional shaded **cone of
  silence** showing the column above the radar that no scan reaches
- Reflectivity, storm-relative wind, ground-relative wind, ZDR, and CC as
  selectable 3D fields
- **Hydrometeor classification**: a fuzzy-logic classifier over Z, ZDR and
  correlation coefficient labels each voxel rain, heavy rain, big drops,
  hail/rain, graupel, wet or dry snow, ice crystals, clutter or biological,
  with the melting level found from the volume's own bright band. Every class
  in the key is its own switch, so you can hide everything but the graupel
  and hail and look at the updrafts. It uses no KDP and no texture fields, so
  read it as storm structure rather than as the operational product

**Situational awareness**
- Live NWS warnings, watches and advisories, each layer separate, tap for the
  full text — plus a list of everything active, including the county-issued
  alerts that have no polygon to draw
- SPC convective outlook and today's storm reports
- **Upper-air soundings**: the latest radiosonde launch from the site nearest
  you, plotted on a log-pressure axis with the wind profile alongside, and
  CAPE, CIN, LI, LCL/LFC/EL, precipitable water, shear and storm-relative
  helicity all worked out on the device
- Lightning from Blitzortung, GOES GLM satellite, or both
- **Aiming cursor**: hover (or tap to pin) for the exact value, range,
  compass heading, and beam height, with a range ring drawn from the radar
- **Historical replay** back to 1991 — the whole app, including 3D, runs on
  the moment you pick
- Distance/bearing measuring, PNG snapshots (2D and 3D)
- `.pal` color table import
- Four basemaps: dark, OpenStreetMap, satellite, topographic

**Addons** — JSON files, no code, for the uses the app does not ship for:
- **Radar sites** with their own data source — an S3-compatible bucket or any
  web folder listing — for a radar nobody put on AWS, or a mirror of one that
  is
- **Map overlays**: GeoJSON (roads, boundaries, live positions on a refresh)
  and tile layers, under or over the radar
- **Places**: shelters, spotter posts, schools, from a list or a CSV — tap one
  for its range from the radar and how high the beam is over it
- **Themes** for the chrome, such as an all-red night-vision theme, and
  bundled `.pal` colour tables

Install from a link in Tools → Addons, or drop files in the addons folder.
The format is in [docs/addons.md](docs/addons.md), with
[examples](docs/addons/examples/).

## Controls

**Map** — drag to pan, pinch or scroll to zoom. Long-press for a one-shot
value readout. Toolbar, left to right: lightning source, 3D volume, alert
layers (warnings / watches / advisories, and the full list),
basemap, my location, live location, aiming cursor, more
(replay / measure / color key / sounding / snapshot / color tables), reload.

**Color key** — a scale down the right edge showing what the colors mean for
whatever product is up, in that product's own units. It is built from the
same table the renderer used, so an imported `.pal` changes the key too.
Hydrometeor classification gets a list of classes there instead, since its
values are class ids rather than a quantity. Toggle it under the more menu.

**3D view** — fills the screen, with the controls floating over the storm.
Drag to look, two fingers to pan, pinch to fly. On desktop: `W` `A` `S` `D`
to move, `Space` / `Shift` for altitude, `Ctrl` to speed up, scroll to dolly.
On touch, use the on-screen stick and altitude pad. The scissors button
reveals slice planes; the layers button switches the 3D field; the mountain
button drapes the storm over real terrain; the bars button shades the cone of
silence; the eye button hides the stick and every other control, leaving just
the storm. A key for whichever field is up sits down the right edge, the same
place it does on the map — a colour scale in that field's own units, or a
list of classes for hydrometeor classification. The slider along the bottom
raises a floor in the field's own units. Hydrometeor classification has no
such floor, and filters through the key instead: tap a class to hide it, tap
it again to bring it back, "show all" to clear. Hidden classes stay listed,
struck through.

Terrain is off by default — it is a second set of tiles to fetch, and it is
not always wanted. Elevation comes from the free AWS Terrain Tiles dataset.

**Location** — the app opens on the radar nearest you, and the my-location
button re-centers there. It uses GPS when you grant permission and falls back
to IP geolocation otherwise, which is city-level and on mobile data resolves
your carrier rather than you. Nothing is asked for at startup and the app
works fine with location refused — it just opens on the default site.

**Live location** — for chasing. Press the live-location button (next to my
location) and your position keeps updating on the map as an arrow pointing
the way you're driving, with the map following you. Drag the map to look
around and it stops following; press the button again to be followed, and
once more to turn live location off. The status bar shows your speed, and
says GPS LOST, with the marker greyed at your last position, when fixes stop.
It uses GPS only, runs only while the app is on screen, and sends your
position nowhere.

**Files** — drop `.pal` color tables in `~/.config/taa-yuku-radar/palettes/`,
and addons in `~/.config/taa-yuku-radar/addons/`.
Snapshots are written to `~/Pictures/taa-yuku-radar/`. A palette directory
left over from before the app was named is moved across on first run.

## Install

Grab a build from the [releases
page](https://github.com/RiotTheClanker/radar-app/releases).

**Debian / Ubuntu**

```
sudo apt install ./radar-app_<version>_amd64.deb
```

**Windows** — run `radar-app-<version>-windows-setup.exe`.

**Android** — install the APK matching your device's ABI (`arm64-v8a` for
almost anything modern).

> **Upgrading from 0.1.2 or earlier on Android:** 0.1.3 changed the
> application ID, which Android treats as a different app entirely. The new
> APK installs *alongside* the old one instead of replacing it, and you will
> briefly have two icons. Uninstall the old one — the one still labelled
> `radar_app` — by hand. This is a one-time move, done deliberately before
> any signed release, because after that the ID can never change again.

> Linux, Windows and Android `arm64-v8a` are tested on real hardware each
> release.
>
> Windows is not code-signed yet, so the installer shows an "unknown
> publisher" warning. Android asks about installing from an unknown source,
> as it does for any APK from outside the Play Store.

> **Upgrading to 0.3.3 or later on Android:** releases up to 0.3.2 were
> signed with a key that changed on every build, which is why updating in
> place usually failed. From 0.3.3 every release is signed with one permanent
> key. Android won't install the first of these over an older build, so
> uninstall the old app once before installing 0.3.3. After that, updates
> install over the top as normal.

## Build from source

Prereqs: [Flutter](https://flutter.dev) 3.44+, a Rust toolchain, and on Linux
`clang cmake ninja-build pkg-config libgtk-3-dev`.

```
cd app
flutter pub get
flutter run -d linux      # or -d windows, or a connected Android device
```

Package a `.deb`:

```
cd app && flutter build linux --release && cd ..
./packaging/build-deb.sh 0.3.5   # the version you are packaging
```

Full setup, the test commands, code generation and the release process are in
[CONTRIBUTING.md](CONTRIBUTING.md).

## Architecture

| Piece | Tech |
|---|---|
| UI, all platforms | Flutter (`app/`) |
| Decode, processing, rendering | Rust (`rust/radar_core/`) via `flutter_rust_bridge` |
| 3D | wgpu raymarcher, with a CPU fallback |
| Map | `flutter_map` + your choice of free basemap |
| Icon | one SVG in `branding/`, rendered to every platform size |

The app icon is drawn as geometry in `branding/make_icons.py` rather than
kept as a folder of exported PNGs, so changing it means editing the sweep
angle or the storm colors and re-running:

```
pip install pillow cairosvg
python3 branding/make_icons.py
```

That rewrites the Android mipmaps (legacy, adaptive foreground, and the
monochrome layer Android 13+ tints for themed icons), the Windows `.ico`, and
the Linux hicolor tree the `.deb` installs.

The Rust crate does the heavy lifting and has no server component: NEXRAD
Level 2/3, MRMS GRIB2, and GOES GLM are all parsed with hand-written readers,
so there is no libhdf5/libgrib/libeccodes dependency to fight on mobile.

Debug tools live in `rust/radar_core/src/bin` and `examples/` — `l2dump`,
`l3dump`, and small harnesses for the 3D, MRMS, and palette paths.
They run without Flutter, which makes them the fastest way to work on a
decoder.

[`docs/`](docs/) goes deeper: how the layers fit together, the rules the UI
layer follows, the engine's API, and where every byte comes from.

## Data sources

NEXRAD Level 2/3 and MRMS (NOAA Open Data on AWS), api.weather.gov for
warnings, SPC for outlooks and storm reports, GOES GLM for satellite
lightning, Blitzortung.org for ground-network lightning, AWS Terrain Tiles
for 3D terrain elevation, and SPC observed soundings (falling back to
rucsoundings.noaa.gov) for radiosonde data.

Every endpoint, its cadence, and its attribution terms are listed in
[docs/data-sources.md](docs/data-sources.md). All of it is free and keyless;
there is no server of ours anywhere in the app. Addons can add sources of
their own; the app fetches from those only while you have them switched on.

## Contributing

Bug reports and pull requests welcome. [CONTRIBUTING.md](CONTRIBUTING.md) has
the toolchain versions, the first build, the test loop and the conventions;
[docs/architecture.md](docs/architecture.md) explains how the pieces fit.

Building a new UI, in Flutter or another stack? Start with
[docs/ui-development.md](docs/ui-development.md).

## License

MIT — see [LICENSE](LICENSE). Not affiliated with NOAA or the NWS; never rely
on this as your only source of warnings.
