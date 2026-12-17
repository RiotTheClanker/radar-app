# Addons

An addon is a JSON file that adds things the app does not ship for everyone:
**radar sites** (with their own data source — a bucket, a web listing, or a
folder on this device, and in NEXRAD or in [your own parser's
output](open-format.md)), **map overlays**, **ground locations**, **themes**,
**colour tables**, and **web pages** its places and points open. It is for the niche uses — a
county's roads and shelters, a university radar nobody put on AWS, a chase
team's own tile server, a red night-vision theme.

An addon is data, never code. Nothing in the addon itself runs; the worst a
bad addon can do is point at a URL that does not answer.

The one place that changes is [pages](#pages): an addon can name a web page
for a place or a map point, and a web page runs its own code. It runs in a
browser window, only when you tap **Open page**, sandboxed from the app —
see [what a page can and cannot do](#what-a-page-can-and-cannot-do).

That is also how an addon grows past what a manifest can say. For anything
more, run your own server — on your machine, your network, or the web — and
write an addon that points at it: GeoJSON overlays it serves, tiles it
renders, pages it hosts. The addon stays a description; the server is yours.

Working examples are in [addons/examples/](addons/examples/).

## Ready-made addons

[addons/catalog/](addons/catalog/) holds addons we maintain, for the website
to host so people can install them from a link:

| File | What it adds |
|---|---|
| `tdwr.json` | The 45 TDWR airport radars, reading NOAA's Level 3 bucket |
| `map-layers.json` | US county and state lines, place names, roads, hillshade |
| `hazards.json` | NHC tropical cones and tracks, US wildfire perimeters, USGS earthquakes |
| `themes.json` | Night (red), High contrast, OLED black |

All but `themes.json` are written by scripts in `tools/` (`gen_tdwr_addon.py`,
`gen_extras_addons.py`) from the sources they name — edit the script, not
the JSON, and re-run it. The ArcGIS WMS servers (Census TIGERweb, the NHC)
name layers by number and renumber them, so those are looked up by title
each run. A test loads each one as a single file, the way a link install
does, and fails on any warning.

## Installing

**From a link.** Tools → Addons… → paste a link to the `.json` → Install. It
is checked before anything is saved, and installing the same addon again
replaces it — which is how an update is done.

**By hand.** Drop files into the addons folder:

| Platform | Folder |
|---|---|
| Linux | `~/.config/taa-yuku-radar/addons/` |
| Windows | `%USERPROFILE%\.config\taa-yuku-radar\addons\` |
| Android | the app's data directory, `.config/taa-yuku-radar/addons/` |

The folder is shown at the bottom of the Addons dialog. Either of these is an
addon:

- a single file, `anything.json`
- a folder holding an `addon.json`, plus the files it refers to (GeoJSON, CSV,
  `.pal`)

Press ↻ in the Addons dialog after changing files. Each addon has a switch,
and anything the loader skipped is listed under it with the reason.

## The manifest

```json
{
  "id": "okc-spotters",
  "name": "OKC spotter pack",
  "version": "1.0",
  "author": "Central OK Spotters",
  "description": "Club radar, county roads, shelters.",
  "homepage": "https://example.org",
  "format": 1,

  "sites":    [ ... ],
  "overlays": [ ... ],
  "places":   [ ... ],
  "themes":   [ ... ],
  "palettes": [ "palettes/BR.pal" ]
}
```

Only `id` and `name` are required. `id` is letters, digits, `.`, `-` and
`_`; it names the file an installed addon is saved as, and it is what the
app remembers your choices by, so keep it stable across versions.

`"enabled": false` makes the addon start switched off, waiting for someone
to turn it on — for an addon that bundles several optional things.

A mistake in one item skips that item with a warning, and the rest of the
addon still loads. A file that is not JSON, or has no `id`/`name`, is listed
as an error.

### Colours

`#RGB`, `#RRGGBB`, or `#RRGGBBAA` — alpha **last**, the way CSS writes it.

### Files

`file` paths are relative to the addon's folder, and must stay inside it:
`..`, absolute paths and drive letters are refused. An addon installed from a
link is a single file with no folder, so it has to reach everything by `url`.

## Radar sites

```json
"sites": [
  {
    "id": "XOKC",
    "name": "Club radar",
    "state": "OK",
    "lat": 35.40, "lon": -97.60, "elevFt": 1200,
    "shortId": "OKC",
    "attribution": "Radar data © Central OK Spotters",
    "level2": {
      "type": "s3",
      "url": "https://club-radar.s3.amazonaws.com",
      "prefix": "{yyyy}/{MM}/{dd}/{site}/",
      "match": "_V06$"
    },
    "level3": {
      "type": "index",
      "url": "https://example.org/radar/{site3}/{product}/",
      "headers": { "Authorization": "Bearer …" }
    }
  }
]
```

| Field | |
|---|---|
| `id` | Required. Upper-cased. Reusing a built-in id (`KTLX`) **replaces** that site — for pointing it at a mirror |
| `lat`, `lon` | Required, degrees |
| `name`, `state`, `elevFt` | Optional; a built-in id borrows the built-in's |
| `shortId` | The id Level 3 file names use, if it is not the last three letters of `id` |
| `attribution` | Shown on the map while a pane is on this site |
| `level2`, `level3` | Where NEXRAD data is. See below |
| `open` | Where **open-format** data is — for data the app has no decoder for. Used for every product; `level2`/`level3` are then ignored. See [open-format.md](open-format.md) |
| `products` | For a radar whose Level 3 products are named differently: the app's code → the radar's, e.g. `{"N0B": "TZ0", "N0G": "TV0"}`. When set it is the complete list — a product not in it is reported as one the radar does not make |
| `tdwr` | `true` for a TDWR that is not in the built-in list. A TDWR is never chosen as the startup radar, and has no Level 2 to fall back to |

An addon site shows on the map as a **diamond** rather than a dot, and in the
radar picker with its addon's name, so it is always clear the data is not
from NOAA.

**What the files are depends on the role.** A `level2` source holds NEXRAD
Archive II, a `level3` source NIDS products — the formats the app decodes
itself. Anything else goes through an `open` source: your own parser (in any
language) writes the [open radar format](open-format.md), a small JSON
description of a sweep or a grid, and the app renders it with its own
palettes, cursor and key.

**A missing level.** A site that re-defines a built-in id falls back to
NOAA's bucket for any level it gives no source for. A *new* id does not — it
shows an error instead. NOAA's Level 3 keys go by the last three letters, so
a private radar called `XTLX` would otherwise quietly be shown KTLX's data.

### Sources

| Field | |
|---|---|
| `type` | `s3`, `index` (the default), or `folder` |
| `url` | For `s3`, the bucket's base URL. For `index`, the URL of the listing |
| `path` | For `folder`: the folder, absolute, under `~/`, or relative to the addon's folder |
| `prefix` | `s3` only: the key prefix to list |
| `match` | A regular expression; only matching entries are frames |
| `headers` | Sent with every listing and download from this source |
| `days` | How many days back to look, 1–14 (default 2) |
| `attribution` | Credit for this source, shown while it is on screen |

`url` and `prefix` are templates:

| Token | Becomes |
|---|---|
| `{site}` | the site id, `XOKC` |
| `{site3}` | the short id, `OKC` |
| `{product}` | the Level 3 product code: `N0B`, `N0G`, `N1B`, `NST`, … For an `open` source, the app's short code instead: `REF`, `VEL`, `ZDR`, `CC`, … |
| `{tilt}` | the tilt as numbered on the toolbar, 1–4 (`open` sources) |
| `{yyyy}` `{MM}` `{dd}` | the UTC date |

A template with a date in it is listed a day at a time, newest first. Use one
for any source that holds more than a few days: otherwise the whole history
is listed every minute.

A Level 3 source needs `{product}` somewhere, or every product shows the same
files.

**`s3`** lists with `?list-type=2&prefix=…` — the protocol the NOAA buckets
use, and what MinIO, Cloudflare R2, Wasabi, Backblaze B2 and most object
stores answer to. The bucket has to allow anonymous listing, or take its
credentials in `headers`.

**`index`** takes any URL that returns a list of files:

- **JSON** — an array of names, or of objects with `url`/`href`/`key`/`name`/
  `file` and optionally `time` (ISO 8601 or Unix seconds); or an object
  holding such an array under `files`, `items` or `entries`
- **a directory listing** — nginx `autoindex on`, Apache, `python3 -m
  http.server`. Every `href` is read; parent and sort links are skipped
- **plain text** — one name or URL per line; `#` starts a comment

Relative names resolve against the listing's URL.

**`folder`** lists a folder on this device — a receiver's output directory,
a sync folder, whatever a converter writes into. The files are only ever
read and decoded, never sent anywhere. A folder that does not exist yet is an
empty listing rather than an error. A file whose name carries no time is
placed by when it was written. On Android the folder has to be one the app
can read — its own data directory is the reliable choice.

### Scan times

Frames are put in order, and replay finds the right moment, by the scan time.
That comes from `time` in a JSON index, or else from the file name — which
works for the usual shapes:

```
KTLX20260728_053715_V06          TLX_N0B_2026_07_28_05_37_15
radar-20260728-053715.gz         scan_2026-07-28T05:37:15Z
```

Files with no readable time are still shown live (in name order), but are
left out of replay: a file that could be from any moment cannot honestly be
shown as the past.

### Security

`headers` sit in the addon file on the device, in plain text, and go only to
that source's host. Prefer `https`; a plain `http` source is warned about,
since the data and any token travel in the clear.

## Overlays

```json
"overlays": [
  {
    "id": "roads", "name": "County roads", "type": "geojson",
    "file": "roads.geojson",
    "stroke": "#FFD54F", "width": 1.5, "above": true
  },
  {
    "id": "spotters", "name": "Live spotter positions", "type": "geojson",
    "url": "https://example.org/spotters.geojson",
    "refreshMinutes": 2, "label": "callsign"
  },
  {
    "id": "shade", "name": "Hillshade", "type": "tiles",
    "url": "https://tiles.example.org/hillshade/{z}/{x}/{y}.png",
    "opacity": 0.4, "maxZoom": 13,
    "attribution": "Hillshade © Example"
  }
]
```

| Field | |
|---|---|
| `type` | `geojson`, `tiles` or `wms` |
| `url` | GeoJSON URL, a tile template with `{z}`, `{x}`, `{y}`, or a WMS server's base URL |
| `layers`, `styles` | `wms` only: layer and style names, as the server's GetCapabilities lists them (a list, or comma-separated) |
| `format`, `version`, `transparent`, `params` | `wms` only: defaults `image/png`, `1.3.0`, `true`; `params` adds anything else to the query (`TIME`, a key) |
| `bounds` | `[south, west, north, east]`: a tile or WMS layer is only fetched inside it |
| `file` | GeoJSON beside the manifest (folder addons) |
| `data` | GeoJSON written inline in the manifest |
| `stroke`, `fill`, `width` | Default style. Features can override with [simplestyle](https://github.com/mapbox/simplestyle-spec) keys: `stroke`, `fill`, `stroke-width`, `stroke-opacity`, `fill-opacity`, `marker-color`, `marker-symbol`, `marker-size`, and `marker-rotation` for points (see [Point icons](#point-icons)) |
| `icon`, `icons`, `rotate`, `rotateOffset` | GeoJSON only: how points are drawn. See [Point icons](#point-icons) |
| `opacity` | 0–1 for the whole layer |
| `label` | Property to name features by (default `name`, then `title`) |
| `above` | `true` draws over the radar (boundaries, roads). Default is under it (imagery, shading) |
| `simplify` | GeoJSON only: drop detail finer than this many metres when loading — rings smaller than about three times it, and vertices closer than it to the line. For heavy live feeds; a few hundred metres keeps a map-scale shape and saves thousands of polygons |
| `refreshMinutes` | Refetch a GeoJSON `url` this often, or give a tile or WMS layer fresh tiles this often (for a radar mosaic); 0 (default) fetches once |
| `minZoom`, `maxZoom` | Only drawn between these zooms |
| `page` | GeoJSON only: the web page a tapped point opens, a template filled from its properties. See [Pages](#pages) |
| `visible` | `false` to start switched off |
| `attribution` | Shown on the map while the layer is on. **Required by most tile providers** |

Overlays are switched on and off in **Layers → ADDONS**. A layer that is on
but failed to load says why there.

Tapping a GeoJSON point shows its properties, and an **Open page** button if
the overlay has a `page`.

### Time in overlay URLs

An overlay's `url`, and a WMS layer's `params`, can ask the server for a
moment instead of for now:

```json
{ "id": "strikes", "name": "Club lightning", "type": "geojson",
  "url": "https://example.org/strikes.geojson?at={time}",
  "refreshMinutes": 1 }
```

| Token | Becomes |
|---|---|
| `{time}` | ISO 8601, UTC: `2026-05-06T21:45:00Z` |
| `{unix}` | Unix seconds: `1778103900` |
| `{yyyy}` `{MM}` `{dd}` `{HH}` `{mm}` | its parts, UTC — month is `{MM}`, minute `{mm}` |

**In replay** the time is the scan on screen in that pane, to the minute. As
you step or loop through a replay, the layer follows the radar, so the
lightning, reports or positions are the ones from that scan, not from
today. Each pane asks for its own scan, so two panes on different radars
each get the right moment.

**Live** it is now, rounded down to the layer's `refreshMinutes` (ten
minutes for a layer without one), so the URL changes when a refresh is due
and not on every redraw.

A layer without a token is not changed by replay: it shows what its server
has now, as before.

What the app does to keep from hammering a server:

- GeoJSON for each scan is fetched once and kept (the last 12 per layer), so
  a looping replay asks once per frame, not once per loop. While the next
  scan's answer is on its way the nearest one already held is drawn, so the
  layer does not blink; it never stands the live picture in for the past.
- At most three requests per layer are out at once.
- An answer that fails is not asked for again for a minute.
- A timed GeoJSON layer's refresh timer stops during replay, since the past
  does not change, and the layer fetches now again when you go back to
  live.
- Tile and WMS layers are cached by URL like any other, so a replay loop
  fetches each frame's tiles once. That is still a set of tiles per frame:
  keep a timed tile layer's server fast, or use GeoJSON.

The token is the scan's start, to the minute. What window that means is the
server's call: "strikes in the five minutes up to `{time}`" is a common one.

### Point icons

GeoJSON points are dots in the feature's colour unless the overlay or the
feature names an icon:

```json
{ "id": "team", "name": "Chase team", "type": "geojson",
  "url": "https://example.org/team.geojson",
  "icon": "arrow",
  "rotate": "heading",
  "icons": { "van": "icons/van.png", "truck": "https://example.org/truck.png" } }
```

| Field | |
|---|---|
| `icon` | The icon every point gets unless it names its own: a built-in name (the [places](#places) list, plus `arrow`) or a name from `icons` |
| `icons` | The addon's own images, by name: a file in the addon's folder (same rules as every `file`), or an `http(s)` URL. PNG, JPEG, WebP or GIF; SVG is not read. Drawn as they are, not tinted |
| `rotate` | The property holding the direction the icon points, in degrees clockwise from north: `heading`, `course`, a storm's motion. A number or a numeric string; a point without it is not turned |
| `rotateOffset` | Degrees added to every rotation. `180` for a feed that gives the direction something comes **from**, the usual way for storm motion; or whatever turns an image drawn pointing east (`-90`) to point north at 0 |

A feature can override with simplestyle keys:

| Property | |
|---|---|
| `marker-symbol` | An icon name, built-in or from the overlay's `icons`. A name the overlay does not know falls back to the overlay's `icon` |
| `marker-size` | `small`, `medium` (default) or `large`, or a size in pixels, 6–64 |
| `marker-rotation` | Degrees clockwise from north, for this point. Wins over `rotate` |
| `marker-color` | The colour of a built-in icon or the dot |

The built-in `arrow` points north at 0, so with `"rotate": "heading"` a
vehicle's arrow points the way it is driving. The map itself never rotates,
so up on screen is always north.

## Places

Ground locations: shelters, spotter posts, schools, home.

```json
"places": [
  {
    "id": "shelters", "name": "Public shelters",
    "icon": "shelter", "color": "#6FBF73",
    "items": [
      { "name": "Main St Library", "lat": 35.47, "lon": -97.52,
        "notes": "Basement, enter by the north door" }
    ],
    "file": "shelters.csv"
  }
]
```

`items` and `file` can be used together. `file` is a `.csv` or a GeoJSON of
points (named by `name`/`title`, notes from `notes`/`description`).

A CSV is `name,lat,lon,notes`. With a header row the columns can be in any
order and go by name (`lat`/`latitude`, `lon`/`lng`/`longitude`,
`notes`/`description`), which is usually what a spreadsheet export has.

`icon` is one of: `pin`, `home`, `shelter`, `school`, `hospital`, `fire`,
`police`, `spotter`, `camera`, `flag`, `star`, `tower`, `airport`, `water`,
`arrow`.

Tapping a place gives its distance and bearing from the pane's radar, and how
high the beam is over it at the current tilt — the answer to "why can't the
radar see the rotation I can see from here".

A place, or a whole group, can also open a web page: see [Pages](#pages).

## Pages

A place or a GeoJSON point can open a web page — a traffic camera, a stream,
a road-closure map, a page your own server makes. Its sheet then has an
**Open page** button, with the page's host beside it.

```json
"places": [
  {
    "id": "cams", "name": "Traffic cameras", "icon": "camera",
    "page": "https://cams.example.org/view?id={camId}",
    "items": [
      { "name": "I-70 at Fifth St", "lat": 38.79, "lon": -90.49, "camId": 112 },
      { "name": "Home driveway", "lat": 38.70, "lon": -90.60,
        "page": "http://192.168.1.20:8080/" },
      { "name": "Shelter map", "lat": 38.75, "lon": -90.55,
        "page": "pages/shelter.html" }
    ]
  }
],
"overlays": [
  {
    "id": "dot-cams", "name": "DOT cameras", "type": "geojson",
    "url": "https://example.org/cameras.geojson",
    "page": "{url}"
  }
]
```

| Where | `page` is |
|---|---|
| a place item | its link: an `http(s)` URL, or a file in a folder addon |
| a place group | a template for every item without its own `page`, filled from the item's fields — its keys, a CSV's columns by header, a GeoJSON point's properties |
| a GeoJSON overlay | a template filled from the tapped point's properties |

In a template, `{field}` is replaced by that field, percent-encoded. A
template that is nothing but `{field}` takes the field as the whole link,
for data that already carries a URL. An item missing a field the template
names gets no page; the loader warns how many.

**What can be opened:**

- `https://` and `http://` pages, including your own machine and network —
  `http://localhost:8080/`, `http://192.168.1.20/` — for a server you run
  next to the app. Plain `http` is marked **not encrypted**.
- A `.html` file inside a folder addon, written like any other `file` path
  (relative, inside the folder).
- Not `user:password@` links, which are how a link is made to look like
  another site; not any other scheme. A filled-in template must come out as
  an `http(s)` page — its values are data, and for a live overlay someone
  else's server, so it never gets to pick a file on this device.

**Where it opens:**

| Platform | |
|---|---|
| Windows | A window of its own (WebView2), which you can move to another screen. Its title bar shows the host |
| Linux | A window of its own (WebKitGTK; the `.deb` depends on `libwebkit2gtk-4.1-0`). Its title bar shows the host |
| Android | A panel over the map, dragged by its top bar and resized from its corner, showing the host and a lock. One at a time |

It goes to your system browser instead, and says so, where the window cannot
show it: on Windows without the WebView2 runtime (Windows 10 may lack it),
and on Android for plain `http`, which Android blocks inside apps.

### What a page can and cannot do

A page is someone else's code, and is treated that way:

- It opens only when you tap **Open page**. Nothing opens one by itself.
- It runs in the platform's web view, with that web view's sandbox. The app
  registers nothing a page can call: no bridge into the app, its settings,
  or its data.
- Every navigation it makes is checked. A web page may go anywhere on the
  web, but never to a file on this device. A local page may open other files
  in its own addon folder and nothing outside it. `javascript:`, `data:`,
  `intent:`, `mailto:` and app links are refused.
- Camera and microphone requests are refused on Windows. Elsewhere they
  are the web view's own permission prompt.
- Like any browser, it keeps cookies and cache: on Windows in
  `.config/taa-yuku-radar/webview`, elsewhere wherever that platform's web
  view keeps them for this app.

## Themes

```json
"themes": [
  {
    "id": "night-red", "name": "Night (red)",
    "basemap": "Dark",
    "colors": {
      "bg0": "#000000", "bg1": "#0A0000", "bg2": "#140000", "bg3": "#200000",
      "line": "#2A0000", "lineBright": "#440000",
      "text": "#E03030", "textDim": "#992020", "textFaint": "#601414",
      "accent": "#FF4040", "warn": "#FF6A00", "danger": "#FF0000",
      "good": "#C04040"
    }
  }
]
```

Themes colour the chrome — bars, menus, text, borders — and never the radar,
whose colours are data and come from its colour tables. Pick one in **Tools →
THEME**. Any key left out keeps the built-in colour.

| Key | Used for |
|---|---|
| `bg0` | map background, the space between panes |
| `bg1` | the bars |
| `bg2` | menus, raised controls |
| `bg3` | hover |
| `line`, `lineBright` | hairlines; the focused pane's border |
| `text`, `textDim`, `textFaint` | three levels of text |
| `accent` | selection, "this is on" |
| `warn`, `danger`, `good` | status: stale data, errors, the forecast readout |

`basemap` optionally switches the basemap with the theme (`Dark`,
`OpenStreetMap`, `Satellite`, `Topographic`) — a red night theme over a
bright satellite basemap has undone itself.

Keep it dark. The app is used outdoors at night in severe weather, and a
light background washes out the radar palettes and night vision. A light
theme still loads, with a warning.

## Colour tables

```json
"palettes": ["palettes/BR_dark.pal", "palettes/BV.pal"]
```

`.pal` files in the addon folder. They join the list in **Tools → COLOUR
TABLES**, the same as ones dropped in the palettes folder.

## Running your own backend

An addon is the address of some data and how to draw it. It never runs
anything, so it cannot log in to a service, read a feed in some other
format, keep a history, or work out a window of time. When you need any of
that, write a small server that does it and answers with GeoJSON, tiles or
a radar listing the app already reads, and point an addon at the server.
The addon is the access layer; the server is yours.

```
your feed, database or other app ──▶ your server ──GeoJSON──▶ addon ──▶ map
```

Good uses:

- A feed in a format the app does not read (CSV, XML, a JSON API of its
  own): convert it to GeoJSON.
- Something that needs a key or a login: keep the key on the server, so it
  is not sitting in an addon file that gets shared.
- History: store what the feed said, and answer `{time}` from the store so
  the layer works in replay even when the feed itself only knows now.
- Positions from another app. Sharing locations is that app's job; if it
  can export or log them, a server can turn the log into points with a
  heading.
- Your own radar parser: write the [open format](open-format.md) into a
  folder or behind a web listing, and add the radar as a site.

### A worked example

[addons/examples/own-backend/](addons/examples/own-backend/) is a team
position log served as GeoJSON, about a hundred lines of Python with no
dependencies:

- `positions.csv` is the log another app or a GPS logger writes:
  `time,unit,lat,lon,heading,speed_mph`.
- `server.py` answers `GET /positions.geojson?at=…` with each unit's latest
  fix at or before `at` (and no older than 15 minutes), with `heading` and
  speed as properties. A parked unit gets `"marker-symbol": "pin"` and no
  heading.
- `addon.json` points at it, asks for the time on screen and turns each
  arrow by `heading`:

```json
{
  "id": "team", "name": "Team positions (local server)", "type": "geojson",
  "url": "http://127.0.0.1:8765/positions.geojson?at={time}",
  "refreshMinutes": 1,
  "icon": "arrow", "rotate": "heading", "label": "unit"
}
```

To try it:

1. `python3 server.py positions.csv` in that folder.
2. Copy the folder into your addons folder and press ↻ in the Addons dialog.
3. Replay **6 May 2026, 4:45 PM** Central (21:45 UTC) over central Oklahoma
   and step through the frames. The two arrows move with the radar and turn
   with their heading. Live, they show nothing, since the log is from May.

Point it at your own log, or replace `load_log` with whatever your data
comes from. On a phone, run the server where the phone can reach it (start
it with `--host 0.0.0.0` and use the computer's address on your network in
the addon's `url`), or on the phone itself.

### What the server is responsible for

- **Speed.** The app waits up to 20 seconds for an answer. In a replay loop
  it asks once per frame, the first time round.
- **Size.** Every point is drawn, up to a cap per view. Send what is on the
  map at a useful scale, not the whole database, and use `simplify` for
  heavy polygons.
- **`https`** for anything that leaves your own network. The app accepts
  `http`, which is fine for `127.0.0.1` or your home network, but the data
  then travels unencrypted.
- **Its own keys and logins.** An overlay sends no headers, and a key
  written into a URL in an addon file is leaked the first time the file is
  shared. Keep keys on the server.

### What addons deliberately do not do

- Run code, scripts or plug-ins. Nothing in an addon runs.
- Keep accounts, log in, or send anything about you anywhere. The app asks
  your server for data; it never posts to it.
- Share your location. Use an app built for that, and bring its data in as
  above.
- Issue warnings. Anything warning-like in the app comes from the NWS. An
  addon can draw your own polygons, but they are never shown as warnings.

## For developers

| | |
|---|---|
| `lib/data/addons.dart` | manifest model, parser, folder loader, install/remove, settings |
| `lib/data/radar_source.dart` | `AddonSite`, `DataSource`, the S3/index listers, and the dispatch every radar fetch goes through |
| `lib/data/geojson.dart` | GeoJSON → shapes |
| `lib/ui/workspace_state.dart` | enabled addons, the merged site list, layer toggles, overlay fetches, the theme |
| `lib/ui/addon_ui.dart` | the Addons dialog and the place/feature sheets |
| `lib/data/addon_pages.dart` | what a `page` may be, templates, and where an opened page may navigate |
| `lib/ui/web_window.dart` | the page window: desktop window, Android panel, browser fallback |
| `lib/ui/wx_theme.dart` | `WxPalette` — what a theme can change |

Adding a field: parse it in `addons.dart` with a warning for a bad value,
never an exception; add it here; add a test to `test/addons_test.dart`. A new
theme key needs adding to both `WxPalette.keys` and `themeColorKeys` — a
test holds the two together, since `data/` cannot import the UI.
