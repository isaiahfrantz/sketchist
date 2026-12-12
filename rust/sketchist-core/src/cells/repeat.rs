//! Segment-stamp cell builder — port of `cells/repeat.ts` (user request
//! 2026-12-08; DESIGN §3.1). The user draws ONE segment; the builder repeats
//! /curves it into a full cell outline. Outputs are closed freehand polygons
//! in page px (cell-sized, origin at 0,0), vertex-editable like any cell.
use super::types::{CellShape, CellShapeKind, Pt};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RepeatCellKind {
    Rect,
    Ellipse,
    Polygon,
}

#[derive(Clone, Debug)]
pub struct RepeatCellSpec {
    pub kind: RepeatCellKind,
    /// drawn polyline (any px); normalized to a unit profile internally
    pub segment: Vec<Pt>,
    /// rect: tiles per edge; ellipse: curve repeats around; polygon: tiles/side
    pub repeats: f64,
    /// polygon only: side count (>=3, default 6)
    pub sides: Option<i32>,
    /// target cell size in page px
    pub w: f64,
    pub h: f64,
    /// advanced: rotate the built cell clockwise by this many degrees (§6.34)
    pub rot: Option<f64>,
    /// rect only (§6.38d): 4 = tile all four edges (default); 1 = top edge only
    /// and close with straight sides — segment laid end to end, no wrap
    pub edges: Option<i32>,
}

/// Profile samples per repeat tile.
pub const REPEAT_SAMPLES: usize = 48;

fn clamp_int(v: f64, lo: i32, hi: i32) -> i32 {
    let r = if v.is_finite() { (v + 0.5).floor() } else { lo as f64 };
    (r as i32).clamp(lo, hi)
}

/// Resample the drawn segment into a unit profile: equal arc-length steps,
/// x mapped to [0,1] across the drawn bbox, y as deviation in units of the
/// drawn WIDTH (max |y| clamped to 0.5). Straight/degenerate => flat profile.
pub fn unit_profile(segment: &[Pt]) -> Vec<Pt> {
    unit_profile_n(segment, REPEAT_SAMPLES)
}

pub fn unit_profile_n(segment: &[Pt], n: usize) -> Vec<Pt> {
    if segment.len() < 2 {
        return (0..n)
            .map(|i| Pt { x: i as f64 / (n - 1) as f64, y: 0.0 })
            .collect();
    }
    // cumulative arc length
    let mut cum = vec![0.0f64; segment.len()];
    for i in 1..segment.len() {
        let dx = segment[i].x - segment[i - 1].x;
        let dy = segment[i].y - segment[i - 1].y;
        cum[i] = cum[i - 1] + (dx * dx + dy * dy).sqrt();
    }
    let total = cum[cum.len() - 1];
    let mut min_x = f64::INFINITY;
    let mut max_x = f64::NEG_INFINITY;
    let mut min_y = f64::INFINITY;
    let mut max_y = f64::NEG_INFINITY;
    for p in segment {
        min_x = min_x.min(p.x);
        max_x = max_x.max(p.x);
        min_y = min_y.min(p.y);
        max_y = max_y.max(p.y);
    }
    let span_x = max_x - min_x;
    let span_y = max_y - min_y;
    // deviation normaliser: drawn width keeps aspect when tiles are laid end
    // to end; near-vertical scribbles fall back to height; ±0.5 clamp bounds
    let norm = if span_x > 1e-9 {
        span_x
    } else if span_y > 1e-9 {
        span_y
    } else {
        1.0
    };
    let mid_y = (min_y + max_y) / 2.0;
    let mut out: Vec<Pt> = Vec::with_capacity(n);
    let mut j = 0usize; // segment index cursor
    for i in 0..n {
        let target = (i as f64 / (n - 1) as f64) * total;
        while j < cum.len() - 2 && cum[j + 1] < target {
            j += 1;
        }
        let seg_len = {
            let l = cum[j + 1] - cum[j];
            if l == 0.0 {
                1.0
            } else {
                l
            }
        };
        let f = ((target - cum[j]) / seg_len).clamp(0.0, 1.0);
        let x = segment[j].x + (segment[j + 1].x - segment[j].x) * f;
        let y = segment[j].y + (segment[j + 1].y - segment[j].y) * f;
        out.push(Pt {
            x: if span_x > 1e-9 {
                (x - min_x) / span_x
            } else {
                i as f64 / (n - 1) as f64
            },
            y: ((y - mid_y) / norm).clamp(-0.5, 0.5),
        });
    }
    out
}

/// Build the cell shape from a spec. Closed freehand polygon in page px,
/// sized w×h around the origin (the app translates + clamps it).
pub fn build_repeat_cell(spec: &RepeatCellSpec) -> CellShape {
    let profile = unit_profile(&spec.segment);
    let n = profile.len();
    let r = clamp_int(spec.repeats, 1, 32);
    let w = spec.w.max(8.0);
    let h = spec.h.max(8.0);
    let shape = build_shape(spec, &profile, n, r, w, h);
    let rot = if spec.rot.unwrap_or(0.0).is_finite() {
        ((spec.rot.unwrap_or(0.0) / 90.0) + 0.5).floor() * 90.0
    } else {
        0.0
    };
    if rot == 0.0 {
        return shape;
    }
    // advanced option: rotate the built cell clockwise (screen coords, y down)
    let mut cx = 0.0;
    let mut cy = 0.0;
    for p in &shape.points {
        cx += p.x;
        cy += p.y;
    }
    cx /= shape.points.len() as f64;
    cy /= shape.points.len() as f64;
    let a = (rot * std::f64::consts::PI) / 180.0;
    let cos = a.cos();
    let sin = a.sin();
    CellShape {
        kind: CellShapeKind::Freehand,
        points: shape
            .points
            .iter()
            .map(|p| {
                let dx = p.x - cx;
                let dy = p.y - cy;
                Pt { x: cx + dx * cos - dy * sin, y: cy + dx * sin + dy * cos }
            })
            .collect(),
    }
}

