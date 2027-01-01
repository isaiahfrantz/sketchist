//! Content-aware selection (M4): magic-wand `SelMask` with gap bridging,
//! morphology, and pixel ops — port of `packages/engine/src/raster/selection.ts`
//! (GIMP fuzzy-select parity, §6.38). The mask carries precomputed boundary
//! pixels so marching ants need no per-frame scan.

/// u8 wavefront sentinel for gap bridging (PERF-NEW-04.3): 255 = unvisited.
const DIST_UNVISITED: u8 = 255;
use crate::raster::dab::deposit;
use crate::raster::TileGrid;

#[cfg(test)]
#[path = "selection_tests.rs"]
mod tests;

/// Per-pixel selection mask over page coordinates.
#[derive(Clone, Debug, PartialEq)]
pub struct SelMask {
    /// page coords of data[0]
    pub ox: i32,
    pub oy: i32,
    pub w: usize,
    pub h: usize,
    /// row-major w*h; 1 = selected
    pub data: Vec<u8>,
    /// boundary pixels for the ants outline, packed (x<<16)|y in page coords
    pub edge: Vec<u32>,
}

fn m_at(m: &SelMask, x: i32, y: i32) -> u8 {
    if x >= m.ox && x < m.ox + m.w as i32 && y >= m.oy && y < m.oy + m.h as i32 {
        m.data[(y - m.oy) as usize * m.w + (x - m.ox) as usize]
    } else {
        0
    }
}

/// Boundary pixels of a mask region: selected pixels with a non-selected
/// 4-neighbour (outside the region counts as non-selected).
fn edges_of(m: &SelMask) -> Vec<u32> {
    let mut out = Vec::new();
    for y in 0..m.h {
        for x in 0..m.w {
            if m.data[y * m.w + x] == 0 {
                continue;
            }
            let px = m.ox + x as i32;
            let py = m.oy + y as i32;
            if m_at(m, px - 1, py) == 0
                || m_at(m, px + 1, py) == 0
                || m_at(m, px, py - 1) == 0
                || m_at(m, px, py + 1) == 0
            {
                // BUG-11: mask the halves so a negative coord can never bleed
                // into the upper 16 bits and wipe `px`
                out.push((((px & 0xffff) << 16) | (py & 0xffff)) as u32);
            }
        }
    }
    out
}

/// Tight-crop a scratch region to its selected pixels and attach edges.
fn tighten(ox: i32, oy: i32, w: usize, h: usize, data: &[u8]) -> Option<SelMask> {
    let mut x0 = w;
    let mut y0 = h;
    let mut x1 = 0usize;
    let mut y1 = 0usize;
    let mut any = false;
    for y in 0..h {
        for x in 0..w {
            if data[y * w + x] == 0 {
                continue;
            }
            any = true;
            if x < x0 {
                x0 = x;
            }
            if y < y0 {
                y0 = y;
            }
            if x > x1 {
                x1 = x;
            }
            if y > y1 {
                y1 = y;
            }
        }
    }
    if !any {
        return None;
    }
    let cw = x1 - x0 + 1;
    let ch = y1 - y0 + 1;
    let mut cropped = vec![0u8; cw * ch];
    for y in 0..ch {
        let src = (y0 + y) * w + x0;
        cropped[y * cw..(y + 1) * cw].copy_from_slice(&data[src..src + cw]);
    }
    let m = SelMask {
        ox: ox + x0 as i32,
        oy: oy + y0 as i32,
        w: cw,
        h: ch,
        data: cropped,
        edge: Vec::new(),
    };
    Some(SelMask { edge: edges_of(&m), ..m })
}

/// Fuzzy-select options (defaults match the TS engine).
#[derive(Clone, Copy, Debug, Default)]
pub struct FloodOpts {
    /// max abs channel-sum distance from the seed colour (default 48)
    pub tolerance: Option<i32>,
    /// px of empty space bridged between same-colour strokes (default 6)
    pub gap: Option<i32>,
    /// min alpha for a pixel to count as ink (default 20)
    pub ink_alpha: Option<u8>,
}

