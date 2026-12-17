//! Public engine API — this is the surface exposed to the Flutter app via
//! flutter_rust_bridge. Signatures stay simple (owned types, String errors)
//! so the generated bindings are clean.

use crate::level2;
use crate::level3;
use crate::level3::products::ProductKind;
use crate::render::{self, ColorTable};
use crate::sweep::Sweep;

/// A ready-to-display radar frame: RGBA pixels plus the geographic bounds the
/// map should stretch them across, and metadata for the UI.
pub struct RadarFrame {
    pub product_code: i32,
    pub product_name: String,
    pub unit: String,
    pub site_lat: f64,
    pub site_lon: f64,
    /// Unix seconds of the source volume scan.
    pub timestamp: i64,
    pub elevation_deg: f32,
    pub vcp: i32,
    pub width: u32,
    pub height: u32,
    /// PNG-encoded RGBA image (transparent where there is no data).
    pub png: Vec<u8>,
    pub north: f64,
    pub south: f64,
    pub east: f64,
    pub west: f64,
}

fn encode_png(width: u32, height: u32, rgba: &[u8]) -> Result<Vec<u8>, String> {
    let mut out = Vec::new();
    {
        let mut enc = png::Encoder::new(&mut out, width, height);
        enc.set_color(png::ColorType::Rgba);
        enc.set_depth(png::BitDepth::Eight);
        let mut writer = enc.write_header().map_err(|e| e.to_string())?;
        writer.write_image_data(rgba).map_err(|e| e.to_string())?;
    }
    Ok(out)
}

/// Decode a raw Level 3 product file and render it to a georeferenced image.
pub fn render_level3_frame(data: Vec<u8>, image_size: u32) -> Result<RadarFrame, String> {
    let file = level3::parse(&data).map_err(|e| e.to_string())?;
    let kind = file
        .info
        .map(|i| i.kind)
        .unwrap_or(ProductKind::Reflectivity);
    let sweep = file
        .to_sweep()
        .ok_or_else(|| "product contains no radial data".to_string())?;
    let name = file
        .info
        .map(|i| i.name.to_string())
        .unwrap_or_else(|| format!("Product {}", file.product_code));
    let unit = file.info.map(|i| i.unit.to_string()).unwrap_or_default();
    frame_from_sweep(
        &sweep,
        kind,
        file.product_code as i32,
        name,
        unit,
        file.vcp as i32,
        image_size,
    )
}

/// Decode a full Level 2 (Archive II) volume and render one moment at one
/// elevation cut. `moment` is REF, VEL, SW, ZDR, PHI, or RHO;
/// `elevation_index` is the 0-based index among cuts containing that moment.
pub fn render_level2_frame(
    data: Vec<u8>,
    moment: String,
    elevation_index: u32,
    image_size: u32,
) -> Result<RadarFrame, String> {
    let vol = decode_volume(&data)?;
    let sweep = level2_sweep(&vol, &moment, elevation_index as usize)?;
    let (kind, name, unit) = moment_meta(&moment);
    frame_from_sweep(&sweep, kind, 0, name, unit, vol.vcp as i32, image_size)
}

/// Elevation cuts available for a moment in a Level 2 volume, in scan order.
pub fn level2_cuts(data: Vec<u8>, moment: String) -> Result<Vec<f32>, String> {
    let vol = decode_volume(&data)?;
    Ok(match base_moment(&moment) {
        "CREF" | "VIL" | "ET" => vec![0.0],
        "SRM" | "ROT" => vol.cuts_for("VEL").iter().map(|c| c.elevation_deg).collect(),
        m => vol.cuts_for(m).iter().map(|c| c.elevation_deg).collect(),
    })
}

/// Viewport-matched render of a Level 3 product: rasterize only the given
/// Web Mercator box at the given pixel size, so gates stay sharp at any zoom.
#[allow(clippy::too_many_arguments)]
pub fn render_level3_view(
    data: Vec<u8>,
    north: f64,
    south: f64,
    east: f64,
    west: f64,
    width: u32,
    height: u32,
) -> Result<RadarFrame, String> {
    let file = level3::parse(&data).map_err(|e| e.to_string())?;
    let kind = file.info.map(|i| i.kind).unwrap_or(ProductKind::Reflectivity);
    let sweep = file
        .to_sweep()
        .ok_or_else(|| "product contains no radial data".to_string())?;
    let name = file
        .info
        .map(|i| i.name.to_string())
        .unwrap_or_else(|| format!("Product {}", file.product_code));
    let unit = file.info.map(|i| i.unit.to_string()).unwrap_or_default();
    let table = ColorTable::default_for(kind);
    let img = render::rasterize_sweep_view(&sweep, &table, north, south, east, west, width, height)
        .ok_or_else(|| "empty view".to_string())?;
    build_frame(&sweep, img, file.product_code as i32, name, unit, file.vcp as i32)
}

/// Viewport-matched render of a Level 2 moment/cut.
#[allow(clippy::too_many_arguments)]
pub fn render_level2_view(
    data: Vec<u8>,
    moment: String,
    elevation_index: u32,
    north: f64,
    south: f64,
    east: f64,
    west: f64,
    width: u32,
    height: u32,
) -> Result<RadarFrame, String> {
    let vol = decode_volume(&data)?;
    let sweep = level2_sweep(&vol, &moment, elevation_index as usize)?;
    let (kind, name, unit) = moment_meta(&moment);
    let table = ColorTable::default_for(kind);
    let img = render::rasterize_sweep_view(&sweep, &table, north, south, east, west, width, height)
        .ok_or_else(|| "empty view".to_string())?;
    build_frame(&sweep, img, 0, name, unit, vol.vcp as i32)
}

/// Lightning flashes parsed from one GOES GLM L2 LCFA file.
pub struct GlmResult {
    pub timestamp: i64,
    pub lats: Vec<f32>,
    pub lons: Vec<f32>,
}

/// Parse a GOES GLM L2 LCFA netCDF file (pure-Rust HDF5 subset reader).
pub fn parse_glm(data: Vec<u8>) -> Result<GlmResult, String> {
    let f = crate::glm::parse(&data).map_err(|e| e.to_string())?;
    Ok(GlmResult {
        timestamp: f.timestamp,
        lats: f.lats,
        lons: f.lons,
    })
}

/// Result of sampling a product at a point (the "inspector" tool).
pub struct SampleResult {
    /// Physical value at the gate, if there is data there.
    pub value: Option<f32>,
    pub range_folded: bool,
    pub unit: String,
    pub distance_km: f64,
    /// Beam center height above the radar, meters (4/3-earth model).
    pub beam_height_m: f64,
    /// Compass bearing from the radar to the sampled point.
    pub azimuth_deg: f64,
    /// Elevation angle of the sampled sweep.
    pub elevation_deg: f32,
}

fn sample_sweep(sweep: &Sweep, unit: String, lat: f64, lon: f64) -> SampleResult {
    let sampled = sweep.sample_raw(lat, lon);
    let (value, range_folded, dist) = match sampled {
        Some((raw, dist)) => match sweep.decoder.decode(raw) {
            crate::level3::BinValue::Value(v) => (Some(v), false, dist),
            crate::level3::BinValue::RangeFolded => (None, true, dist),
            crate::level3::BinValue::NoData => (None, false, dist),
        },
        None => (None, false, 0.0),
    };
    // Bearing from the radar to the sampled point.
    let la1 = sweep.site_lat.to_radians();
    let la2 = lat.to_radians();
    let dlon = (lon - sweep.site_lon).to_radians();
    let y = dlon.sin() * la2.cos();
    let x = la1.cos() * la2.sin() - la1.sin() * la2.cos() * dlon.cos();
    let mut az = y.atan2(x).to_degrees();
    if az < 0.0 {
        az += 360.0;
    }

    SampleResult {
        value,
        range_folded,
        unit,
        distance_km: dist / 1000.0,
        beam_height_m: sweep.beam_height_m(dist),
        azimuth_deg: az,
        elevation_deg: sweep.elevation_deg,
    }
}

/// Sample a Level 3 product file at a geographic point.
pub fn sample_level3(data: Vec<u8>, lat: f64, lon: f64) -> Result<SampleResult, String> {
    let file = level3::parse(&data).map_err(|e| e.to_string())?;
    let sweep = file
        .to_sweep()
        .ok_or_else(|| "product contains no radial data".to_string())?;
    let unit = file.info.map(|i| i.unit.to_string()).unwrap_or_default();
    Ok(sample_sweep(&sweep, unit, lat, lon))
}

/// Sample a Level 2 volume's moment/cut at a geographic point.
pub fn sample_level2(
    data: Vec<u8>,
    moment: String,
    elevation_index: u32,
    lat: f64,
    lon: f64,
) -> Result<SampleResult, String> {
    let vol = decode_volume(&data)?;
    let sweep = level2_sweep(&vol, &moment, elevation_index as usize)?;
    let (_, _, unit) = moment_meta(&moment);
    Ok(sample_sweep(&sweep, unit, lat, lon))
}

