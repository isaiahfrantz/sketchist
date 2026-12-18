//! Deterministic dab renderers + scanline flood fill — Rust port of
//! `packages/engine/src/raster/dab.ts`. Every renderer is pure software raster:
//! same inputs → same bytes, no canvas involvement.
use super::{SoftRamp, TileGrid};

/// Straight-alpha RGBA (a as 0..1 float at the call sites below).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rgba {
    pub r: u8,
    pub g: u8,
    pub b: u8,
    pub a: f64,
}

/// User stamp / texture mask: straight-alpha RGBA, row-major.
#[derive(Clone, Debug)]
pub struct StampMask {
    pub width: usize,
    pub height: usize,
    pub data: Vec<u8>,
}

/// JS ToInt32: truncate toward zero, mod 2^32, reinterpret signed.
fn to_int32(v: f64) -> i32 {
    let t = v.trunc();
    let m = t.rem_euclid(4_294_967_296.0);
    (m as u64 as u32) as i32
}

/// Deterministic 2D hash -> [0,1). Bit-identical to the TS `hash01`, including
/// its float64 intermediate rounding (the `* 1274126177` product exceeds 2^53
/// for large inputs and JS rounds it before the XOR coerces).
pub fn hash01(x: f64, y: f64, seed: i32) -> f64 {
    let a = x.floor() * 374_761_393.0;
    let b = y.floor() * 668_265_263.0;
    let h = (seed ^ to_int32(a)) ^ to_int32(b);
    let t1 = h ^ ((h as u32 >> 13) as i32);
    let prod = (t1 as f64) * 1_274_126_177.0;
    let pi = to_int32(prod);
    let h2 = pi ^ ((pi as u32 >> 16) as i32);
    let u = h2 as u32;
    ((u % 100_000) as f64) / 100_000.0
}

/// One-pixel deposit: source-over paint, destination-out for the eraser.
#[allow(clippy::too_many_arguments)]
pub fn deposit(grid: &mut TileGrid, px: i32, py: i32, r: u8, g: u8, b: u8, a: f64, eraser: bool) {
    if a <= 0.001 {
        return;
    }
    grid.blend_pixel(px, py, r, g, b, a, eraser);
}

/// Soft round dab: 1px antialiased rim + full core; optional grain jitter.
#[allow(clippy::too_many_arguments)]
pub fn stamp_dab(
    grid: &mut TileGrid,
    x: f64,
    y: f64,
    radius: f64,
    color: Rgba,
    opacity: f64,
    eraser: bool,
    jitter: f64,
    hash_seed: i32,
) {
    if radius <= 0.0 || opacity <= 0.0 {
        return;
    }
    let r = radius
        * if jitter > 0.0 { 0.85 + 0.3 * hash01(x, y, hash_seed) } else { 1.0 };
    let y0 = (y - r).floor() as i32;
    let y1 = (y + r).ceil() as i32;
    let rr = r * r;
    let rim = (r * 0.35).max(0.9);
    let ca = color.a * opacity;
    // Tier-A band path (untextured tools): per row we hand TileGrid a
    // constant-alpha CORE span (d <= r - rim, edge clamps to exactly 1)
    // plus two sqrt-only rim spans, closure-free so it vectorizes. Only
    // two sqrts per row replace one sqrt + clamp divide per pixel.
    if jitter <= 0.0 && ca > 0.0 {
        let (r32, rim32, ca32, xc32) = (r as f32, rim as f32, ca as f32, x as f32);
        for py in y0..=y1 {
            let dy = py as f64 + 0.5 - y;
            let dy2 = rr - dy * dy;
            if dy2 <= 0.0 {
                continue;
            }
            let half = dy2.sqrt();
            let px0 = (x - half).ceil() as i32;
            let px1 = (x + half).floor() as i32;
            if px0 > px1 {
                continue;
            }
            let ramp = SoftRamp {
                xc: xc32,
                dy2: (dy * dy) as f32,
                r: r32,
                rim: rim32,
                ca: ca32,
            };
            let (core_lo, core_hi) = if r > rim {
                let inner = (r - rim) * (r - rim) - dy * dy;
                if inner > 0.0 {
                    let ih = inner.sqrt();
                    // pixels whose center sits within d <= r - rim
                    ((x - ih - 0.5).ceil() as i32, (x + ih - 0.5).floor() as i32)
                } else {
                    (1, 0) // empty core band
                }
            } else {
                (1, 0)
            };
            grid.blend_row_soft(
                px0, px1, core_lo, core_hi, py,
                color.r, color.g, color.b, eraser, &ramp,
            );
        }
        return;
    }
    for py in y0..=y1 {
        let dy = py as f64 + 0.5 - y;
        let dy2 = rr - dy * dy;
        if dy2 <= 0.0 {
            continue; // row fully outside the disk
        }
        let half = dy2.sqrt();
        // chord per row: only pixels inside the disk are visited
        let px0 = (x - half).ceil() as i32;
        let px1 = (x + half).floor() as i32;
        if px0 > px1 {
            continue;
        }
        // Textured tools keep the per-pixel grain-hash closure path.
        let dy_sq = dy * dy;
        grid.blend_row(px0, px1, py, color.r, color.g, color.b, eraser, |px| {
            // F32-01: per-pixel falloff in f32 (see js_round32 docs); the
            // grain hash stays f64 (integer-derived, dab-texture identity).
            let dx = px as f32 + 0.5 - x as f32;
            let d = (dx * dx + dy_sq as f32).sqrt();
            let r32 = r as f32;
            if d > r32 {
                return 0.0;
            }
            let edge = ((r32 - d) / rim as f32).min(1.0);
            let mut a = ca as f32 * edge;
            if jitter > 0.0 {
                let n = hash01(px as f64, py as f64, hash_seed);
                if n < jitter {
                    return 0.0;
                }
                a *= 0.6 + 0.4 * n as f32;
            }
            a
        });
    }
}