/// Tile the segment profile around the shape. Every edge carries the profile
/// in edge-local coordinates (run along the edge, bump along the inward
/// normal), so vertical sides read as the segment rotated 90° and the band
/// wraps corner-to-corner in clockwise traversal order (§6.34).
fn build_shape(
    spec: &RepeatCellSpec,
    profile: &[Pt],
    n: usize,
    r: i32,
    w: f64,
    h: f64,
) -> CellShape {
    match spec.kind {
        RepeatCellKind::Rect => {
            let r = r as usize;
            let tile_w = w / r as f64;
            let tile_h = h / r as f64;
            // clockwise: top L→R (n down/in), right T→B (n left/in),
            // bottom R→L (n up/in), left B→T (n right/in)
            let edge = |ax: f64, ay: f64, ux: f64, uy: f64, nx: f64, ny: f64, tile: f64| {
                let mut pts: Vec<Pt> = Vec::with_capacity(r * n);
                for rep in 0..r {
                    for p in profile {
                        let along = (rep as f64 + p.x) * tile;
                        let off = p.y * tile;
                        pts.push(Pt {
                            x: ax + ux * along + nx * off,
                            y: ay + uy * along + ny * off,
                        });
                    }
                }
                pts
            };
            let top = edge(0.0, 0.0, 1.0, 0.0, 0.0, 1.0, tile_w);
            if spec.edges == Some(1) {
                // §6.38d: top-only — segment laid end to end along one edge,
                // closed by straight sides (no wrap around the cell)
                let mut pts = top;
                pts.push(Pt { x: w, y: h });
                pts.push(Pt { x: 0.0, y: h });
                return CellShape { kind: CellShapeKind::Freehand, points: pts };
            }
            let right = edge(w, 0.0, 0.0, 1.0, -1.0, 0.0, tile_h);
            let bottom = edge(w, h, -1.0, 0.0, 0.0, -1.0, tile_w);
            let left = edge(0.0, h, 0.0, -1.0, 1.0, 0.0, tile_h);
            let mut pts = top;
            pts.extend(right);
            pts.extend(bottom);
            pts.extend(left);
            CellShape { kind: CellShapeKind::Freehand, points: pts }
        }
        RepeatCellKind::Ellipse => {
            let r = r as usize;
            let k = std::cmp::max(96, r * 24);
            let mut pts: Vec<Pt> = Vec::with_capacity(k);
            for i in 0..k {
                let th = (2.0 * std::f64::consts::PI * i as f64) / k as f64;
                let u = ((i * r) as f64 / k as f64) % 1.0;
                let p = profile[std::cmp::min(n - 1, (u * (n - 1) as f64).floor() as usize)];
                let f = 1.0 + 0.3 * p.y; // ±15% radial modulation
                pts.push(Pt {
                    x: w / 2.0 + (w / 2.0) * th.cos() * f,
                    y: h / 2.0 + (h / 2.0) * th.sin() * f,
                });
            }
            CellShape { kind: CellShapeKind::Freehand, points: pts }
        }
        RepeatCellKind::Polygon => {
            let r = r as usize;
            let sides = clamp_int(spec.sides.unwrap_or(6) as f64, 3, 24) as usize;
            let mut verts: Vec<Pt> = Vec::with_capacity(sides);
            for k in 0..sides {
                let th = (2.0 * std::f64::consts::PI * k as f64) / sides as f64
                    - std::f64::consts::FRAC_PI_2;
                verts.push(Pt {
                    x: w / 2.0 + (w / 2.0) * th.cos(),
                    y: h / 2.0 + (h / 2.0) * th.sin(),
                });
            }
            let mut pts: Vec<Pt> = Vec::with_capacity(sides * r * n);
            for k in 0..sides {
                let a = verts[k];
                let b = verts[(k + 1) % sides];
                let ex = b.x - a.x;
                let ey = b.y - a.y;
                let side_len = {
                    let l = (ex * ex + ey * ey).sqrt();
                    if l == 0.0 {
                        1.0
                    } else {
                        l
                    }
                };
                let nx = -ey / side_len;
                let ny = ex / side_len; // unit normal
                let tile_len = side_len / r as f64;
                for rep in 0..r {
                    for p in profile {
                        let along = (rep as f64 + p.x) / r as f64;
                        let off = p.y * tile_len;
                        pts.push(Pt {
                            x: a.x + ex * along + nx * off,
                            y: a.y + ey * along + ny * off,
                        });
                    }
                }
            }
            CellShape { kind: CellShapeKind::Freehand, points: pts }
        }
    }
}