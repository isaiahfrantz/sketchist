//! Cell border polyline generation — port of `cells/linestyles.ts`.
//! Pure + deterministic: same shape/border/seed always yields same geometry.
use super::types::{BorderStyle, CellBorder, CellShape, Pt};
use crate::raster::dab::hash01;
use super::geometry::shape_polygon;

/// JS Math.round semantics (floor(x + 0.5)).
fn js_round(v: f64) -> f64 {
    (v + 0.5).floor()
}

pub fn border_polylines(shape: &CellShape, border: &CellBorder, seed: i32) -> Vec<Vec<Pt>> {
    let poly = shape_polygon(shape);
    let mut out: Vec<Vec<Pt>>;
    match border.style {
        BorderStyle::Solid | BorderStyle::Dashed => out = vec![poly],
        // CORR-NEW-06.2: a None border emits NO polylines
        BorderStyle::None => out = Vec::new(),
        BorderStyle::Calligraphy => {
            out = calligraphy(&poly, border.nib_angle.unwrap_or(std::f64::consts::FRAC_PI_4), border.width.max(2.0));
        }
        BorderStyle::Jagged => out = vec![jagged(&poly, border.width, seed)],
    }
    // §6.38f: the texture flag roughens whatever the style produced
    if border.texture {
        out = out.into_iter().map(|pl| textured(&pl, border.width, seed)).collect();
    }
    out
}

/// Rough "textured" stroke: resample the outline and jitter each point along
/// its edge normal — deterministic via hash, small-amplitude single-pass.
fn textured(poly: &[Pt], width: f64, seed: i32) -> Vec<Pt> {
    let step = width.max(5.0);
    const MAX_BORDER_PTS: usize = 32_768;
    let mut out: Vec<Pt> = Vec::new();
    let mut carry = 0.0;
    let mut k = 0i32;
    for i in 0..poly.len() {
        let a = poly[i];
        let b = poly[(i + 1) % poly.len()];
        if !a.x.is_finite() || !a.y.is_finite() || !b.x.is_finite() || !b.y.is_finite() {
            continue;
        }
        let len = ((b.x - a.x).powi(2) + (b.y - a.y).powi(2)).sqrt();
        if !len.is_finite() || len < 1e-6 || len > 65_536.0 {
            continue;
        }
        let nx = -(b.y - a.y) / len;
        let ny = (b.x - a.x) / len; // edge normal
        let mut d = carry;
        while d <= len && out.len() < MAX_BORDER_PTS {
            let t = d / len;
            let amp = width * 0.45 * (hash01(k as f64, seed as f64, seed + 7) * 2.0 - 1.0);
            out.push(Pt {
                x: a.x + (b.x - a.x) * t + nx * amp,
                y: a.y + (b.y - a.y) * t + ny * amp,
            });
            d += step;
            k = k.wrapping_add(1);
        }
        carry = d - len;
    }
    out
}

/// Two offset strokes simulate an angled nib; corners join by construction.
fn calligraphy(poly: &[Pt], nib: f64, width: f64) -> Vec<Vec<Pt>> {
    let off = width / 2.0;
    let dx = (nib + std::f64::consts::FRAC_PI_2).cos() * off;
    let dy = (nib + std::f64::consts::FRAC_PI_2).sin() * off;
    vec![
        poly.iter().map(|p| Pt { x: p.x + dx, y: p.y + dy }).collect(),
        poly.iter().map(|p| Pt { x: p.x - dx, y: p.y - dy }).collect(),
    ]
}

/// Comic "crash" border: zigzag along the outline, deterministic via hash.
fn jagged(poly: &[Pt], width: f64, seed: i32) -> Vec<Pt> {
    let step = (width * 1.5).max(6.0);
    const MAX_BORDER_PTS: usize = 32_768;
    let mut out: Vec<Pt> = Vec::new();
    let mut carry = 0.0;
    let mut k = 0i32;
    for i in 0..poly.len() {
        let a = poly[i];
        let b = poly[(i + 1) % poly.len()];
        if !a.x.is_finite() || !a.y.is_finite() || !b.x.is_finite() || !b.y.is_finite() {
            continue;
        }
        let len = ((b.x - a.x).powi(2) + (b.y - a.y).powi(2)).sqrt();
        if !len.is_finite() || len < 1e-6 || len > 65_536.0 {
            continue;
        }
        let nx = -(b.y - a.y) / len;
        let ny = (b.x - a.x) / len; // edge normal
        let mut d = carry;
        while d <= len && out.len() < MAX_BORDER_PTS {
            let t = d / len;
            let amp = width * (0.6 + 1.2 * hash01(k as f64, seed as f64, seed));
            let sign = if k % 2 == 0 { 1.0 } else { -1.0 };
            out.push(Pt {
                x: a.x + (b.x - a.x) * t + nx * amp * sign,
                y: a.y + (b.y - a.y) * t + ny * amp * sign,
            });
            d += step;
            k = k.wrapping_add(1);
        }
        carry = d - len;
    }
    out
}

// keep js_round referenced for future width rounding parity
#[allow(dead_code)]
fn _js_round_parity(v: f64) -> f64 {
    js_round(v)
}