/// Airbrush: deterministic spray samples inside the disk; density falls off
/// toward the rim; same (x, y, seed) always yields the same spray (redo-safe).
#[allow(clippy::too_many_arguments)]
pub fn spray_dab(
    grid: &mut TileGrid,
    x: f64,
    y: f64,
    radius: f64,
    color: Rgba,
    opacity: f64,
    seed: i32,
    flow: f64,
    points: usize,
    eraser: bool,
) {
    if radius <= 0.0 || opacity <= 0.0 || points == 0 {
        return;
    }
    let r2 = radius * radius;
    for k in 0..points {
        let kf = k as f64;
        let u1 = hash01(x + kf * 7919.0, y + kf * 104_729.0, seed);
        let u2 = hash01(
            x - kf * 15_485_863.0,
            y + kf * 32_452_843.0,
            seed ^ (0x9e3779b9u32 as i32),
        );
        let u3 = hash01(kf * 2_654_435_761.0, seed as f64, (x.floor() as i32) ^ (y.floor() as i32));
        let rr = radius * u1.sqrt();
        let th = u2 * std::f64::consts::PI * 2.0;
        let fall = 1.0 - 0.55 * ((rr * rr) / r2);
        let a = opacity * flow * fall * (0.6 + 0.4 * u3);
        deposit(
            grid,
            (x + th.cos() * rr).floor() as i32,
            (y + th.sin() * rr).floor() as i32,
            color.r,
            color.g,
            color.b,
            a,
            eraser,
        );
    }
}

/// Flat/marker brush: elliptical dab stretched along `angle`.
#[allow(clippy::too_many_arguments)]
pub fn ribbon_dab(
    grid: &mut TileGrid,
    x: f64,
    y: f64,
    radius: f64,
    angle: f64,
    color: Rgba,
    opacity: f64,
    ratio: f64,
    eraser: bool,
) {
    if radius <= 0.0 || opacity <= 0.0 {
        return;
    }
    let rl = (radius * ratio).max(1.0);
    let rs = radius.max(1.0);
    let c = angle.cos();
    let s = angle.sin();
    let reach = rl.ceil() as i32;
    for dy in -reach..=reach {
        for dx in -reach..=reach {
            let along = (dx as f64 * c + dy as f64 * s) / rl;
            let perp = (-dx as f64 * s + dy as f64 * c) / rs;
            let d = (along * along + perp * perp).sqrt();
            if d > 1.0 {
                continue;
            }
            let edge = ((1.0 - d) * rs * 0.9).min(1.0);
            deposit(
                grid,
                x.floor() as i32 + dx,
                y.floor() as i32 + dy,
                color.r,
                color.g,
                color.b,
                opacity * edge,
                eraser,
            );
        }
    }
}

