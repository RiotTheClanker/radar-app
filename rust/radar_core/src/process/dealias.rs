//! Region-based velocity dealiasing.
//!
//! A Doppler radar can only measure radial velocity within ±Vn (the Nyquist
//! velocity of the cut). Anything faster "folds": a true -33 m/s inbound
//! with Vn = 30 arrives as +27 m/s outbound. Level 2 velocity is the RDA's
//! output, before the RPG unfolds it, so the strongest part of a tornado
//! couplet is exactly where it shows the wrong sign.
//!
//! This follows the region-based approach used by Py-ART:
//!
//! 1. Split [-Vn, Vn] into a few intervals and join neighbouring gates that
//!    fall in the same interval into regions. A fold boundary always
//!    separates two regions, because the jump across it is nearly 2·Vn.
//! 2. For every pair of touching regions, sum the velocity differences
//!    along their shared border.
//! 3. Merge regions, strongest (longest) border first. Each merge shifts the
//!    smaller group by the multiple of 2·Vn that makes the mean jump across
//!    that border smallest, and the merged group's borders add up, so later
//!    decisions use all the evidence gathered so far.
//! 4. Finally shift each connected group as a whole so that as much of it
//!    as possible sits inside ±Vn, which keeps the unaliased majority of a
//!    sweep where the radar measured it.
//!
//! Isolated speckle with no neighbours is left exactly as measured.

use std::collections::{BinaryHeap, HashMap};

use crate::level3::ValueDecoder;
use crate::sweep::{GateData, Sweep};

/// Width of the range rings the reference wind is fitted in.
const VAD_RING_M: f32 = 5_000.0;

/// Number of intervals [-Vn, Vn] is split into when forming regions.
const INTERVALS: f32 = 3.0;

/// Extra raw-value headroom given to the 16-bit output so unfolded values
/// (up to a few multiples of Vn) still encode.
const OFFSET_HEADROOM: f32 = 512.0;

struct UnionFind {
    parent: Vec<u32>,
}

impl UnionFind {
    fn new(n: usize) -> Self {
        Self {
            parent: (0..n as u32).collect(),
        }
    }

    fn find(&mut self, mut x: u32) -> u32 {
        while self.parent[x as usize] != x {
            let p = self.parent[x as usize];
            self.parent[x as usize] = self.parent[p as usize];
            x = p;
        }
        x
    }

    fn union(&mut self, a: u32, b: u32) {
        let (ra, rb) = (self.find(a), self.find(b));
        if ra != rb {
            self.parent[rb as usize] = ra;
        }
    }
}

/// One merged group of regions while unfolding.
#[derive(Default)]
struct Group {
    /// Regions in the group.
    members: Vec<u32>,
    /// Gates in the group.
    gates: usize,
    /// Neighbouring group -> (gate pairs on the border, Σ(v_neighbour − v_self)).
    edges: HashMap<u32, (u32, f64)>,
}