fn moment_meta(moment: &str) -> (ProductKind, String, String) {
    match base_moment(moment) {
        "VEL" => (ProductKind::Velocity, "Base Velocity (L2)".into(), "m/s".into()),
        "SW" => (ProductKind::SpectrumWidth, "Spectrum Width (L2)".into(), "m/s".into()),
        "ZDR" => (ProductKind::Zdr, "Differential Reflectivity (L2)".into(), "dB".into()),
        "PHI" => (ProductKind::Kdp, "Differential Phase (L2)".into(), "deg".into()),
        "RHO" => (
            ProductKind::CorrelationCoefficient,
            "Correlation Coefficient (L2)".into(),
            "".into(),
        ),
        "SRM" => (
            ProductKind::Velocity,
            "Storm-Relative Velocity (derived)".into(),
            "m/s".into(),
        ),
        "ROT" => (
            ProductKind::Rotation,
            "Rotation / Azimuthal Shear (derived)".into(),
            "m/s/km".into(),
        ),
        "CREF" => (
            ProductKind::Reflectivity,
            "Composite Reflectivity (derived)".into(),
            "dBZ".into(),
        ),
        "VIL" => (ProductKind::Vil, "Vertically Integrated Liquid (derived)".into(), "kg/m²".into()),
        "ET" => (ProductKind::EchoTops, "Echo Tops (derived)".into(), "kft".into()),
        _ => (ProductKind::Reflectivity, "Base Reflectivity (L2)".into(), "dBZ".into()),
    }
}

/// The storm motion a storm-relative render subtracts.
#[derive(Clone, Copy, Debug, PartialEq)]
struct StormMotion {
    /// Direction the storm moves FROM, degrees true (the way wind is quoted).
    from_deg: f32,
    speed_ms: f32,
}

/// Used only when a caller asks for bare `SRM` with no motion attached. The
/// app always attaches one (NOAA's storm-track motion, the sounding's
/// estimate, or the user's own), so this is a last resort, not a guess the
/// app makes on anyone's behalf (#70).
const DEFAULT_STORM_MOTION: StormMotion = StormMotion { from_deg: 240.0, speed_ms: 12.0 };

/// Fastest storm motion accepted, m/s. Anything above this is a typo or a
/// unit mix-up, not weather: the fastest recorded storms are under 50 m/s.
const MAX_STORM_SPEED_MS: f32 = 60.0;

/// The moment name without any parameters, e.g. `SRM` for `SRM@240/12.0`.
fn base_moment(moment: &str) -> &str {
    moment.split_once('@').map_or(moment, |(base, _)| base)
}

/// Split a moment name into its base and, for storm-relative velocity, the
/// storm motion to subtract.
///
/// The motion rides in the name as `SRM@<from_deg>/<speed_ms>`, e.g.
/// `SRM@240/12.0`, so every path that takes a moment (frame, viewport,
/// sample, inspect, 3D) gets it without each one growing a parameter, and
/// any cache keyed by the moment name tells two motions apart.
fn parse_moment(moment: &str) -> Result<(&str, Option<StormMotion>), String> {
    let Some((base, params)) = moment.split_once('@') else {
        return Ok((moment, None));
    };
    if base != "SRM" {
        return Err(format!("moment {base} takes no parameters"));
    }
    let bad = || format!("storm motion '{params}' is not <from_deg>/<speed_ms>");
    let (deg, speed) = params.split_once('/').ok_or_else(bad)?;
    let from_deg: f32 = deg.trim().parse().map_err(|_| bad())?;
    let speed_ms: f32 = speed.trim().parse().map_err(|_| bad())?;
    if !from_deg.is_finite() || !speed_ms.is_finite() {
        return Err(bad());
    }
    if !(0.0..=MAX_STORM_SPEED_MS).contains(&speed_ms) {
        return Err(format!("storm speed {speed_ms} m/s is out of range"));
    }
    Ok((
        base,
        Some(StormMotion { from_deg: from_deg.rem_euclid(360.0), speed_ms }),
    ))
}

/// One velocity cut, unfolded. Level 2 velocity is what the RDA measured,
/// before the RPG dealiases it, so anything faster than the cut's Nyquist
/// velocity arrives folded to the wrong sign; the strongest side of a
/// tornado couplet is the usual victim. A cut with no Nyquist velocity in
/// the file comes back as measured. Kept with the volume once worked out
/// (a few tens of milliseconds a cut), so panning and zooming stay quick.
fn dealiased_velocity(vol: &level2::Level2Volume, index: usize) -> Result<Sweep, String> {
    let key = ("dealiased VEL", index);
    if let Some(s) = vol.derived.lock().unwrap().get(&key) {
        return Ok((**s).clone());
    }
    let (s, nyq) = vol
        .sweep_and_nyquist("VEL", index)
        .ok_or_else(|| format!("VEL cut {index} not in volume"))?;
    let s = crate::process::dealias::dealias_region(&s, nyq);
    vol.derived.lock().unwrap().insert(key, std::sync::Arc::new(s.clone()));
    Ok(s)
}

/// Every velocity cut, unfolded, lowest elevation first. Only cuts already
/// unfolded for the map are reused; the rest are not kept, since a whole
/// volume of them would be tens of megabytes held for one 3D open.
fn dealiased_velocity_cuts(vol: &level2::Level2Volume) -> Vec<Sweep> {
    let mut out: Vec<Sweep> = (0..vol.cuts_for("VEL").len())
        .filter_map(|i| {
            if let Some(s) = vol.derived.lock().unwrap().get(&("dealiased VEL", i)) {
                return Some((**s).clone());
            }
            let (s, nyq) = vol.sweep_and_nyquist("VEL", i)?;
            Some(crate::process::dealias::dealias_region(&s, nyq))
        })
        .collect();
    out.sort_by(|a, b| a.elevation_deg.total_cmp(&b.elevation_deg));
    out
}

/// Resolve a real or derived moment into a renderable sweep.
fn level2_sweep(
    vol: &level2::Level2Volume,
    moment: &str,
    index: usize,
) -> Result<Sweep, String> {
    let (moment, motion) = parse_moment(moment)?;
    match moment {
        "VEL" => dealiased_velocity(vol, index),
        "SRM" => {
            let s = dealiased_velocity(vol, index)?;
            let m = motion.unwrap_or(DEFAULT_STORM_MOTION);
            Ok(crate::process::storm_relative(&s, m.from_deg, m.speed_ms))
        }
        "ROT" => {
            let s = dealiased_velocity(vol, index)?;
            Ok(crate::process::azimuthal_shear(&s))
        }
        "CREF" | "VIL" | "ET" => {
            let cuts = vol.all_sweeps("REF");
            let vp = crate::process::volume_products(&cuts)
                .ok_or_else(|| "no reflectivity cuts in volume".to_string())?;
            Ok(match moment {
                "CREF" => vp.composite,
                "VIL" => vp.vil,
                _ => vp.echo_tops,
            })
        }
        _ => vol
            .sweep(moment, index)
            .ok_or_else(|| format!("moment {moment} cut {index} not in volume")),
    }
}

fn frame_from_sweep(
    sweep: &Sweep,
    kind: ProductKind,
    product_code: i32,
    name: String,
    unit: String,
    vcp: i32,
    image_size: u32,
) -> Result<RadarFrame, String> {
    let table = ColorTable::default_for(kind);
    let img = render::rasterize_sweep(sweep, &table, image_size)
        .ok_or_else(|| "no radial data".to_string())?;
    build_frame(sweep, img, product_code, name, unit, vcp)
}

fn build_frame(
    sweep: &Sweep,
    img: render::GeoImage,
    product_code: i32,
    name: String,
    unit: String,
    vcp: i32,
) -> Result<RadarFrame, String> {
    Ok(RadarFrame {
        product_code,
        product_name: name,
        unit,
        site_lat: sweep.site_lat,
        site_lon: sweep.site_lon,
        timestamp: sweep.timestamp,
        elevation_deg: sweep.elevation_deg,
        vcp,
        width: img.width,
        height: img.height,
        png: encode_png(img.width, img.height, &img.pixels)?,
        north: img.north,
        south: img.south,
        east: img.east,
        west: img.west,
    })
}

/// Render a 3D volume view of a Level 2 volume's reflectivity as a PNG.
/// Camera orbits the radar: yaw/pitch in degrees, zoom 1.0 = whole volume.
#[allow(clippy::too_many_arguments)]
pub fn render_volume3d(
    data: Vec<u8>,
    yaw_deg: f32,
    pitch_deg: f32,
    zoom: f32,
    dbz_min: f32,
    width: u32,
    height: u32,
) -> Result<Volume3DFrame, String> {
    let vol = decode_volume(&data)?;
    let cuts = vol.all_sweeps("REF");
    let grid = crate::process::grid3d::build_grid(&cuts, 384, 40, 120_000.0, 16_000.0)
        .ok_or_else(|| "no reflectivity cuts in volume".to_string())?;
    let img = crate::render::volume3d::render_volume(
        &grid, yaw_deg, pitch_deg, zoom, dbz_min, width, height, 4.0,
    );
    Ok(Volume3DFrame {
        width: img.width,
        height: img.height,
        png: encode_png(img.width, img.height, &img.rgba)?,
        timestamp: cuts.first().map(|c| c.timestamp).unwrap_or(0),
    })
}

/// A rendered 3D volume frame.
pub struct Volume3DFrame {
    pub width: u32,
    pub height: u32,
    pub png: Vec<u8>,
    pub timestamp: i64,
}

// ---------------------------------------------------------------------------
// 3D fly-through session (GPU raymarcher with CPU-built grids)
// ---------------------------------------------------------------------------

use crate::process::grid3d::{build_grid_encoded, Grid3D, GridEncode, ENCODE_DBZ};
use std::collections::BTreeMap;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Mutex;