/// Fuzzy select from a seed pixel: the 8-connected component of ink matching
/// the seed's colour, then `gap`-px bridging so near-touching strokes of the
/// same colour join into one selection. Null when the seed is on empty paper.
pub fn flood_select(grid: &TileGrid, sx_in: f64, sy_in: f64, opts: &FloodOpts) -> Option<SelMask> {
    let tol = opts.tolerance.unwrap_or(48);
    // PERF-NEW-04.3: gap stays inside the u8 distance wavefront's range
    let gap = (opts.gap.unwrap_or(6)).clamp(0, 254) as usize;
    let ink_alpha = opts.ink_alpha.unwrap_or(20);
    let w = grid.size.width as usize;
    let h = grid.size.height as usize;
    let sx = sx_in.floor() as i32;
    let sy = sy_in.floor() as i32;
    if sx < 0 || sy < 0 || sx >= w as i32 || sy >= h as i32 {
        return None;
    }
    let seed = grid.get_pixel(sx, sy)?;
    if seed[3] <= ink_alpha {
        return None;
    }
    let (sr, sg, sb) = (seed[0] as i32, seed[1] as i32, seed[2] as i32);
    let matches = |g: &TileGrid, x: i32, y: i32| -> bool {
        match g.get_pixel(x, y) {
            Some(p) => {
                p[3] > ink_alpha
                    && (p[0] as i32 - sr).abs()
                        + (p[1] as i32 - sg).abs()
                        + (p[2] as i32 - sb).abs()
                        <= tol
            }
            None => false,
        }
    };

    let mut mask = vec![0u8; w * h];
    let mut queue: Vec<i32> = Vec::with_capacity(4096.min(w * h));
    let start = sy as usize * w + sx as usize;
    mask[start] = 1;
    queue.push(start as i32);
    // pass 1: 8-connected BFS over same-colour ink
    let mut qh = 0usize;
    while qh < queue.len() {
        let i = queue[qh] as usize;
        qh += 1;
        let x = (i % w) as i32;
        let y = (i / w) as i32;
        for dy in -1..=1 {
            for dx in -1..=1 {
                if dx == 0 && dy == 0 {
                    continue;
                }
                let nx = x + dx;
                let ny = y + dy;
                if nx < 0 || ny < 0 || nx >= w as i32 || ny >= h as i32 {
                    continue;
                }
                let ni = ny as usize * w + nx as usize;
                if mask[ni] != 0 || !matches(grid, nx, ny) {
                    continue;
                }
                mask[ni] = 1;
                queue.push(ni as i32);
            }
        }
    }

    // pass 2: bounded gap bridging (BUG-04). Empty paper propagates at most
    // `gap` px (Chebyshev steps) from current mask ink; the moment matching
    // ink is reached its whole 8-connected component joins at the same step.
    // Distances never reset for other branches, so a long nearby stroke
    // cannot drag the wavefront onto unrelated objects.
    {
        let mut dist = vec![DIST_UNVISITED; w * h];
        let mut wave: Vec<i32> = Vec::with_capacity(queue.len());
        for &i in &queue {
            dist[i as usize] = 0;
            wave.push(i);
        }
        for step in 0..=gap {
            // 0-cost closure: matching ink adjacent to the wave joins the mask
            loop {
                let mut nxt: Vec<i32> = Vec::new();
                for &i in &wave {
                    let x = (i as usize % w) as i32;
                    let y = (i as usize / w) as i32;
                    for dy in -1..=1 {
                        let ny = y + dy;
                        if ny < 0 || ny >= h as i32 {
                            continue;
                        }
                        for dx in -1..=1 {
                            let nx = x + dx;
                            if nx < 0 || nx >= w as i32 {
                                continue;
                            }
                            let ni = ny as usize * w + nx as usize;
                            if dist[ni] != DIST_UNVISITED {
                                continue;
                            }
                            if matches(grid, nx, ny) {
                                dist[ni] = step as u8;
                                mask[ni] = 1;
                                nxt.push(ni as i32);
                            }
                        }
                    }
                }
                if nxt.is_empty() {
                    break;
                }
                wave = nxt;
            }
            if step == gap {
                break;
            }
            // 1-cost step: dilate through empty paper (never selected)
            let mut nxt: Vec<i32> = Vec::new();
            for &i in &wave {
                let x = (i as usize % w) as i32;
                let y = (i as usize / w) as i32;
                for dy in -1..=1 {
                    let ny = y + dy;
                    if ny < 0 || ny >= h as i32 {
                        continue;
                    }
                    for dx in -1..=1 {
                        let nx = x + dx;
                        if nx < 0 || nx >= w as i32 {
                            continue;
                        }
                        let ni = ny as usize * w + nx as usize;
                        if dist[ni] != DIST_UNVISITED {
                            continue;
                        }
                        dist[ni] = step as u8 + 1;
                        nxt.push(ni as i32);
                    }
                }
            }
            wave = nxt;
        }
    }

    tighten(0, 0, w, h, &mask)
}