/// Stamp brush: nearest-neighbour blit of a mask scaled to fit `radius * 2`
/// while preserving the stamp's aspect ratio (centered at `(x, y)`).
pub fn stamp_image_dab(
    grid: &mut TileGrid,
    x: f64,
    y: f64,
    radius: f64,
    mask: &StampMask,
    opacity: f64,
    eraser: bool,
) {
    if radius <= 0.0 || opacity <= 0.0 || mask.width == 0 || mask.height == 0 {
        return;
    }
    let size = radius * 2.0;
    let max_dim = mask.width.max(mask.height) as f64;
    let draw_w = (size * (mask.width as f64 / max_dim)).max(1.0);
    let draw_h = (size * (mask.height as f64 / max_dim)).max(1.0);
    let x0 = (x - draw_w * 0.5).floor() as i32;
    let y0 = (y - draw_h * 0.5).floor() as i32;
    let w = draw_w.ceil() as usize;
    let h = draw_h.ceil() as usize;
    for py in 0..h {
        for px in 0..w {
            let mx = (((px as f64 / draw_w) * mask.width as f64).floor() as usize)
                .min(mask.width - 1);
            let my = (((py as f64 / draw_h) * mask.height as f64).floor() as usize)
                .min(mask.height - 1);
            let mi = (my * mask.width + mx) * 4;
            let ma = (mask.data[mi + 3] as f64 / 255.0) * opacity;
            if ma <= 0.001 {
                continue;
            }
            deposit(
                grid,
                x0 + px as i32,
                y0 + py as i32,
                mask.data[mi],
                mask.data[mi + 1],
                mask.data[mi + 2],
                ma,
                eraser,
            );
        }
    }
}

/// Smudge: copy the disk around (fx,fy) and blend it at (tx,ty).
pub fn smudge_dab(
    grid: &mut TileGrid,
    fx: f64,
    fy: f64,
    tx: f64,
    ty: f64,
    radius: f64,
    opacity: f64,
) {
    let r = radius.ceil().max(1.0) as i32;
    let n = (2 * r + 1) as usize;
    let mut src = vec![0u8; n * n * 4];
    for dy in -r..=r {
        for dx in -r..=r {
            if let Some(p) = grid.get_pixel(fx.floor() as i32 + dx, fy.floor() as i32 + dy) {
                let o = ((dy + r) as usize * n + (dx + r) as usize) * 4;
                src[o..o + 4].copy_from_slice(&p);
            }
        }
    }
    for dy in -r..=r {
        for dx in -r..=r {
            let i = ((dy + r) as usize * n + (dx + r) as usize) * 4;
            let a = (src[i + 3] as f64 / 255.0) * opacity;
            if a <= 0.01 {
                continue;
            }
            deposit(
                grid,
                tx.floor() as i32 + dx,
                ty.floor() as i32 + dy,
                src[i],
                src[i + 1],
                src[i + 2],
                a,
                false,
            );
        }
    }
}

fn color_close(a: [u8; 4], b: [u8; 4], tol: f64) -> bool {
    if a[3] == 0 && b[3] == 0 {
        return true;
    }
    if (a[3] as f64 - b[3] as f64).abs() > tol {
        return false;
    }
    (a[0] as f64 - b[0] as f64).abs() <= tol
        && (a[1] as f64 - b[1] as f64).abs() <= tol
        && (a[2] as f64 - b[2] as f64).abs() <= tol
}