struct Vol3DSession {
    grid: Grid3D,
    moment: String,
    gpu: Option<crate::render::gpu3d::GpuVolume>,
    site_lat: f64,
    site_lon: f64,
    /// Antenna height above sea level, metres. The grid's z is height above
    /// the antenna, so this is what a sea-level heightfield has to be shifted
    /// by to share the axis.
    antenna_alt_m: f64,
    /// The two ways of filtering, held so either can be changed without the
    /// caller having to resend the other.
    threshold: f32,
    hidden_classes: Vec<u8>,
}

// One session for the whole process, which holds only because 3D is a
// full-screen route: opening it leaves the workspace, so there is never a
// second viewer. If 3D ever becomes a pane, this needs the handle-per-caller
// treatment the inspect sessions below got, and for the same reason — the
// second opener would silently take over the first one's volume.
static VOL3D: Mutex<Option<Vol3DSession>> = Mutex::new(None);

const Z_EXAG: f32 = 4.0;

fn grid_encode_for(moment: &str) -> GridEncode {
    match moment {
        "VEL" | "SRM" => GridEncode { scale: 2.0, offset: 128.0, min_show: -999.0, no_echo: 0.0 },
        "ZDR" => GridEncode { scale: 16.0, offset: 66.0, min_show: -3.9, no_echo: 0.0 },
        "RHO" => GridEncode { scale: 200.0, offset: -35.0, min_show: 0.2, no_echo: 1.0 },
        _ => ENCODE_DBZ,
    }
}

/// Palette + opacity transfer for the 3D view, keyed by moment + threshold.
/// Grid the three dual-pol moments on a shared lattice and classify.
///
/// All three are required: classifying from one moment is guesswork, so a
/// volume without ZDR or RHO (a legacy, non-dual-pol scan) is an error rather
/// than a degraded picture.
pub fn build_hca_grid(vol: &level2::Level2Volume) -> Result<Grid3D, String> {
    use crate::process::hca;
    const NXY: usize = 384;
    const NZ: usize = 40;
    const EXT: f32 = 120_000.0;
    const TOP: f32 = 16_000.0;

    let dec = |e: GridEncode| move |raw: u8| (raw as f32 - e.offset) / e.scale;
    let grid_for = |m: &str| -> Result<(Grid3D, GridEncode), String> {
        let cuts = vol.all_sweeps(m);
        if cuts.is_empty() {
            return Err(format!(
                "this volume has no {m}, so it cannot be classified \
                 (dual-pol moments are needed)"
            ));
        }
        let enc = grid_encode_for(m);
        let g = build_grid_encoded(&cuts, NXY, NZ, EXT, TOP, enc)
            .ok_or_else(|| format!("no usable {m} cuts in volume"))?;
        Ok((g, enc))
    };

    let (z, ez) = grid_for("REF")?;
    let (zdr, ezdr) = grid_for("ZDR")?;
    let (rho, erho) = grid_for("RHO")?;

    let melt = hca::detect_melting_level(&z, &rho, dec(ez), dec(erho));
    Ok(hca::build_grid_hca(
        &z,
        &zdr,
        &rho,
        dec(ez),
        dec(ezdr),
        dec(erho),
        melt,
    ))
}

/// [`hidden`] carries class ids the classified field is not to draw; it is
/// ignored by every continuous field, which filters on [`threshold`] instead.
fn palette_3d(moment: &str, threshold: f32, hidden: &[u8]) -> [[u8; 4]; 256] {
    if moment == "HCA" {
        use crate::process::hca::Class;
        // Discrete classes, so the table is a lookup rather than a ramp and
        // `threshold` has no meaning here: there is no continuous floor to
        // raise, and any ordering of the classes to slide along would be one
        // we invented. The key is the filter instead, and `hidden` is
        // whichever classes have been switched off in it — an arbitrary set,
        // not a cutoff, so "graupel and hail only" is reachable.
        let mut pal = [[0u8; 4]; 256];
        for c in Class::ALL {
            if hidden.contains(&(c as u8)) {
                continue;
            }
            let quiet = matches!(c, Class::GroundClutter | Class::Biological);
            let [r, g, b] = c.color();
            pal[c as usize] = [r, g, b, if quiet { 90 } else { 150 }];
        }
        return pal;
    }
    let enc = grid_encode_for(moment);
    let kind = match moment {
        "VEL" | "SRM" => ProductKind::Velocity,
        "ZDR" => ProductKind::Zdr,
        "RHO" => ProductKind::CorrelationCoefficient,
        _ => ProductKind::Reflectivity,
    };
    let table = ColorTable::default_for(kind);
    let mut pal = [[0u8; 4]; 256];
    for raw in 2..256usize {
        let v = (raw as f32 - enc.offset) / enc.scale;
        // Opacity (0..1, scaled in-shader): strong signal = more opaque.
        let a = match moment {
            "VEL" | "SRM" => {
                let thr = threshold * 0.6; // slider 0-50 -> 0-30 m/s
                ((v.abs() - thr) / 20.0).clamp(0.0, 0.85)
            }
            // ZDR is interesting when it departs from zero in either
            // direction, so filter on magnitude (slider 0-50 -> 0-8 dB).
            "ZDR" => {
                let thr = threshold * 0.16;
                if v.abs() < thr {
                    0.0
                } else {
                    ((v.abs() - thr) / 3.0).clamp(0.04, 0.75)
                }
            }
            // For CC the signal is *low* values (debris, melting layer,
            // non-meteorological), so the slider raises a ceiling instead:
            // 0 shows everything, 50 isolates CC below ~0.5.
            "RHO" => {
                let ceiling = 1.05 - threshold * 0.011;
                if v > ceiling {
                    0.0
                } else {
                    ((ceiling - v) / 0.25).clamp(0.04, 0.8)
                }
            }
            _ => {
                if v < threshold {
                    0.0
                } else {
                    ((v - threshold) / 25.0).clamp(0.03, 1.0)
                }
            }
        };
        if a > 0.0 {
            let c = table.sample(v);
            pal[raw] = [c[0], c[1], c[2], (a * 255.0) as u8];
        }
    }
    pal
}

/// Session info returned by [`volume3d_open`].
pub struct Volume3DInfo {
    pub gpu: bool,
    pub half_extent_m: f32,
    /// Vertical extent in *exaggerated* world units used by the camera.
    pub top_m: f32,
}

/// Build (or rebuild) the 3D session for one volume + moment.
///
/// `hidden_classes` applies to the classified field only, and is passed in at
/// open rather than set afterwards so switching fields cannot flash a frame
/// with the switched-off classes back on.
pub fn volume3d_open(
    data: Vec<u8>,
    moment: String,
    threshold: f32,
    hidden_classes: Vec<u8>,
) -> Result<Volume3DInfo, String> {
    let vol = decode_volume(&data)?;
    let (base, motion) = parse_moment(&moment)?;
    let moment = base.to_string();
    let cuts = match moment.as_str() {
        // Classification needs three moments at once; `cuts` is only used
        // below for the cone-of-silence limit, so reflectivity stands in.
        "HCA" => vol.all_sweeps("REF"),
        "SRM" => {
            let m = motion.unwrap_or(DEFAULT_STORM_MOTION);
            dealiased_velocity_cuts(&vol)
                .iter()
                .map(|s| crate::process::storm_relative(s, m.from_deg, m.speed_ms))
                .collect::<Vec<_>>()
        }
        "VEL" => dealiased_velocity_cuts(&vol),
        m @ ("ZDR" | "RHO") => vol.all_sweeps(m),
        _ => vol.all_sweeps("REF"),
    };
    let categorical = moment == "HCA";
    let grid = if categorical {
        build_hca_grid(&vol)?
    } else {
        build_grid_encoded(&cuts, 384, 40, 120_000.0, 16_000.0, grid_encode_for(&moment))
            .ok_or_else(|| format!("no {moment} cuts in volume"))?
    };
    let pal = palette_3d(&moment, threshold, &hidden_classes);
    // The top cut is where the cone of silence begins.
    let el_max = cuts
        .iter()
        .map(|c| c.elevation_deg)
        .fold(f32::MIN, f32::max);
    let mut gpu = crate::render::gpu3d::GpuVolume::new(&grid, &pal, Z_EXAG, categorical).ok();
    if let Some(g) = gpu.as_mut() {
        g.set_beam_limits(el_max);
    }
    let info = Volume3DInfo {
        gpu: gpu.is_some(),
        half_extent_m: grid.half_extent_m,
        top_m: grid.top_m * Z_EXAG,
    };
    *VOL3D.lock().unwrap() = Some(Vol3DSession {
        grid,
        moment,
        gpu,
        site_lat: vol.site_lat,
        site_lon: vol.site_lon,
        antenna_alt_m: vol.antenna_alt_m,
        threshold,
        hidden_classes,
    });
    Ok(info)
}

/// Update the opacity threshold without rebuilding the grid.
pub fn volume3d_set_threshold(threshold: f32) -> Result<(), String> {
    let mut guard = VOL3D.lock().unwrap();
    let s = guard.as_mut().ok_or("no 3D session")?;
    s.threshold = threshold;
    s.repaint();
    Ok(())
}

/// Show or hide individual classes of the classified field, by class id.
///
/// An arbitrary set rather than a cutoff: the classes have no natural order
/// to slide along — is graupel more or less than heavy rain? — and picking
/// one would decide for the user which combinations are reachable. Hiding
/// everything but graupel and hail is a reasonable thing to want.
pub fn volume3d_set_hidden_classes(classes: Vec<u8>) -> Result<(), String> {
    let mut guard = VOL3D.lock().unwrap();
    let s = guard.as_mut().ok_or("no 3D session")?;
    s.hidden_classes = classes;
    s.repaint();
    Ok(())
}