/// Dilate the selection by r px (iterated 3×3) — "grow". BUG-11: r is floored
/// to an integer and the result is clamped into `bounds` (page px) so a mask
/// near the top/left border never yields negative coords.
pub fn grow_mask(m: &SelMask, r: f64, bounds: Option<(usize, usize)>) -> Option<SelMask> {
    // SEC-NEW-02.2: NaN/Infinity/huge radii would overflow the padded buffer
    if !r.is_finite() || r <= 0.0 {
        return Some(m.clone());
    }
    let pad = r.min(512.0).floor() as i32;
    if pad <= 0 {
        return Some(m.clone());
    }
    let pad = pad as usize;
    let w = m.w.checked_add(2 * pad)?;
    let h = m.h.checked_add(2 * pad)?;
    let area = w.checked_mul(h)?;
    let mut cur = vec![0u8; area];
    for y in 0..m.h {
        let dst = (y + pad) * w + pad;
        cur[dst..dst + m.w].copy_from_slice(&m.data[y * m.w..(y + 1) * m.w]);
    }
    for _ in 0..pad {
        // next starts as a copy of cur (TS: new Uint8Array(cur)) so existing
        // ink survives each dilation step
        let mut next = cur.clone();
        for y in 0..h {
            for x in 0..w {
                let i = y * w + x;
                if next[i] != 0 {
                    continue;
                }
                // guarded 8-neighbour read: outside the buffer counts as 0
                // (matches Uint8Array OOB = undefined = falsy in the TS port)
                let at = |dx: i32, dy: i32| -> u8 {
                    let nx = x as i32 + dx;
                    let ny = y as i32 + dy;
                    if nx < 0 || ny < 0 || nx >= w as i32 || ny >= h as i32 {
                        0
                    } else {
                        cur[ny as usize * w + nx as usize]
                    }
                };
                if at(-1, 0) != 0
                    || at(1, 0) != 0
                    || at(0, -1) != 0
                    || at(0, 1) != 0
                    || at(-1, -1) != 0
                    || at(-1, 1) != 0
                    || at(1, -1) != 0
                    || at(1, 1) != 0
                {
                    next[i] = 1;
                }
            }
        }
        cur = next;
    }
    // the scratch is page coords shifted by the pad — undo the shift (§6.38)
    // BUG-11 (round 2): clamp BOTH ends with an explicit shift
    let raw_ox = m.ox - pad as i32;
    let raw_oy = m.oy - pad as i32;
    let x0 = raw_ox.max(0); // never negative, bounds or not
    let y0 = raw_oy.max(0);
    let x1 = bounds
        .map(|(bw, _)| (raw_ox + w as i32).min(bw as i32))
        .unwrap_or(raw_ox + w as i32);
    let y1 = bounds
        .map(|(_, bh)| (raw_oy + h as i32).min(bh as i32))
        .unwrap_or(raw_oy + h as i32);
    if x1 <= x0 || y1 <= y0 {
        return None;
    }
    let cw = (x1 - x0) as usize;
    let ch = (y1 - y0) as usize;
    let shift_x = (x0 - raw_ox) as usize;
    let shift_y = (y0 - raw_oy) as usize;
    if shift_x == 0 && shift_y == 0 && cw == w && ch == h {
        return tighten(raw_ox, raw_oy, w, h, &cur);
    }
    let mut clipped = vec![0u8; cw * ch];
    for y in 0..ch {
        let src = (y + shift_y) * w + shift_x;
        clipped[y * cw..(y + 1) * cw].copy_from_slice(&cur[src..src + cw]);
    }
    tighten(x0, y0, cw, ch, &clipped)
}