/// Scanline flood fill (4-connected) with per-channel tolerance and optional
/// region clip. Returns the number of pixels filled.
pub fn flood_fill(
    grid: &mut TileGrid,
    sx: f64,
    sy: f64,
    fill: Rgba,
    tolerance: f64,
    contiguous: bool,
    region: Option<&dyn Fn(f64, f64) -> bool>,
) -> usize {
    let seed_x = sx.floor() as i32;
    let seed_y = sy.floor() as i32;
    let Some(seed) = grid.get_pixel(seed_x, seed_y) else {
        return 0;
    };
    if let Some(r) = region {
        if !r(seed_x as f64 + 0.5, seed_y as f64 + 0.5) {
            return 0;
        }
    }
    let fill_a = ((fill.a * 255.0) + 0.5).floor() as u8;
    let pass = |g: &TileGrid, x: i32, y: i32| -> bool {
        if let Some(r) = region {
            if !r(x as f64 + 0.5, y as f64 + 0.5) {
                return false;
            }
        }
        match g.get_pixel(x, y) {
            Some(p) => color_close(p, seed, tolerance),
            None => false,
        }
    };
    if !contiguous {
        let mut n = 0usize;
        for y in 0..grid.size.height as i32 {
            for x in 0..grid.size.width as i32 {
                if !pass(grid, x, y) {
                    continue;
                }
                grid.set_pixel(x, y, fill.r, fill.g, fill.b, fill_a);
                n += 1;
            }
        }
        return n;
    }
    let w = grid.size.width as i32;
    let h = grid.size.height as i32;
    let mut visited = vec![0u8; (w * h) as usize];
    let mut stack: Vec<i32> = Vec::new();
    stack.push(seed_x);
    stack.push(seed_y);
    let mut filled = 0usize;
    while let Some(y) = stack.pop() {
        let Some(x) = stack.pop() else { break };
        if x < 0 || x >= w || y < 0 || y >= h {
            continue;
        }
        if visited[(y * w + x) as usize] != 0 {
            continue;
        }
        if !pass(grid, x, y) {
            continue;
        }
        let mut left = x;
        while left > 0 && visited[(y * w + left - 1) as usize] == 0 && pass(grid, left - 1, y) {
            left -= 1;
        }
        let mut right = x;
        while right < w - 1 && visited[(y * w + right + 1) as usize] == 0 && pass(grid, right + 1, y) {
            right += 1;
        }
        for px in left..=right {
            grid.set_pixel(px, y, fill.r, fill.g, fill.b, fill_a);
            visited[(y * w + px) as usize] = 1;
            filled += 1;
        }
        for ny in [y - 1, y + 1] {
            if ny < 0 || ny >= h {
                continue;
            }
            let mut px = left;
            while px <= right {
                if visited[(ny * w + px) as usize] == 0 && pass(grid, px, ny) {
                    stack.push(px);
                    stack.push(ny);
                    while px <= right && visited[(ny * w + px) as usize] == 0 && pass(grid, px, ny) {
                        px += 1;
                    }
                }
                px += 1;
            }
        }
    }
    filled
}

/// Extract a page region as straight-alpha RGBA (clipboard copy). Clipped to
/// the page; returns (data, width, height) actually extracted (0x0 outside).
pub fn extract_rect(grid: &TileGrid, x: f64, y: f64, w: f64, h: f64) -> (Vec<u8>, usize, usize) {
    let x0 = x.max(0.0).floor() as i32;
    let y0 = y.max(0.0).floor() as i32;
    let x1 = (x + w).ceil().min(grid.size.width as f64) as i32;
    let y1 = (y + h).ceil().min(grid.size.height as f64) as i32;
    let rw = (x1 - x0).max(0) as usize;
    let rh = (y1 - y0).max(0) as usize;
    let mut data = vec![0u8; rw * rh * 4];
    for py in 0..rh {
        for px in 0..rw {
            if let Some(p) = grid.get_pixel(x0 + px as i32, y0 + py as i32) {
                let i = (py * rw + px) * 4;
                data[i..i + 4].copy_from_slice(&p);
            }
        }
    }
    (data, rw, rh)
}

/// Source-over blit of straight-alpha RGBA into the grid (clipboard paste).
/// Returns the pixel count deposited.
pub fn blit_raster(
    grid: &mut TileGrid,
    x: f64,
    y: f64,
    data: &[u8],
    w: usize,
    h: usize,
    opacity: f64,
) -> usize {
    let mut n = 0;
    for py in 0..h {
        for px in 0..w {
            let i = (py * w + px) * 4;
            if i + 3 >= data.len() {
                break;
            }
            let a = (data[i + 3] as f64 / 255.0) * opacity;
            if a <= 0.001 {
                continue;
            }
            deposit(
                grid,
                x.floor() as i32 + px as i32,
                y.floor() as i32 + py as i32,
                data[i],
                data[i + 1],
                data[i + 2],
                a,
                false,
            );
            n += 1;
        }
    }
    n
}

#[cfg(test)]
#[path = "region_tests.rs"]
mod region_tests;

/// Fully erase a page region (clipboard cut).
pub fn erase_rect(grid: &mut TileGrid, x: f64, y: f64, w: usize, h: usize) {
    let x0 = x.floor() as i32;
    let y0 = y.floor() as i32;
    for py in 0..h {
        for px in 0..w {
            deposit(grid, x0 + px as i32, y0 + py as i32, 0, 0, 0, 1.0, true);
        }
    }
}