impl Vol3DSession {
    /// Rebuild the palette from whatever the filters are now. The grid is
    /// untouched, so this is a table upload rather than a re-grid.
    fn repaint(&self) {
        if let Some(gpu) = &self.gpu {
            gpu.update_palette(&palette_3d(&self.moment, self.threshold, &self.hidden_classes));
        }
    }
}

/// A raw (unencoded) RGBA frame for fast display.
pub struct RawFrame {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

/// Render one free-fly frame from the open 3D session.
#[allow(clippy::too_many_arguments)]
pub fn volume3d_render_fly(
    eye_x: f32,
    eye_y: f32,
    eye_z: f32,
    yaw_deg: f32,
    pitch_deg: f32,
    clip: Vec<f32>,
    width: u32,
    height: u32,
) -> Result<RawFrame, String> {
    let guard = VOL3D.lock().unwrap();
    let s = guard.as_ref().ok_or("no 3D session")?;
    let gpu = s.gpu.as_ref().ok_or("no GPU in session")?;
    let c = |i: usize, d: f32| clip.get(i).copied().unwrap_or(d);
    let rgba = gpu.render(
        &crate::render::gpu3d::FlyParams {
            eye: [eye_x, eye_y, eye_z],
            yaw_deg,
            pitch_deg,
            fov_deg: 55.0,
            clip_min: [c(0, 0.0), c(1, 0.0), c(2, 0.0)],
            clip_max: [c(3, 1.0), c(4, 1.0), c(5, 1.0)],
        },
        width,
        height,
    )?;
    Ok(RawFrame {
        width,
        height,
        rgba,
    })
}

/// Decode an MRMS national mosaic (gzipped GRIB2) and render the given
/// Web Mercator view box. One decode covers the whole CONUS.
#[allow(clippy::too_many_arguments)]
pub fn render_mrms_view(
    data: Vec<u8>,
    north: f64,
    south: f64,
    east: f64,
    west: f64,
    width: u32,
    height: u32,
) -> Result<RadarFrame, String> {
    let grid = decode_mosaic(&data)?;
    let table = ColorTable::reflectivity_default();
    let img = render::rasterize_latlon_view(&grid, &table, north, south, east, west, width, height)
        .ok_or_else(|| "empty view".to_string())?;
    Ok(RadarFrame {
        product_code: 0,
        product_name: "National Mosaic (MRMS)".into(),
        unit: "dBZ".into(),
        site_lat: (grid.north + grid.south) * 0.5,
        site_lon: (grid.east + grid.west) * 0.5,
        timestamp: grid.timestamp,
        elevation_deg: 0.0,
        vcp: 0,
        width: img.width,
        height: img.height,
        png: encode_png(img.width, img.height, &img.pixels)?,
        north: img.north,
        south: img.south,
        east: img.east,
        west: img.west,
    })
}

/// Render an HRRR model field into a view box.
///
/// `data` is one GRIB2 message — a single field pulled out of the hourly file
/// by byte range, not the whole 130 MB of it.
///
/// The returned frame carries the model's **run time** in `timestamp`, not
/// the time it was fetched. Everything else this engine renders was measured
/// by an instrument; this was computed by a forecast model, and a caller that
/// cannot tell the difference will draw it as though it were an observation.
/// The last decoded model field, kept so panning does not re-decode it.
///
/// Unlike the inspect sessions this is a **memo, not a session**: it holds no
/// caller identity, a miss only costs the work it saved, and the same bytes
/// always give the same field. Four panes rendering one field share the
/// decode instead of paying 25 ms each, and there is nothing here for a
/// second caller to take over — which is exactly what made a single global
/// inspect session a bug and makes this one safe.
static FIELD_MEMO: Mutex<Option<(u64, std::sync::Arc<crate::grib2::Grib2Field>)>> =
    Mutex::new(None);

/// FNV-1a over the message. Half a millisecond against a 25 ms decode, and
/// hashing the whole buffer rather than sampling it means a hit cannot be a
/// different field that happened to start the same way.
fn field_key(data: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in data {
        h ^= b as u64;
        h = h.wrapping_mul(0x0000_0100_0000_01b3);
    }
    h ^ data.len() as u64
}

/// The last decoded Level 2 volume, for the same reason as [`FIELD_MEMO`].
///
/// Reading one costs about 580 ms, nine tenths of it bzip2, and every entry
/// point here parses from bytes: rendering a view, sampling a point, opening
/// the cursor, opening 3D, listing the cuts. Watching one frame and
/// long-pressing to read a value used to pay that twice over, and panning
/// paid it again for every frame on screen.
///
/// This used to be a single slot, on the reasoning that four panes comparing
/// one scan all want the same volume. That holds for a still frame, but every
/// pan or zoom settle re-renders the whole loop, and a 4-frame Level 2 loop
/// steps through four different volumes: each one evicted the last, so every
/// settle decoded every frame again. With four 8 MB KATX volumes that was
/// 0.9 to 1.25 s per settle against ~50 ms per frame already parsed (#66).
///
/// So it holds a loop's worth, least recently used out first, under a byte
/// budget so a phone never holds more than a few hundred megabytes of parsed
/// radials however many panes are open. The newest entry is always kept,
/// even over budget: a volume that is too big to cache is still being used.
///
/// A memo, not a session: no caller identity, and a miss only costs the work
/// it saved.
static VOLUME_MEMO: Mutex<LruCache<level2::Level2Volume>> = Mutex::new(LruCache::new());

/// Most volumes kept at once: the app's longest Level 2 loop (4 frames), with
/// room for a second site's loop when two panes watch different radars.
const VOLUME_CACHE_MAX: usize = 8;

/// Byte budget for parsed volumes. A parsed volume is far bigger than its
/// file: a 3.4 MB KICX scan came to about 47 MB of radials, and a busy 8 MB
/// one can pass 100 MB. A phone gets less than a desktop, because Android
/// kills a background app that holds too much; there a loop of the heaviest
/// volumes may not all fit, and the oldest frames fall back to decoding.
#[cfg(target_os = "android")]
const VOLUME_CACHE_BYTES: usize = 384 << 20;
#[cfg(not(target_os = "android"))]
const VOLUME_CACHE_BYTES: usize = 1024 << 20;

/// A small least-recently-used cache keyed by content hash, oldest first.
/// Generic only so its eviction can be tested without real volumes.
struct LruCache<T> {
    entries: Vec<(u64, std::sync::Arc<T>, usize)>,
}

impl<T> LruCache<T> {
    const fn new() -> Self {
        Self {
            entries: Vec::new(),
        }
    }

    fn get(&mut self, key: u64) -> Option<std::sync::Arc<T>> {
        let i = self.entries.iter().position(|(k, _, _)| *k == key)?;
        let entry = self.entries.remove(i);
        let v = entry.1.clone();
        self.entries.push(entry);
        Some(v)
    }

    fn insert(&mut self, key: u64, v: std::sync::Arc<T>, bytes: usize) {
        self.insert_within(key, v, bytes, VOLUME_CACHE_MAX, VOLUME_CACHE_BYTES);
    }

    /// [`Self::insert`] under limits of the caller's own.
    fn insert_within(
        &mut self,
        key: u64,
        v: std::sync::Arc<T>,
        bytes: usize,
        max_entries: usize,
        max_bytes: usize,
    ) {
        self.entries.retain(|(k, _, _)| *k != key);
        self.entries.push((key, v, bytes));
        self.evict(max_entries, max_bytes);
    }