/// Erode the selection by r px (iterated 3×3) — "shrink"; null when it
/// erodes away entirely.
pub fn shrink_mask(m: &SelMask, r: i32) -> Option<SelMask> {
    if r <= 0 {
        return Some(m.clone());
    }
    let w = m.w;
    let h = m.h;
    // Any erosion larger than half the smaller dimension necessarily erodes
    // the entire mask to empty; short-circuit before looping up to i32::MAX.
    if (r as usize) > w.min(h) / 2 {
        return None;
    }
    let mut cur = m.data.clone();
    for _ in 0..r {
        let mut next = vec![0u8; w * h];
        for y in 0..h {
            for x in 0..w {
                let i = y * w + x;
                if cur[i] == 0 {
                    continue;
                }
                let mut ok = true;
                'nb: for dy in -1..=1 {
                    for dx in -1..=1 {
                        let nx = x as i32 + dx;
                        let ny = y as i32 + dy;
                        if nx < 0
                            || ny < 0
                            || nx >= w as i32
                            || ny >= h as i32
                            || cur[ny as usize * w + nx as usize] == 0
                        {
                            ok = false;
                            break 'nb;
                        }
                    }
                }
                if ok {
                    next[i] = 1;
                }
            }
        }
        cur = next;
    }
    tighten(m.ox, m.oy, w, h, &cur)
}

/// Masked ink as a tight straight-alpha clip (clipboard copy/cut).
#[derive(Clone, Debug, PartialEq)]
pub struct Clip {
    pub data: Vec<u8>,
    pub width: usize,
    pub height: usize,
    pub ox: i32,
    pub oy: i32,
}

pub fn extract_mask(grid: &TileGrid, m: &SelMask) -> Clip {
    let mut x0 = m.ox + m.w as i32;
    let mut y0 = m.oy + m.h as i32;
    let mut x1 = -1;
    let mut y1 = -1;
    for y in m.oy..m.oy + m.h as i32 {
        for x in m.ox..m.ox + m.w as i32 {
            if m_at(m, x, y) == 0 {
                continue;
            }
            match grid.get_pixel(x, y) {
                Some(p) if p[3] != 0 => {
                    if x < x0 {
                        x0 = x;
                    }
                    if x > x1 {
                        x1 = x;
                    }
                    if y < y0 {
                        y0 = y;
                    }
                    if y > y1 {
                        y1 = y;
                    }
                }
                _ => {}
            }
        }
    }
    let w = if x1 >= x0 { (x1 - x0 + 1) as usize } else { 0 };
    let h = if y1 >= y0 { (y1 - y0 + 1) as usize } else { 0 };
    let mut data = vec![0u8; w * h * 4];
    for y in 0..h as i32 {
        for x in 0..w as i32 {
            if m_at(m, x0 + x, y0 + y) == 0 {
                continue;
            }
            if let Some(p) = grid.get_pixel(x0 + x, y0 + y) {
                let i = (y as usize * w + x as usize) * 4;
                data[i..i + 4].copy_from_slice(&p);
            }
        }
    }
    Clip { data, width: w, height: h, ox: x0, oy: y0 }
}

/// Erase every masked pixel (cut / Delete).
pub fn erase_mask(grid: &mut TileGrid, m: &SelMask) {
    for y in 0..m.h {
        for x in 0..m.w {
            if m.data[y * m.w + x] == 0 {
                continue;
            }
            deposit(grid, m.ox + x as i32, m.oy + y as i32, 0, 0, 0, 1.0, true);
        }
    }
}

/// Paint masked ink with a flat colour, keeping per-pixel alpha (soft edges
/// survive). Returns the pixel count recoloured.
pub fn recolor_mask(grid: &mut TileGrid, m: &SelMask, rgb: [u8; 3]) -> usize {
    let mut n = 0;
    for y in 0..m.h {
        for x in 0..m.w {
            if m.data[y * m.w + x] == 0 {
                continue;
            }
            let px = m.ox + x as i32;
            let py = m.oy + y as i32;
            if let Some(p) = grid.get_pixel(px, py) {
                if p[3] == 0 {
                    continue;
                }
                grid.set_pixel(px, py, rgb[0], rgb[1], rgb[2], p[3]);
                n += 1;
            }
        }
    }
    n
}