/// Unfold a Level 2 velocity sweep. Returns a new sweep with 16-bit gates
/// (so unfolded values beyond the 8-bit range still encode) and the same
/// scale; gates that were empty or range folded stay so. A non-positive
/// Nyquist velocity, or a sweep that is not scale/offset encoded, comes
/// back unchanged.
pub fn dealias_region(sweep: &Sweep, nyquist_ms: f32) -> Sweep {
    let (scale, offset) = match sweep.decoder {
        ValueDecoder::ScaleOffset { scale, offset } if nyquist_ms > 0.0 && scale > 0.0 => {
            (scale, offset)
        }
        _ => return sweep.clone(),
    };
    let nr = sweep.radials.len();
    let ng = sweep
        .radials
        .iter()
        .map(|r| r.data.len())
        .max()
        .unwrap_or(0);
    if nr == 0 || ng == 0 {
        return sweep.clone();
    }
    let vn = nyquist_ms;
    let vn2 = 2.0 * vn;
    let idx = |r: usize, g: usize| r * ng + g;

    // Measured velocities, NaN where there is no usable gate.
    let mut vel = vec![f32::NAN; nr * ng];
    for (r, radial) in sweep.radials.iter().enumerate() {
        for g in 0..radial.data.len() {
            let raw = radial.data.get(g).unwrap_or(0);
            if raw > 1 {
                vel[idx(r, g)] = (raw as f32 - offset) / scale;
            }
        }
    }

    // The last radial only borders the first when the sweep closes the circle.
    let coverage: f32 = sweep.radials.iter().map(|r| r.delta_az_deg).sum();
    let wraps = coverage > 355.0 && nr > 2;
    let next_radial = |r: usize| -> Option<usize> {
        if r + 1 < nr {
            Some(r + 1)
        } else if wraps {
            Some(0)
        } else {
            None
        }
    };

    // Speckle and thin streaks (gates with fewer than three measured
    // neighbours along the radial and across it) are left out of the
    // regions: they are mostly noise, and a chain of them can bridge two
    // separate echoes and pass a wrong fold from one to the other. They are
    // unfolded afterwards to match whatever surrounds them.
    let measured = vel.clone();
    for r in 0..nr {
        for g in 0..ng {
            if measured[idx(r, g)].is_nan() {
                continue;
            }
            let mut n = 0;
            if g > 0 && !measured[idx(r, g - 1)].is_nan() {
                n += 1;
            }
            if g + 1 < ng && !measured[idx(r, g + 1)].is_nan() {
                n += 1;
            }
            let prev = if r > 0 {
                Some(r - 1)
            } else if wraps {
                Some(nr - 1)
            } else {
                None
            };
            if prev.is_some_and(|p| !measured[idx(p, g)].is_nan()) {
                n += 1;
            }
            if next_radial(r).is_some_and(|q| !measured[idx(q, g)].is_nan()) {
                n += 1;
            }
            if n < 3 {
                vel[idx(r, g)] = f32::NAN;
            }
        }
    }

    // 1. Regions: neighbouring gates in the same interval.
    let interval = |v: f32| -> i32 {
        (((v + vn) / (vn2 / INTERVALS)).floor() as i32).clamp(0, INTERVALS as i32 - 1)
    };
    let mut uf = UnionFind::new(nr * ng);
    for r in 0..nr {
        for g in 0..ng {
            let v = vel[idx(r, g)];
            if v.is_nan() {
                continue;
            }
            let k = interval(v);
            if g + 1 < ng {
                let w = vel[idx(r, g + 1)];
                if !w.is_nan() && interval(w) == k {
                    uf.union(idx(r, g) as u32, idx(r, g + 1) as u32);
                }
            }
            if let Some(r2) = next_radial(r) {
                let w = vel[idx(r2, g)];
                if !w.is_nan() && interval(w) == k {
                    uf.union(idx(r, g) as u32, idx(r2, g) as u32);
                }
            }
        }
    }
    let mut label = vec![u32::MAX; nr * ng];
    let mut root_label: HashMap<u32, u32> = HashMap::new();
    for i in 0..nr * ng {
        if vel[i].is_nan() {
            continue;
        }
        let root = uf.find(i as u32);
        let next = root_label.len() as u32;
        label[i] = *root_label.entry(root).or_insert(next);
    }
    let nregions = root_label.len();
    drop(root_label);
    drop(uf);
    if nregions < 2 {
        return reencode(sweep, &measured, ng, scale, offset);
    }

    // 2. Borders between regions.
    let mut groups: Vec<Group> = (0..nregions)
        .map(|r| Group {
            members: vec![r as u32],
            gates: 0,
            edges: HashMap::new(),
        })
        .collect();
    for &l in label.iter().filter(|&&l| l != u32::MAX) {
        groups[l as usize].gates += 1;
    }
    let add_pair = |groups: &mut Vec<Group>, a: usize, b: usize| {
        let (la, lb) = (label[a], label[b]);
        if la == u32::MAX || lb == u32::MAX || la == lb {
            return;
        }
        let d = (vel[b] - vel[a]) as f64;
        let e = groups[la as usize].edges.entry(lb).or_insert((0, 0.0));
        e.0 += 1;
        e.1 += d;
        let e = groups[lb as usize].edges.entry(la).or_insert((0, 0.0));
        e.0 += 1;
        e.1 -= d;
    };
    for r in 0..nr {
        for g in 0..ng {
            if g + 1 < ng {
                add_pair(&mut groups, idx(r, g), idx(r, g + 1));
            }
            if let Some(r2) = next_radial(r) {
                add_pair(&mut groups, idx(r, g), idx(r2, g));
            }
        }
    }

    // 3. Merge, longest border first.
    let mut fold = vec![0i32; nregions];
    let mut alive = vec![true; nregions];
    let mut heap: BinaryHeap<(u32, u32, u32)> = BinaryHeap::new();
    for (a, grp) in groups.iter().enumerate() {
        for (&b, &(cnt, _)) in &grp.edges {
            if (a as u32) < b {
                heap.push((cnt, a as u32, b));
            }
        }
    }
    while let Some((cnt, a, b)) = heap.pop() {
        let (a, b) = (a as usize, b as usize);
        if !alive[a] || !alive[b] {
            continue;
        }
        let Some(&(cur, sum)) = groups[a].edges.get(&(b as u32)) else {
            continue;
        };
        if cur != cnt {
            continue; // stale entry; a newer one is in the heap
        }
        // Mean jump from a to b, in the current unfolding.
        let k = -((sum / cnt as f64) / vn2 as f64).round() as i32;
        // Shift the smaller group; keep the larger one where it is.
        let (keep, gone, shift) = if groups[a].gates >= groups[b].gates {
            (a, b, k)
        } else {
            (b, a, -k)
        };
        // Moving a whole group to another fold takes a border that is a
        // real share of its edge, not a thread of a few gates: a blob of N
        // gates has a perimeter of about 4·√N, and an eighth of that is
        // asked for. Otherwise the two stay apart, each as measured, unless
        // later merges lengthen the border between them.
        if shift != 0 && (cnt as f64) < (0.5 * (groups[gone].gates as f64).sqrt()).max(2.0) {
            continue;
        }
        let gone_grp = std::mem::take(&mut groups[gone]);
        alive[gone] = false;
        let delta = shift as f64 * vn2 as f64;
        if shift != 0 {
            for &m in &gone_grp.members {
                fold[m as usize] += shift;
            }
        }
        groups[keep].edges.remove(&(gone as u32));
        for (&c, &(ccnt, csum)) in &gone_grp.edges {
            let c = c as usize;
            if c == keep {
                continue;
            }
            // Border c<->gone, now seen from the shifted group.
            let gsum = csum - delta * ccnt as f64; // Σ(v_c − v_gone)
            let cedges = &mut groups[c].edges;
            cedges.remove(&(gone as u32));
            let e = cedges.entry(keep as u32).or_insert((0, 0.0));
            e.0 += ccnt;
            e.1 -= gsum;
            let ncnt = e.0;
            let e = groups[keep].edges.entry(c as u32).or_insert((0, 0.0));
            e.0 += ccnt;
            e.1 += gsum;
            heap.push((ncnt, keep.min(c) as u32, keep.max(c) as u32));
        }
        groups[keep].members.extend(gone_grp.members);
        groups[keep].gates += gone_grp.gates;
    }

    // 4. Centre each connected group on the measured interval: whichever
    // fold most of its gates already sit at becomes fold 0.
    let mut group_of = vec![0u32; nregions];
    for (gi, grp) in groups.iter().enumerate() {
        for &m in &grp.members {
            group_of[m as usize] = gi as u32;
        }
    }
    let mut counts: HashMap<(u32, i32), usize> = HashMap::new();
    for &l in label.iter().filter(|&&l| l != u32::MAX) {
        let key = (group_of[l as usize], fold[l as usize]);
        *counts.entry(key).or_insert(0) += 1;
    }
    let mut base: HashMap<u32, (usize, i32)> = HashMap::new();
    for (&(gi, f), &c) in &counts {
        let e = base.entry(gi).or_insert((0, 0));
        if c > e.0 || (c == e.0 && f.abs() < e.1.abs()) {
            *e = (c, f);
        }
    }
    for (r, f) in fold.iter_mut().enumerate() {
        *f -= base.get(&group_of[r]).map(|b| b.1).unwrap_or(0);
    }

    // 4b. A group that never touched the main echo can be wholly a fold
    // off: where the wind sits right at ±Vn, most of a detached echo can
    // read +29 when the truth is -31. The main echo crosses the zero line,
    // so its unfolding is anchored; fit the wind it shows ring by ring
    // (a VAD: v = a + b·sin(az) + c·cos(az)) and move every other group to
    // the fold that agrees best with that wind.
    let main = (0..groups.len())
        .max_by_key(|&g| groups[g].gates)
        .unwrap_or(0) as u32;
    let az_of: Vec<f32> = sweep
        .radials
        .iter()
        .map(|x| (x.start_az_deg + 0.5 * x.delta_az_deg).to_radians())
        .collect();
    let ring_of = |g: usize| -> usize {
        ((sweep.first_gate_m + g as f32 * sweep.gate_size_m) / VAD_RING_M) as usize
    };
    let nrings = ring_of(ng.saturating_sub(1)) + 1;
    // Normal equations per ring for (a, b, c).
    let mut ata = vec![[0f64; 6]; nrings];
    let mut atb = vec![[0f64; 3]; nrings];
    let mut octants = vec![0u8; nrings];
    for (r, az) in az_of.iter().enumerate() {
        let (sn, cs) = (az.sin() as f64, az.cos() as f64);
        let oct = ((az.to_degrees().rem_euclid(360.0) / 45.0) as u8).min(7);
        for g in 0..ng {
            let i = idx(r, g);
            let l = label[i];
            if l == u32::MAX || group_of[l as usize] != main {
                continue;
            }
            let v = (vel[i] + fold[l as usize] as f32 * vn2) as f64;
            let k = ring_of(g);
            let m = &mut ata[k];
            m[0] += 1.0;
            m[1] += sn;
            m[2] += cs;
            m[3] += sn * sn;
            m[4] += sn * cs;
            m[5] += cs * cs;
            let b = &mut atb[k];
            b[0] += v;
            b[1] += v * sn;
            b[2] += v * cs;
            octants[k] |= 1 << oct;
        }
    }
    let vad: Vec<Option<[f64; 3]>> = (0..nrings)
        .map(|k| {
            if ata[k][0] < 100.0 || octants[k].count_ones() < 5 {
                return None;
            }
            solve3(&ata[k], &atb[k])
        })
        .collect();
    // Rings with too little of the main echo borrow the nearest ring's fit:
    // a rough wind, but folds are 2·Vn apart, so rough is enough to choose.
    let nearest: Vec<Option<[f64; 3]>> = (0..nrings)
        .map(|k| {
            (0..nrings)
                .flat_map(|d| [k.checked_sub(d), Some(k + d)])
                .flatten()
                .find_map(|kk| vad.get(kk).copied().flatten())
        })
        .collect();
    let reference = |r: usize, g: usize| -> Option<f32> {
        let fit = nearest[ring_of(g)]?;
        let (sn, cs) = (az_of[r].sin() as f64, az_of[r].cos() as f64);
        Some((fit[0] + fit[1] * sn + fit[2] * cs) as f32)
    };
    // Σ|v − ref| for each candidate shift of each detached group.
    let mut misfit: HashMap<u32, [f64; 5]> = HashMap::new();
    for r in 0..nr {
        for g in 0..ng {
            let i = idx(r, g);
            let l = label[i];
            if l == u32::MAX || group_of[l as usize] == main {
                continue;
            }
            let Some(rf) = reference(r, g) else { continue };
            let v = vel[i] + fold[l as usize] as f32 * vn2;
            let e = misfit.entry(group_of[l as usize]).or_insert([0.0; 5]);
            for (j, s) in (-2i32..=2).enumerate() {
                e[j] += (v + s as f32 * vn2 - rf).abs() as f64;
            }
        }
    }
    let mut shift_of: HashMap<u32, i32> = HashMap::new();
    for (gi, e) in &misfit {
        let best = (0..5)
            .min_by(|&a, &b| {
                e[a].total_cmp(&e[b])
                    .then((a as i32 - 2).abs().cmp(&(b as i32 - 2).abs()))
            })
            .unwrap_or(2) as i32
            - 2;
        // Only move a group when the wind clearly prefers it.
        if best != 0 && e[(best + 2) as usize] < 0.7 * e[2] {
            shift_of.insert(*gi, best);
        }
    }
    if !shift_of.is_empty() {
        for (r, f) in fold.iter_mut().enumerate() {
            *f += shift_of.get(&group_of[r]).copied().unwrap_or(0);
        }
    }

    // 5. Unfolded field; left-out gates follow their neighbours.
    let mut out = measured.clone();
    for i in 0..nr * ng {
        if label[i] != u32::MAX {
            out[i] = vel[i] + fold[label[i] as usize] as f32 * vn2;
        }
    }
    let regioned = out.clone();
    for r in 0..nr {
        for g in 0..ng {
            let i = idx(r, g);
            if measured[i].is_nan() || label[i] != u32::MAX {
                continue;
            }
            let (mut sum, mut n) = (0.0f32, 0);
            let rows = [
                if r > 0 {
                    Some(r - 1)
                } else if wraps {
                    Some(nr - 1)
                } else {
                    None
                },
                Some(r),
                next_radial(r),
            ];
            for rr in rows.into_iter().flatten() {
                for gg in g.saturating_sub(2)..(g + 3).min(ng) {
                    let j = idx(rr, gg);
                    if label[j] != u32::MAX {
                        sum += regioned[j];
                        n += 1;
                    }
                }
            }
            if n > 0 {
                let mean = sum / n as f32;
                let k = ((mean - measured[i]) / vn2).round();
                out[i] = measured[i] + k * vn2;
            }
        }
    }

    reencode(sweep, &out, ng, scale, offset)
}