    /// Drop the least recently used entries until both limits hold, never
    /// dropping the newest one.
    fn evict(&mut self, max_entries: usize, max_bytes: usize) {
        while self.entries.len() > 1
            && (self.entries.len() > max_entries
                || self.entries.iter().map(|e| e.2).sum::<usize>() > max_bytes)
        {
            self.entries.remove(0);
        }
    }
}

/// Parsed national mosaics, for the same reason as [`VOLUME_MEMO`].
///
/// Every pan or zoom settle on the mosaic re-renders the whole loop, and each
/// frame used to unzip and unpack its GRIB2 again: about 120 ms a frame,
/// against under 10 ms to draw the view from a grid already held. Pooled
/// grids are a few megabytes each, so a loop's worth costs little.
static MOSAIC_MEMO: Mutex<LruCache<crate::mrms::LatLonGrid>> = Mutex::new(LruCache::new());

/// A mosaic loop is six frames; two spare for the next scans as they land.
const MOSAIC_CACHE_MAX: usize = 8;
const MOSAIC_CACHE_BYTES: usize = 128 << 20;

/// Parse an MRMS mosaic, reusing a recent one when the bytes match.
fn decode_mosaic(data: &[u8]) -> Result<std::sync::Arc<crate::mrms::LatLonGrid>, String> {
    let key = volume_key(data);
    if let Some(g) = MOSAIC_MEMO.lock().unwrap().get(key) {
        return Ok(g);
    }
    let grid = std::sync::Arc::new(crate::mrms::parse(data, 3).map_err(|e| e.to_string())?);
    let bytes = grid.data.len();
    MOSAIC_MEMO.lock().unwrap().insert_within(
        key,
        grid.clone(),
        bytes,
        MOSAIC_CACHE_MAX,
        MOSAIC_CACHE_BYTES,
    );
    Ok(grid)
}

/// Parse a Level 2 volume, reusing a recent one when the bytes match.
fn decode_volume(data: &[u8]) -> Result<std::sync::Arc<level2::Level2Volume>, String> {
    let key = volume_key(data);
    if let Some(v) = VOLUME_MEMO.lock().unwrap().get(key) {
        return Ok(v);
    }
    // Parsed outside the lock: two panes decoding two different volumes at
    // once should not wait on each other's bzip2.
    let vol = std::sync::Arc::new(level2::parse(data).map_err(|e| e.to_string())?);
    let bytes = vol.approx_bytes();
    VOLUME_MEMO.lock().unwrap().insert(key, vol.clone(), bytes);
    Ok(vol)
}

/// Hash of a whole Level 2 file, eight bytes at a time.
///
/// Every render, sample and cursor call hashes its volume to find it, and a
/// loop settle makes several of those per frame. Byte-at-a-time FNV over
/// 10 MB is about 10 ms; taking a word per step is several times quicker and
/// still covers every byte, so a hit cannot be a different volume that
/// happens to share a header.
fn volume_key(data: &[u8]) -> u64 {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325 ^ data.len() as u64;
    let mut words = data.chunks_exact(8);
    for w in &mut words {
        let v = u64::from_le_bytes(w.try_into().unwrap());
        h = (h ^ v).wrapping_mul(0x9e37_79b9_7f4a_7c15);
        h ^= h >> 29;
    }
    for &b in words.remainder() {
        h = (h ^ b as u64).wrapping_mul(0x0000_0100_0000_01b3);
    }
    h
}

fn decode_field(data: &[u8]) -> Result<std::sync::Arc<crate::grib2::Grib2Field>, String> {
    let key = field_key(data);
    if let Some((k, f)) = FIELD_MEMO.lock().unwrap().as_ref() {
        if *k == key {
            return Ok(f.clone());
        }
    }
    let field = std::sync::Arc::new(crate::grib2::parse(data).map_err(|e| e.to_string())?);
    *FIELD_MEMO.lock().unwrap() = Some((key, field.clone()));
    Ok(field)
}

pub fn render_cape_view(
    data: Vec<u8>,
    north: f64,
    south: f64,
    east: f64,
    west: f64,
    width: u32,
    height: u32,
) -> Result<RadarFrame, String> {
    let field = decode_field(&data)?;
    let table = ColorTable::cape_default();
    let img = render::rasterize_lambert_view(
        &field, &table, north, south, east, west, width, height,
    )
    .ok_or_else(|| "empty view".to_string())?;
    // The view's own centre. There is no site for a model field, and a
    // caller reading site_lat expects somewhere meaningful rather than
    // the Gulf of Guinea.
    let clat = (img.north + img.south) * 0.5;
    let clon = (img.east + img.west) * 0.5;
    Ok(RadarFrame {
        product_code: 0,
        product_name: "CAPE (HRRR model)".into(),
        unit: "J/kg".into(),
        site_lat: clat,
        site_lon: clon,
        timestamp: field.run_time,
        elevation_deg: 0.0,
        vcp: 0,
        width: img.width,
        height: img.height,
        png: encode_png(img.width, img.height, &img.pixels)?,
        north: img.north,
        south: img.south,
        east: img.east,
        west: img.west,
    })
}

/// Drape a basemap image on the 3D ground plane. The image must cover the
/// volume's horizontal extent exactly, north-up, as RGBA8.
pub fn volume3d_set_ground(rgba: Vec<u8>, width: u32, height: u32) -> Result<(), String> {
    let mut guard = VOL3D.lock().unwrap();
    let s = guard.as_mut().ok_or("no 3D session")?;
    if let Some(gpu) = s.gpu.as_mut() {
        gpu.set_ground(&rgba, width, height);
    }
    Ok(())
}

/// Draw the cone of silence — the unsampled column above the radar's top cut
/// — as a translucent haze, so you can see what the radar cannot.
pub fn volume3d_show_cone(show: bool) -> Result<(), String> {
    let mut guard = VOL3D.lock().unwrap();
    let s = guard.as_mut().ok_or("no 3D session")?;
    if let Some(gpu) = s.gpu.as_mut() {
        gpu.set_show_cone(show);
    }
    Ok(())
}

/// Give the ground relief. `heights` is metres above sea level on a north-up
/// grid covering the same extent as the basemap, row-major from the north
/// edge. Pass an empty slice to go back to a flat plane.
pub fn volume3d_set_terrain(heights: Vec<f32>, width: u32, height: u32) -> Result<(), String> {
    let mut guard = VOL3D.lock().unwrap();
    let s = guard.as_mut().ok_or("no 3D session")?;
    // Heights arrive above sea level; the volume's z is above the antenna.
    let alt = s.antenna_alt_m as f32;
    if let Some(gpu) = s.gpu.as_mut() {
        if heights.is_empty() {
            gpu.clear_terrain();
        } else {
            gpu.set_terrain(&heights, width, height, alt);
        }
    }
    Ok(())
}

/// Geographic bounds of the open 3D session's ground plane, so the app can
/// fetch matching map tiles: [north, south, east, west].
pub fn volume3d_ground_bounds() -> Result<Vec<f64>, String> {
    let guard = VOL3D.lock().unwrap();
    let s = guard.as_ref().ok_or("no 3D session")?;
    let ex = s.grid.half_extent_m as f64;
    let lat = s.site_lat;
    let dlat = ex / 111_320.0;
    let dlon = ex / (111_320.0 * lat.to_radians().cos().abs().max(0.01));
    Ok(vec![lat + dlat, lat - dlat, s.site_lon + dlon, s.site_lon - dlon])
}

/// One projected position along a storm's forecast path.
pub struct TrackPoint {
    pub minutes: f32,
    pub lat: f64,
    pub lon: f64,
}

/// A storm cell as the NWS's own SCIT reports it.
pub struct StormTrack {
    /// The NWS cell id, e.g. "O8". Stable between volumes, so a cell can be
    /// followed by name across scans.
    pub id: String,
    pub lat: f64,
    pub lon: f64,
    /// False when the cell has no movement solution yet; the motion fields
    /// are then meaningless and `forecast` is empty.
    pub tracked: bool,
    pub speed_kt: f32,
    /// Degrees true the storm is heading toward. The product quotes the
    /// direction it comes *from*, like wind; this is the opposite, which is
    /// what an arrow points along.
    pub heading_deg: f32,
    pub forecast: Vec<TrackPoint>,
    /// NWS forecast track error in nautical miles, where given.
    pub error_nm: f32,
}

/// Read storm tracks out of a Level 3 STI product (code 58).
///
/// These are NOAA's, not ours: the NWS runs SCIT across seven reflectivity
/// thresholds with full vertical integration and publishes the result, which
/// beats anything derivable here from a single threshold on one 2D field, and
/// carries a forecast error estimate we could not produce at all.
pub fn storm_tracks(data: Vec<u8>) -> Result<Vec<StormTrack>, String> {
    let f = level3::parse(&data).map_err(|e| e.to_string())?;
    let tab = f
        .tabular
        .as_deref()
        .ok_or("this product carries no storm table")?;
    Ok(
        crate::process::sti::parse(tab, f.site_lat, f.site_lon)
            .into_iter()
            .map(|c| StormTrack {
                id: c.id,
                lat: c.lat,
                lon: c.lon,
                tracked: c.movement.is_some(),
                speed_kt: c.movement.map_or(0.0, |m| m.speed_kt),
                heading_deg: c.movement.map_or(0.0, |m| m.heading_deg()),
                forecast: c
                    .forecast
                    .into_iter()
                    .map(|p| TrackPoint {
                        minutes: p.minutes,
                        lat: p.lat,
                        lon: p.lon,
                    })
                    .collect(),
                error_nm: c.error_fcst_nm.unwrap_or(0.0),
            })
            .collect(),
    )
}

/// One mesocyclone as the NWS's algorithm reports it.
pub struct MesoHit {
    pub id: String,
    pub lat: f64,
    pub lon: f64,
    /// Strength rank as printed, 1-9 with a trailing L for low-topped.
    /// The NWS treats 5 and above as significant.
    pub rank: String,
    /// The storm cell this belongs to, matching the storm track ids.
    pub storm_id: String,
    /// Peak rotational velocity, knots.
    pub max_rv_kt: f32,
    /// The tornado vortex signature algorithm fired on this circulation.
    pub tvs: bool,
    /// Mesocyclone Strength Index, -1 when absent.
    pub msi: i32,
    /// Motion exactly as the product prints it, e.g. "025/8". Deliberately a
    /// string: the table does not say whether the bearing is the direction of
    /// travel or the direction it came from, and the storm table quotes the
    /// latter. Rendering it as an arrow without knowing would risk pointing
    /// every one of them backwards.
    pub motion: String,
}

/// Read mesocyclone detections from a Level 3 MD product (code 141).
///
/// On a quiet volume the product is a 150-byte shell with no tabular block,
/// which is not an error: it means nothing was detected.
pub fn mesocyclones(data: Vec<u8>) -> Result<Vec<MesoHit>, String> {
    let f = level3::parse(&data).map_err(|e| e.to_string())?;
    let Some(tab) = f.tabular.as_deref() else {
        return Ok(Vec::new());
    };
    Ok(crate::process::mda::parse(tab, f.site_lat, f.site_lon)
        .into_iter()
        .map(|m| MesoHit {
            id: m.id,
            lat: m.lat,
            lon: m.lon,
            rank: m.rank,
            storm_id: m.storm_id,
            max_rv_kt: m.max_rv_kt,
            tvs: m.tvs,
            msi: m.msi.unwrap_or(-1),
            motion: m
                .motion
                .map_or(String::new(), |(d, s)| format!("{d:03.0}/{s:.0}")),
        })
        .collect())
}

/// Import a `.pal` color table; it replaces the built-in palette
/// for whichever product family the file declares. Returns that family.
pub fn install_palette(text: String) -> Result<String, String> {
    crate::palette::install_pal(&text)
}

/// Drop all imported palettes and go back to the built-in ones.
pub fn reset_palettes() {
    crate::palette::clear_custom();
}

// ---------------------------------------------------------------------------
// Inspect sessions: keep a decoded sweep around so an aiming cursor can sample
// it continuously without re-parsing the source file every move.
//
// There is one session per caller, not one per process. Several panes can have
// a cursor up at once, on different sites, products and tilts; a single global
// slot meant whichever pane opened last silently answered everyone else's
// samples, so a reflectivity readout could be showing a velocity number. Each
// open returns a handle and every read takes it back.
// ---------------------------------------------------------------------------

/// What an inspect session holds open: a polar sweep, or an open-format
/// grid, which has no site and no beam to report.
enum Inspected {
    Sweep(Sweep),
    Grid(crate::open_format::ValueGrid),
}

/// A decoded sweep (or grid) held open for sampling, with the unit its
/// values are in.
struct InspectSession {
    data: Inspected,
    unit: String,
}

static INSPECT: Mutex<BTreeMap<u32, InspectSession>> = Mutex::new(BTreeMap::new());

/// Handles are never reused. A `u32` keeps the generated Dart binding a plain
/// `int`, and a session is opened per cursor toggle or reload, so the counter
/// cannot run out inside a process lifetime.
static NEXT_INSPECT: AtomicU32 = AtomicU32::new(1);

/// File a decoded sweep and hand back the handle that reads it.
fn inspect_store(sweep: Sweep, unit: String) -> u32 {
    inspect_store_any(Inspected::Sweep(sweep), unit)
}

fn inspect_store_any(data: Inspected, unit: String) -> u32 {
    let id = NEXT_INSPECT.fetch_add(1, Ordering::Relaxed);
    INSPECT
        .lock()
        .unwrap()
        .insert(id, InspectSession { data, unit });
    id
}

/// Run `f` over the session `id` names.
fn with_inspect<T>(id: u32, f: impl FnOnce(&InspectSession) -> T) -> Result<T, String> {
    let guard = INSPECT.lock().unwrap();
    let session = guard.get(&id).ok_or("no inspect session")?;
    Ok(f(session))
}

/// Open a Level 3 product file for repeated sampling. Returns the session
/// handle to pass to [`inspect_sample`] and [`inspect_site`].
pub fn inspect_open_level3(data: Vec<u8>) -> Result<u32, String> {
    let file = level3::parse(&data).map_err(|e| e.to_string())?;
    let sweep = file
        .to_sweep()
        .ok_or_else(|| "product contains no radial data".to_string())?;
    let unit = file.info.map(|i| i.unit.to_string()).unwrap_or_default();
    Ok(inspect_store(sweep, unit))
}

/// Open a Level 2 moment/cut (including derived pseudo-moments) for
/// repeated sampling. Returns the session handle.
pub fn inspect_open_level2(
    data: Vec<u8>,
    moment: String,
    elevation_index: u32,
) -> Result<u32, String> {
    let vol = decode_volume(&data)?;
    let sweep = level2_sweep(&vol, &moment, elevation_index as usize)?;
    let (_, _, unit) = moment_meta(&moment);
    Ok(inspect_store(sweep, unit))
}

/// Sample the session at a point.
pub fn inspect_sample(session: u32, lat: f64, lon: f64) -> Result<SampleResult, String> {
    with_inspect(session, |s| match &s.data {
        Inspected::Sweep(sweep) => sample_sweep(sweep, s.unit.clone(), lat, lon),
        Inspected::Grid(grid) => SampleResult {
            value: grid.sample(lat, lon),
            range_folded: false,
            unit: s.unit.clone(),
            distance_km: 0.0,
            beam_height_m: 0.0,
            azimuth_deg: 0.0,
            elevation_deg: 0.0,
        },
    })
}

/// Radar site position of the session: [lat, lon]. Empty for a grid, which
/// was not measured from one place.
pub fn inspect_site(session: u32) -> Result<Vec<f64>, String> {
    with_inspect(session, |s| match &s.data {
        Inspected::Sweep(sweep) => vec![sweep.site_lat, sweep.site_lon],
        Inspected::Grid(_) => vec![],
    })
}

/// Drop a session and free its sweep. Closing a handle that is already gone
/// is not an error: a caller shutting down should not have to care whether an
/// open it started ever finished.
pub fn inspect_close(session: u32) {
    INSPECT.lock().unwrap().remove(&session);
}

/// How many sessions are open. For tests — the UI has no use for it.
pub fn inspect_open_count() -> usize {
    INSPECT.lock().unwrap().len()
}

// ---------------------------------------------------------------------------
// The open format: data from someone else's parser, in the neutral shape
// described in docs/open-format.md.
// ---------------------------------------------------------------------------

/// The last parsed open-format file, for the same reason as [`VOLUME_MEMO`]:
/// every entry point parses from bytes, and a JSON sweep is not free to read.
static OPEN_MEMO: Mutex<Option<(u64, std::sync::Arc<crate::open_format::OpenFile>)>> =
    Mutex::new(None);

fn decode_open(data: &[u8]) -> Result<std::sync::Arc<crate::open_format::OpenFile>, String> {
    let key = field_key(data);
    if let Some((k, f)) = OPEN_MEMO.lock().unwrap().as_ref() {
        if *k == key {
            return Ok(f.clone());
        }
    }
    let file = std::sync::Arc::new(crate::open_format::parse(data)?);
    *OPEN_MEMO.lock().unwrap() = Some((key, file.clone()));
    Ok(file)
}

/// Full extent of an open-format file: the data disk for a sweep, the grid's
/// own box for a grid.
fn open_bounds(file: &crate::open_format::OpenFile) -> (f64, f64, f64, f64) {
    match &file.data {
        crate::open_format::OpenData::Polar(s) => render::sweep_bounds(s),
        crate::open_format::OpenData::Grid(g) => (g.north, g.south, g.east, g.west),
    }
}

/// Render an open-format file into a Web Mercator view box.
#[allow(clippy::too_many_arguments)]
pub fn render_open_view(
    data: Vec<u8>,
    north: f64,
    south: f64,
    east: f64,
    west: f64,
    width: u32,
    height: u32,
) -> Result<RadarFrame, String> {
    let file = decode_open(&data)?;
    let table = file.meta.table();
    let (img, site_lat, site_lon, elevation) = match &file.data {
        crate::open_format::OpenData::Polar(s) => (
            render::rasterize_sweep_view(s, &table, north, south, east, west, width, height),
            s.site_lat,
            s.site_lon,
            s.elevation_deg,
        ),
        crate::open_format::OpenData::Grid(g) => (
            render::rasterize_value_grid_view(g, &table, north, south, east, west, width, height),
            (g.north + g.south) * 0.5,
            (g.east + g.west) * 0.5,
            0.0,
        ),
    };
    let img = img.ok_or_else(|| "empty view".to_string())?;
    Ok(RadarFrame {
        product_code: 0,
        product_name: file.meta.name.clone(),
        unit: file.meta.unit.clone(),
        site_lat,
        site_lon,
        timestamp: file.meta.timestamp,
        elevation_deg: elevation,
        vcp: 0,
        width: img.width,
        height: img.height,
        png: encode_png(img.width, img.height, &img.pixels)?,
        north: img.north,
        south: img.south,
        east: img.east,
        west: img.west,
    })
}

/// Render an open-format file's whole extent, the counterpart of
/// [`render_level3_frame`]. `image_size` is the longer side in pixels.
pub fn render_open_frame(data: Vec<u8>, image_size: u32) -> Result<RadarFrame, String> {
    let file = decode_open(&data)?;
    let (n, s, e, w) = open_bounds(&file);
    render_open_view(data, n, s, e, w, image_size, image_size)
}

/// Open an open-format file for the aiming cursor. Returns a session handle,
/// read back with [`inspect_sample`] and [`inspect_site`] like any other.
pub fn inspect_open_custom(data: Vec<u8>) -> Result<u32, String> {
    let file = decode_open(&data)?;
    let unit = file.meta.unit.clone();
    Ok(match &file.data {
        crate::open_format::OpenData::Polar(s) => inspect_store(s.clone(), unit),
        crate::open_format::OpenData::Grid(g) => inspect_store_any(Inspected::Grid(g.clone()), unit),
    })
}

/// The colour scale an open-format file is drawn with: its own `colors` if
/// it brought some, otherwise its product's palette (which a user's `.pal`
/// can replace) — the key always matches the map.
pub fn open_color_scale(data: Vec<u8>) -> Result<ColorScale, String> {
    let file = decode_open(&data)?;
    Ok(scale_from(file.meta.table(), file.meta.unit.clone()))
}

/// One breakpoint of a product's color scale.
pub struct ColorScaleStop {
    pub value: f32,
    pub r: u8,
    pub g: u8,
    pub b: u8,
    pub a: u8,
}

/// Everything the UI needs to draw a key for what the colors mean.
pub struct ColorScale {
    /// Breakpoints in ascending value order.
    pub stops: Vec<ColorScaleStop>,
    /// True when the renderer blends between stops, false when it steps.
    /// The key should be drawn the same way or it will not match the map.
    pub interpolate: bool,
    pub unit: String,
    /// Purple by convention, for bins that are range folded.
    pub rf_r: u8,
    pub rf_g: u8,
    pub rf_b: u8,
}

/// The color scale a product is drawn with, so the key matches the map.
///
/// Pass `moment` for Level 2 and derived products, or leave it empty and pass
/// the Level 3 `product_code` from the rendered frame. Both routes end at the
/// same `ColorTable::default_for`, which is also where a user's imported
/// `.pal` table takes over — so the key follows a custom palette too.
pub fn color_scale(product_code: i32, moment: String) -> Result<ColorScale, String> {
    // Model fields are not radar products: they have no product code and no
    // moment in the Level 2 sense, so they are named here rather than looked
    // up. Asked for by name so the key comes from the engine like every other
    // one -- a key built from constants on the Dart side is the thing
    // invariant 7 exists to prevent.
    if moment == "CAPE" {
        return Ok(scale_from(ColorTable::cape_default(), "J/kg".to_string()));
    }
    let (kind, unit) = if !moment.is_empty() {
        let (kind, _, unit) = moment_meta(&moment);
        (kind, unit)
    } else {
        match level3::products::product_info(product_code as i16) {
            Some(info) => (info.kind, info.unit.to_string()),
            // Code 0 is the MRMS mosaic, which renders as reflectivity.
            None => (ProductKind::Reflectivity, "dBZ".to_string()),
        }
    };

    Ok(scale_from(ColorTable::default_for(kind), unit))
}

fn scale_from(table: ColorTable, unit: String) -> ColorScale {
    ColorScale {
        stops: table
            .stops
            .iter()
            .map(|s| ColorScaleStop {
                value: s.value,
                r: s.color[0],
                g: s.color[1],
                b: s.color[2],
                a: s.color[3],
            })
            .collect(),
        interpolate: table.interpolate,
        unit,
        rf_r: table.rf_color[0],
        rf_g: table.rf_color[1],
        rf_b: table.rf_color[2],
    }
}


#[cfg(test)]
mod tests {
    use super::*;
    use crate::process::hca::Class;