/// Invert the RGB of masked ink (alpha preserved). Returns the count.
pub fn invert_mask(grid: &mut TileGrid, m: &SelMask) -> usize {
    let mut n = 0;
    for y in 0..m.h {
        for x in 0..m.w {
            if m.data[y * m.w + x] == 0 {
                continue;
            }
            let px = m.ox + x as i32;
            let py = m.oy + y as i32;
            if let Some(p) = grid.get_pixel(px, py) {
                if p[3] == 0 {
                    continue;
                }
                grid.set_pixel(px, py, 255 - p[0], 255 - p[1], 255 - p[2], p[3]);
                n += 1;
            }
        }
    }
    n
}

/// Read the masked region + its bbox into scratch buffers.
fn read_region(grid: &TileGrid, m: &SelMask) -> (Vec<u8>, Vec<u8>) {
    let (ox, oy, w, h) = (m.ox, m.oy, m.w, m.h);
    let mut src = vec![0u8; w * h * 4];
    let mut sel = vec![0u8; w * h];
    for y in 0..h {
        for x in 0..w {
            if let Some(p) = grid.get_pixel(ox + x as i32, oy + y as i32) {
                let i = (y * w + x) * 4;
                src[i..i + 4].copy_from_slice(&p);
            }
            sel[y * w + x] = m.data[y * m.w + x];
        }
    }
    (src, sel)
}

/// Write a scratch pixel onto the grid at its own alpha (the original is
/// erased first, so this is an exact move).
fn blit_pixel(grid: &mut TileGrid, x: i32, y: i32, src: &[u8], i: usize) {
    let a = src[i + 3] as f64 / 255.0;
    // BUG-RUST-04: 0.004 dropped alpha==1 pixels (1/255 = 0.00392); match deposit
    if a > 0.001 {
        deposit(grid, x, y, src[i], src[i + 1], src[i + 2], a, false);
    }
}

/// Flip axis for flip_mask.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FlipAxis {
    H,
    V,
}

/// Flip the selected object in place (mirror across the bbox centre).
pub fn flip_mask(grid: &mut TileGrid, m: &SelMask, axis: FlipAxis) -> Option<SelMask> {
    let (ox, oy, w, h) = (m.ox, m.oy, m.w, m.h);
    let (src, sel) = read_region(grid, m);
    erase_mask(grid, m);
    let mut data = vec![0u8; w * h];
    for y in 0..h {
        for x in 0..w {
            if sel[y * w + x] == 0 {
                continue;
            }
            let nx = if axis == FlipAxis::H { w - 1 - x } else { x };
            let ny = if axis == FlipAxis::H { y } else { h - 1 - y };
            blit_pixel(grid, ox + nx as i32, oy + ny as i32, &src, (y * w + x) * 4);
            data[ny * w + nx] = 1;
        }
    }
    tighten(ox, oy, w, h, &data)
}

/// Rotate the selected object 90/180/270 degrees clockwise about its bbox
/// corner.
pub fn rotate_mask(grid: &mut TileGrid, m: &SelMask, deg: u32) -> Option<SelMask> {
    if deg != 90 && deg != 180 && deg != 270 {
        return None; // FFI boundary: invalid degrees must not panic
    }
    let (ox, oy, w, h) = (m.ox, m.oy, m.w, m.h);
    let (src, sel) = read_region(grid, m);
    erase_mask(grid, m);
    let nw = if deg == 180 { w } else { h };
    let nh = if deg == 180 { h } else { w };
    let mut data = vec![0u8; nw * nh];
    for y in 0..h {
        for x in 0..w {
            if sel[y * w + x] == 0 {
                continue;
            }
            let (nx, ny) = match deg {
                90 => (h - 1 - y, x),
                180 => (w - 1 - x, h - 1 - y),
                _ => (y, w - 1 - x),
            };
            blit_pixel(grid, ox + nx as i32, oy + ny as i32, &src, (y * w + x) * 4);
            data[ny * nw + nx] = 1;
        }
    }
    tighten(ox, oy, nw, nh, &data)
}