/// Solve a symmetric 3×3 system given as its upper triangle
/// [m00, m01, m02, m11, m12, m22].
fn solve3(m: &[f64; 6], b: &[f64; 3]) -> Option<[f64; 3]> {
    let a = [[m[0], m[1], m[2]], [m[1], m[3], m[4]], [m[2], m[4], m[5]]];
    let det = |a: &[[f64; 3]; 3]| {
        a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1])
            - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
            + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
    };
    let d = det(&a);
    if d.abs() < 1e-9 * m[0].max(1.0).powi(3) {
        return None;
    }
    let mut x = [0f64; 3];
    for (c, xc) in x.iter_mut().enumerate() {
        let mut ac = a;
        for row in 0..3 {
            ac[row][c] = b[row];
        }
        *xc = det(&ac) / d;
    }
    Some(x)
}

/// Write unfolded velocities into a 16-bit copy of the sweep.
fn reencode(sweep: &Sweep, vel: &[f32], ng: usize, scale: f32, offset: f32) -> Sweep {
    let new_offset = offset + OFFSET_HEADROOM;
    let mut out = sweep.clone();
    out.decoder = ValueDecoder::ScaleOffset {
        scale,
        offset: new_offset,
    };
    let mut max_raw = 2u16;
    for (r, radial) in out.radials.iter_mut().enumerate() {
        let n = radial.data.len();
        let mut data = vec![0u16; n];
        for (g, d) in data.iter_mut().enumerate() {
            let orig = sweep.radials[r].data.get(g).unwrap_or(0);
            let v = vel[r * ng + g];
            if orig <= 1 || v.is_nan() {
                *d = orig;
                continue;
            }
            let raw = (v * scale + new_offset).round().clamp(2.0, 65535.0) as u16;
            max_raw = max_raw.max(raw);
            *d = raw;
        }
        radial.data = GateData::U16(data);
    }
    out.max_raw = max_raw;
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::sweep::SweepRadial;

    const NR: usize = 360;
    const NG: usize = 240;

    /// A Level 2-style velocity sweep (0.5 m/s steps, raw = 2v + 129) of
    /// `truth`, as a radar with Nyquist velocity `vn` would measure it.
    fn measured(vn: f32, truth: impl Fn(usize, usize) -> Option<f32>) -> Sweep {
        let radials = (0..NR)
            .map(|r| {
                let data = (0..NG)
                    .map(|g| match truth(r, g) {
                        None => 0u8,
                        Some(v) => {
                            let folded = (v + vn).rem_euclid(2.0 * vn) - vn;
                            (folded * 2.0 + 129.0).round().clamp(2.0, 255.0) as u8
                        }
                    })
                    .collect();
                SweepRadial {
                    start_az_deg: r as f32,
                    delta_az_deg: 1.0,
                    data: GateData::U8(data),
                }
            })
            .collect();
        Sweep {
            site_lat: 35.0,
            site_lon: -97.0,
            first_gate_m: 2_125.0,
            gate_size_m: 250.0,
            nbins: NG as u32,
            radials,
            decoder: ValueDecoder::ScaleOffset {
                scale: 2.0,
                offset: 129.0,
            },
            timestamp: 0,
            elevation_deg: 0.5,
            max_raw: 255,
        }
    }

    fn value(s: &Sweep, r: usize, g: usize) -> Option<f32> {
        match s.decoder.decode(s.radials[r].data.get(g)?) {
            crate::level3::BinValue::Value(v) => Some(v),
            _ => None,
        }
    }

    /// Largest gap between the unfolded sweep and the truth.
    fn worst(s: &Sweep, truth: impl Fn(usize, usize) -> Option<f32>) -> f32 {
        let mut worst = 0f32;
        for r in 0..NR {
            for g in 0..NG {
                if let (Some(v), Some(t)) = (value(s, r, g), truth(r, g)) {
                    worst = worst.max((v - t).abs());
                }
            }
        }
        worst
    }

    /// Uniform wind from the southwest at `speed`, as radial velocity.
    fn uniform(speed: f32) -> impl Fn(usize, usize) -> Option<f32> {
        move |r, _| Some(-speed * ((r as f32 + 0.5) - 225.0).to_radians().cos())
    }

    #[test]
    fn a_wind_faster_than_nyquist_is_unfolded() {
        let truth = uniform(40.0);
        let raw = measured(25.0, &truth);
        assert!(worst(&raw, &truth) > 40.0, "the test field should alias");
        let out = dealias_region(&raw, 25.0);
        assert!(worst(&out, &truth) <= 0.5, "worst {}", worst(&out, &truth));
    }

    #[test]
    fn a_field_inside_nyquist_is_left_alone() {
        let truth = uniform(18.0);
        let out = dealias_region(&measured(25.0, &truth), 25.0);
        assert!(worst(&out, &truth) <= 0.5);
    }

    #[test]
    fn a_tornado_couplet_is_unfolded_on_both_sides() {
        // A Rankine vortex (45 m/s peak, 2 km core) in a light wind.
        let truth = |r: usize, g: usize| -> Option<f32> {
            let range_km = 2.125 + g as f32 * 0.25;
            let dx = ((r as f32 + 0.5) - 120.5).to_radians() * range_km; // across the beam
            let dy = range_km - 32.0; // along the beam
            let d = (dx * dx + dy * dy).sqrt().max(1e-3);
            let vt = if d < 2.0 {
                45.0 * d / 2.0
            } else {
                45.0 * 2.0 / d
            };
            Some(5.0 + vt * dx / d)
        };
        let raw = measured(25.0, &truth);
        assert!(worst(&raw, &truth) > 40.0, "the core should alias");
        let out = dealias_region(&raw, 25.0);
        assert!(worst(&out, &truth) <= 0.5, "worst {}", worst(&out, &truth));
    }

    #[test]
    fn empty_and_range_folded_gates_stay_as_they_were() {
        let truth = uniform(40.0);
        let mut raw = measured(25.0, |r, g| if g % 7 == 3 { None } else { truth(r, g) });
        if let GateData::U8(d) = &mut raw.radials[10].data {
            d[50] = 1;
        }
        let out = dealias_region(&raw, 25.0);
        assert!(matches!(out.radials[0].data, GateData::U16(_)));
        assert_eq!(out.radials[10].data.get(50), Some(1));
        for r in 0..NR {
            assert_eq!(out.radials[r].data.get(3), Some(0));
        }
        assert!(out.max_raw > 255, "unfolded values need more than 8 bits");
    }

    #[test]
    fn no_nyquist_means_no_change() {
        let raw = measured(25.0, uniform(40.0));
        let out = dealias_region(&raw, 0.0);
        assert!(matches!(out.radials[0].data, GateData::U8(_)));
        assert_eq!(out.radials[5].data.get(5), raw.radials[5].data.get(5));
    }

    #[test]
    fn a_detached_echo_is_put_on_the_fold_the_wind_calls_for() {
        // The wind sits right at -Vn in the southwest, past a gap, so the
        // far echo there reads mostly +24 when the truth is about -26.
        let near = uniform(18.0);
        let truth = move |r: usize, g: usize| -> Option<f32> {
            if g < 120 {
                near(r, g)
            } else if g > 140 && (200..250).contains(&r) {
                Some(-27.0 + ((r + g) % 3) as f32)
            } else {
                None
            }
        };
        let out = dealias_region(&measured(25.0, &truth), 25.0);
        assert!(worst(&out, &truth) <= 0.5, "worst {}", worst(&out, &truth));
    }
}