    use crate::level3::ValueDecoder;
    use crate::sweep::{GateData, SweepRadial};

    /// The session map is process-wide, so the tests that count what is open
    /// take turns rather than racing each other's opens.
    static INSPECT_TESTS: Mutex<()> = Mutex::new(());

    /// A one-radial sweep at the given site whose every gate decodes to
    /// `value`, so a sample can be traced back to which sweep answered it.
    fn flat_sweep(site_lat: f64, site_lon: f64, value: f32) -> Sweep {
        Sweep {
            site_lat,
            site_lon,
            first_gate_m: 0.0,
            gate_size_m: 250.0,
            nbins: 400,
            radials: vec![SweepRadial {
                start_az_deg: 0.0,
                delta_az_deg: 360.0,
                data: GateData::U8(vec![2u8; 400]),
            }],
            // raw 2 decodes to `value`.
            decoder: ValueDecoder::LegacyLinear { min: value, inc: 0.0 },
            timestamp: 0,
            elevation_deg: 0.5,
            max_raw: 255,
        }
    }

    /// The bug this replaced: one global slot meant a second pane opening a
    /// cursor took over the first pane's readout, so a reflectivity pane
    /// started reporting velocity numbers with no sign anything was wrong.
    #[test]
    fn two_sessions_answer_from_their_own_sweep() {
        let _turn = INSPECT_TESTS.lock();
        let a = inspect_store(flat_sweep(35.0, -97.0, 40.0), "dBZ".into());
        let b = inspect_store(flat_sweep(41.0, -104.0, -22.0), "kt".into());
        assert_ne!(a, b, "each open gets its own handle");

        // Opening b must not have disturbed a, in value or in unit.
        let sa = inspect_sample(a, 35.1, -97.0).unwrap();
        assert_eq!(sa.value, Some(40.0));
        assert_eq!(sa.unit, "dBZ");

        let sb = inspect_sample(b, 41.1, -104.0).unwrap();
        assert_eq!(sb.value, Some(-22.0));
        assert_eq!(sb.unit, "kt");

        assert_eq!(inspect_site(a).unwrap(), vec![35.0, -97.0]);
        assert_eq!(inspect_site(b).unwrap(), vec![41.0, -104.0]);

        inspect_close(a);
        inspect_close(b);
    }