/// Stretch the selected object by (fx, fy) (nearest-neighbour sampling of
/// the ink, anchored at the bbox corner).
pub fn stretch_mask(grid: &mut TileGrid, m: &SelMask, fx: f64, fy: f64) -> Option<SelMask> {
    // SEC-NEW-02.2: NaN slips past `<= 0.0` and huge scales would OOM-abort
    if !fx.is_finite() || !fy.is_finite() || fx <= 0.0 || fy <= 0.0 {
        return Some(m.clone());
    }
    let (ox, oy, w, h) = (m.ox, m.oy, m.w, m.h);
    let nw_f = (w as f64 * fx).round().max(1.0);
    let nh_f = (h as f64 * fy).round().max(1.0);
    if nw_f > 8192.0 || nh_f > 8192.0 {
        return Some(m.clone());
    }
    let (src, sel) = read_region(grid, m);
    erase_mask(grid, m);
    let nw = nw_f as usize;
    let nh = nh_f as usize;
    let mut data = vec![0u8; nw * nh];
    for dy in 0..nh {
        for dx in 0..nw {
            let sxp = (((dx as f64 + 0.5) / fx).floor() as usize).min(w - 1);
            let syp = (((dy as f64 + 0.5) / fy).floor() as usize).min(h - 1);
            let si = syp * w + sxp;
            if sel[si] == 0 {
                continue;
            }
            blit_pixel(grid, ox + dx as i32, oy + dy as i32, &src, si * 4);
            data[dy * nw + dx] = 1;
        }
    }
    tighten(ox, oy, nw, nh, &data)
}

/// Paste a clip onto a grid at (dx, dy) — cross-surface clipboard put.
pub fn paste_clip(grid: &mut TileGrid, clip: &Clip, dx: i32, dy: i32) {
    for y in 0..clip.height {
        for x in 0..clip.width {
            let i = (y * clip.width + x) * 4;
            let a = clip.data[i + 3] as f64 / 255.0;
            if a > 0.001 {
                deposit(
                    grid,
                    clip.ox + dx + x as i32,
                    clip.oy + dy + y as i32,
                    clip.data[i],
                    clip.data[i + 1],
                    clip.data[i + 2],
                    a,
                    false,
                );
            }
        }
    }
}
/// Solid shape selection mask (rect / ellipse) over page coords, bounds
/// inclusive; `kind` anything else is refused. Square/circle presets are
/// enforced by the caller passing a square bounding box.
pub fn shape_mask(kind: &str, x0: i32, y0: i32, x1: i32, y1: i32) -> Option<SelMask> {
    let (x0, x1) = if x0 <= x1 { (x0, x1) } else { (x1, x0) };
    let (y0, y1) = if y0 <= y1 { (y0, y1) } else { (y1, y0) };
    let w_i64 = (x1 as i64) - (x0 as i64) + 1;
    let h_i64 = (y1 as i64) - (y0 as i64) + 1;
    if w_i64 <= 0 || h_i64 <= 0 || w_i64 > 8192 || h_i64 > 8192 {
        return None;
    }
    let w = w_i64 as usize;
    let h = h_i64 as usize;
    let mut data = vec![0u8; w * h];
    if kind == "rect" {
        for d in data.iter_mut() {
            *d = 1;
        }
    } else if kind == "ellipse" {
        // edge coordinates: box spans [x0, x1+1), pixel centers at +0.5
        let cx = (x0 as f64 + x1 as f64 + 1.0) / 2.0;
        let cy = (y0 as f64 + y1 as f64 + 1.0) / 2.0;
        let rx = w as f64 / 2.0;
        let ry = h as f64 / 2.0;
        for y in 0..h {
            for x in 0..w {
                let dx = (x0 + x as i32) as f64 + 0.5 - cx;
                let dy = (y0 + y as i32) as f64 + 0.5 - cy;
                if (dx * dx) / (rx * rx) + (dy * dy) / (ry * ry) <= 1.0 {
                    data[y * w + x] = 1;
                }
            }
        }
    } else {
        return None;
    }
    let edge = edges_of(&SelMask {
        ox: x0,
        oy: y0,
        w,
        h,
        data: data.clone(),
        edge: Vec::new(),
    });
    Some(SelMask {
        ox: x0,
        oy: y0,
        w,
        h,
        data,
        edge,
    })
}