    /// Closing is what keeps a long session from piling up sweeps, and a
    /// closed handle must not resolve to whatever is opened next.
    #[test]
    fn closing_frees_the_session_and_only_that_session() {
        let _turn = INSPECT_TESTS.lock();
        let before = inspect_open_count();
        let a = inspect_store(flat_sweep(35.0, -97.0, 40.0), "dBZ".into());
        let b = inspect_store(flat_sweep(35.0, -97.0, 10.0), "dBZ".into());
        assert_eq!(inspect_open_count(), before + 2);

        inspect_close(a);
        assert_eq!(inspect_open_count(), before + 1);
        assert!(inspect_sample(a, 35.1, -97.0).is_err());
        assert!(inspect_site(a).is_err());
        assert_eq!(inspect_sample(b, 35.1, -97.0).unwrap().value, Some(10.0));

        // A pane that closes twice on its way out is not an error.
        inspect_close(a);
        inspect_close(b);
        assert_eq!(inspect_open_count(), before);
    }

    /// Handles are not recycled, so a sample that was in flight when the pane
    /// reloaded fails rather than silently reading the new sweep.
    #[test]
    fn a_closed_handle_is_never_handed_out_again() {
        let _turn = INSPECT_TESTS.lock();
        let a = inspect_store(flat_sweep(35.0, -97.0, 40.0), "dBZ".into());
        inspect_close(a);
        let b = inspect_store(flat_sweep(35.0, -97.0, 40.0), "dBZ".into());
        assert_ne!(a, b);
        inspect_close(b);
    }

    /// Sampling without opening is an error, not a panic or a stale value.
    #[test]
    fn an_unknown_handle_is_an_error() {
        let Err(err) = inspect_sample(u32::MAX, 35.0, -97.0) else {
            panic!("an unopened handle sampled successfully");
        };
        assert!(err.contains("no inspect session"), "{err}");
    }

    /// Invariant 7: keys come from the engine, so the scale the UI draws has
    /// to be the one the renderer paints with. A CAPE map with no key is a
    /// picture of colours nobody can put a number to.
    #[test]
    fn cape_has_a_scale_the_ui_can_ask_for() {
        let s = color_scale(0, "CAPE".to_string()).expect("cape scale");
        assert_eq!(s.unit, "J/kg");
        assert!(s.stops.len() >= 5, "too few stops to read a value off");
        // Ascending, or the key draws out of order.
        for w in s.stops.windows(2) {
            assert!(w[0].value < w[1].value, "stops must ascend");
        }
        // Starts above zero: most of the country has some CAPE on a summer
        // afternoon, and colouring all of it paints the whole map.
        assert!(s.stops[0].value >= 100.0, "scale starts too low");
        assert!(
            s.stops.last().unwrap().value >= 3000.0,
            "the top of the scale has to reach genuinely severe values"
        );
    }

    /// The scale must match the table the renderer actually uses, not a
    /// parallel copy that can drift from it.
    #[test]
    fn the_cape_key_matches_the_table_the_renderer_paints_with() {
        let s = color_scale(0, "CAPE".to_string()).unwrap();
        let table = ColorTable::cape_default();
        assert_eq!(s.stops.len(), table.stops.len());
        for (a, b) in s.stops.iter().zip(table.stops.iter()) {
            assert_eq!(a.value, b.value);
            assert_eq!([a.r, a.g, a.b], [b.color[0], b.color[1], b.color[2]]);
        }
    }

    /// The memo is a memo: same bytes in, same field out, and a second caller
    /// cannot take it over the way a session could.
    #[test]
    fn the_field_memo_returns_the_same_field_for_the_same_bytes() {
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../tools/testdata/hrrr_cape.grib2"
        );
        let Ok(data) = std::fs::read(path) else { return };
        let a = decode_field(&data).unwrap();
        let b = decode_field(&data).unwrap();
        assert!(std::sync::Arc::ptr_eq(&a, &b), "the second decode was wasted");
        // A different message must not hit the same entry.
        let mut other = data.clone();
        let n = other.len();
        other[n / 2] ^= 0xff;
        let c = decode_field(&other);
        if let Ok(c) = c {
            assert!(!std::sync::Arc::ptr_eq(&a, &c), "memo returned a stale field");
        }
    }

    fn visible(hidden: &[u8]) -> Vec<Class> {
        let pal = palette_3d("HCA", 0.0, hidden);
        Class::BY_SEVERITY
            .iter()
            .copied()
            .filter(|c| pal[*c as usize][3] > 0)
            .collect()
    }

    #[test]
    fn nothing_hidden_draws_every_class() {
        assert_eq!(visible(&[]).len(), Class::ALL.len());
    }

    /// Hiding one class hides exactly that class. The filter used to be a
    /// single switch over clutter and biological together, so turning off
    /// clutter alone was not expressible.
    #[test]
    fn hiding_one_class_leaves_the_rest_alone() {
        for c in Class::ALL {
            let left = visible(&[c as u8]);
            assert_eq!(left.len(), Class::ALL.len() - 1, "{:?}", c.label());
            assert!(!left.contains(&c), "{:?} still drawn", c.label());
        }
    }

    /// The point of a per-class filter rather than a cutoff: an arbitrary
    /// combination, here the two that mean an updraft.
    #[test]
    fn an_arbitrary_subset_is_reachable() {
        let hide: Vec<u8> = Class::ALL
            .iter()
            .filter(|c| !matches!(c, Class::Graupel | Class::HailRain))
            .map(|c| *c as u8)
            .collect();
        assert_eq!(visible(&hide), vec![Class::Graupel, Class::HailRain]);
    }

    #[test]
    fn hiding_everything_is_allowed_and_empties_the_volume() {
        let all: Vec<u8> = Class::ALL.iter().map(|c| *c as u8).collect();
        assert!(visible(&all).is_empty());
    }

    /// A stale id from an older build must not blank the volume or panic.
    #[test]
    fn unknown_class_ids_are_ignored() {
        assert_eq!(visible(&[0, 200, 255]).len(), Class::ALL.len());
    }

    /// The classified field has no continuous floor, so the threshold slider
    /// must not quietly filter it as well.
    #[test]
    fn the_threshold_does_not_touch_the_classified_field() {
        for thr in [0.0f32, 10.0, 25.0, 50.0] {
            let pal = palette_3d("HCA", thr, &[]);
            let shown = Class::ALL.iter().filter(|c| pal[**c as usize][3] > 0).count();
            assert_eq!(shown, Class::ALL.len(), "threshold {thr}");
        }
    }

    /// Rain before heavy rain before graupel before hail: the order a storm
    /// is read in, and the order the key lists the classes in. Not the order
    /// the palette indices happen to run.
    #[test]
    fn the_reading_order_runs_light_to_heavy() {
        let rank = |c: Class| Class::BY_SEVERITY.iter().position(|&x| x == c).unwrap();
        assert!(rank(Class::LightRain) < rank(Class::HeavyRain));
        assert!(rank(Class::HeavyRain) < rank(Class::Graupel));
        assert!(rank(Class::Graupel) < rank(Class::HailRain));
        assert!(rank(Class::GroundClutter) < rank(Class::Biological));
        assert!(rank(Class::Biological) < rank(Class::IceCrystals));
    }

    /// Every class in the reading order is a class that exists, exactly once.
    #[test]
    fn the_reading_order_is_a_permutation_of_the_classes() {
        let mut a = Class::BY_SEVERITY.to_vec();
        let mut b = Class::ALL.to_vec();
        a.sort_by_key(|c| *c as u8);
        b.sort_by_key(|c| *c as u8);
        assert_eq!(a, b);
    }
}

#[cfg(test)]
mod volume_cache_tests {
    use super::*;
    use std::sync::Arc;

    fn vol() -> Arc<()> {
        Arc::new(())
    }

    fn keys(c: &LruCache<()>) -> Vec<u64> {
        c.entries.iter().map(|e| e.0).collect()
    }
    /// The case that used to thrash: a 4-frame loop re-rendered after a pan.
    /// Every frame of the second pass must be a hit.
    #[test]
    fn a_four_frame_loop_stays_cached() {
        let mut c = LruCache::new();
        for k in 1..=4 {
            c.insert(k, vol(), 50 << 20);
        }
        for k in 1..=4 {
            assert!(c.get(k).is_some(), "frame {k} was evicted");
        }
    }

    #[test]
    fn evicts_least_recently_used_first() {
        let mut c = LruCache::new();
        for k in 1..=3 {
            c.insert(k, vol(), 10);
        }
        c.get(1); // now 2 is the oldest
        c.insert(4, vol(), 10);
        c.evict(3, usize::MAX);
        assert_eq!(keys(&c), vec![3, 1, 4]);
    }

    #[test]
    fn keeps_to_the_byte_budget() {
        let mut c = LruCache::new();
        for k in 1..=4 {
            c.entries.push((k, vol(), 100));
        }
        c.evict(usize::MAX, 250);
        assert_eq!(keys(&c), vec![3, 4]);
    }

    /// A volume bigger than the whole budget is still the one being looked
    /// at, so it stays rather than being decoded again on the next call.
    #[test]
    fn never_drops_the_newest_entry() {
        let mut c = LruCache::new();
        c.entries.push((1, vol(), 1000));
        c.evict(0, 10);
        assert_eq!(keys(&c), vec![1]);
    }

    #[test]
    fn reinserting_a_key_does_not_duplicate_it() {
        let mut c = LruCache::new();
        c.insert(7, vol(), 10);
        c.insert(7, vol(), 10);
        assert_eq!(keys(&c), vec![7]);
    }

    #[test]
    fn volume_key_tells_apart_files_that_differ_anywhere() {
        let a = vec![7u8; 10_003];
        let mut b = a.clone();
        b[9_999] ^= 1; // in the word-aligned part
        let mut c = a.clone();
        c[10_002] ^= 1; // in the tail
        assert_ne!(volume_key(&a), volume_key(&b));
        assert_ne!(volume_key(&a), volume_key(&c));
        assert_ne!(volume_key(&a), volume_key(&a[..10_002]));
        assert_eq!(volume_key(&a), volume_key(&a.clone()));
    }
}

#[cfg(test)]
mod storm_motion_tests {
    use super::*;
    use crate::level3::ValueDecoder;
    use crate::sweep::{GateData, SweepRadial};

    #[test]
    fn bare_moments_carry_no_motion() {
        assert_eq!(parse_moment("VEL").unwrap(), ("VEL", None));
        assert_eq!(parse_moment("SRM").unwrap(), ("SRM", None));
        assert_eq!(base_moment("SRM@240/12.0"), "SRM");
        assert_eq!(base_moment("REF"), "REF");
    }

    #[test]
    fn srm_carries_the_motion_it_was_given() {
        let (base, m) = parse_moment("SRM@225/15.5").unwrap();
        assert_eq!(base, "SRM");
        assert_eq!(m, Some(StormMotion { from_deg: 225.0, speed_ms: 15.5 }));
        // A direction past north wraps rather than failing.
        let (_, m) = parse_moment("SRM@370/5").unwrap();
        assert_eq!(m.unwrap().from_deg, 10.0);
        let (_, m) = parse_moment("SRM@-90/5").unwrap();
        assert_eq!(m.unwrap().from_deg, 270.0);
    }

    #[test]
    fn malformed_motion_is_an_error_not_a_default() {
        for bad in [
            "SRM@", "SRM@240", "SRM@x/12", "SRM@240/y", "SRM@240/-1",
            "SRM@240/200", "SRM@NaN/12", "SRM@240/inf", "VEL@240/12",
        ] {
            assert!(parse_moment(bad).is_err(), "{bad} should be rejected");
        }
    }

    #[test]
    fn metadata_and_cuts_ignore_the_motion() {
        assert_eq!(moment_meta("SRM@240/12.0").1, moment_meta("SRM").1);
        assert_eq!(color_scale(0, "SRM@10/3".into()).unwrap().unit, "m/s");
    }

    /// Four radials (N, E, S, W) whose every gate reads `v` m/s, in the
    /// Level 2 velocity encoding (raw = v*2 + 129).
    fn velocity_sweep(v: f32) -> Sweep {
        let raw = (v * 2.0 + 129.0).round() as u8;
        Sweep {
            site_lat: 35.0,
            site_lon: -97.0,
            first_gate_m: 0.0,
            gate_size_m: 250.0,
            nbins: 4,
            radials: [0.0f32, 90.0, 180.0, 270.0]
                .iter()
                .map(|&az| SweepRadial {
                    start_az_deg: az - 0.5,
                    delta_az_deg: 1.0,
                    data: GateData::U8(vec![raw, raw, 1, 0]),
                })
                .collect(),
            decoder: ValueDecoder::ScaleOffset { scale: 2.0, offset: 129.0 },
            timestamp: 0,
            elevation_deg: 0.5,
            max_raw: 255,
        }
    }

    fn decoded(s: &Sweep, radial: usize, gate: usize) -> f32 {
        (s.radials[radial].data.get(gate).unwrap() as f32 - 129.0) / 2.0
    }

    #[test]
    fn storm_relative_removes_the_storm_component_along_each_radial() {
        // A storm moving from the west at 10 m/s, inside air that is moving
        // with it: ground-relative it reads +10 looking east (away), -10
        // looking west, 0 looking north or south. Relative to the storm, all
        // of that should vanish.
        let mut s = velocity_sweep(0.0);
        for (i, v) in [0.0f32, 10.0, 0.0, -10.0].iter().enumerate() {
            let raw = (v * 2.0 + 129.0) as u8;
            s.radials[i].data = GateData::U8(vec![raw, raw, 1, 0]);
        }
        let srm = crate::process::storm_relative(&s, 270.0, 10.0);
        for r in 0..4 {
            assert!(decoded(&srm, r, 0).abs() < 0.51, "radial {r}: {}", decoded(&srm, r, 0));
        }
    }

    #[test]
    fn storm_relative_leaves_folded_and_empty_gates_alone() {
        let srm = crate::process::storm_relative(&velocity_sweep(5.0), 270.0, 10.0);
        for r in 0..4 {
            assert_eq!(srm.radials[r].data.get(2), Some(1), "range folded stays folded");
            assert_eq!(srm.radials[r].data.get(3), Some(0), "no data stays no data");
        }
    }

    #[test]
    fn zero_motion_is_plain_velocity() {
        let vel = velocity_sweep(7.5);
        let srm = crate::process::storm_relative(&vel, 123.0, 0.0);
        for r in 0..4 {
            assert_eq!(decoded(&srm, r, 0), 7.5);
        }
    }
}
