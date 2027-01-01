//! Flat integer-indexed tile grid — Rust port of
//! `packages/engine/src/raster/tileGrid.ts` (PERF-04 contract: tiles live in a
//! flat `idx = ty*cols + tx` array; `"tx,ty"` string keys exist only at the
//! take_dirty / end_batch / snapshot_tiles API boundaries).
//!
//! Pixel math mirrors the TS bit-for-bit, including `Math.round` (floor(x+0.5))
//! and the float64 source-over division.
pub mod dab;
pub mod stroke;
pub mod tool;
#[cfg(test)]
mod tests;

use std::collections::{HashMap, HashSet};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PageSize {
    pub width: u32,
    pub height: u32,
}

pub struct TileGrid {
    pub tile_size: u32,
    pub cols: usize,
    pub rows: usize,
    pub size: PageSize,
    /// flat tile storage; lazily allocated zeroed tiles
    flat: Vec<Option<Vec<u8>>>,
    /// insertion-ordered dirty tile indices (JS Set semantics)
    dirty: Vec<usize>,
    dirty_seen: HashSet<usize>,

    save_pending: std::collections::HashSet<usize>,
    /// batch snapshots: (tile index, before-image), first-touch order
    batch: Option<Vec<(usize, Vec<u8>)>>,
    batch_seen: HashSet<usize>,
}

/// Tile before-images / snapshots keyed "tx,ty".
pub type TileImages = HashMap<String, Vec<u8>>;

#[cfg(target_arch = "x86_64")]
mod simd_x86;

/// Per-row parameters for the Tier-A soft-dab rim ramp (`blend_row_soft`).
/// Every field is f32 (F32-01); `dy2` carries the f64 row offset cast once
/// per row exactly as the retired closure did, keeping live/batch equality.
#[derive(Clone, Copy, Debug)]
pub struct SoftRamp {
    /// dab center x, pixel units
    pub xc: f32,
    /// squared vertical distance of the row from the dab center
    pub dy2: f32,
    /// dab radius (post-jitter)
    pub r: f32,
    /// antialiasing rim width
    pub rim: f32,
    /// full core alpha = color.a * opacity
    pub ca: f32,
}

impl SoftRamp {
    /// Identical expression to the retired `stamp_dab` closure:
    /// `ca * min((r - sqrt(dx^2 + dy^2)) / rim, 1)`, 0 outside the disk.
    #[inline(always)]
    pub fn alpha(&self, px: i32) -> f32 {
        let dx = px as f32 + 0.5 - self.xc;
        let d = (dx * dx + self.dy2).sqrt();
        if d > self.r {
            return 0.0;
        }
        self.ca * ((self.r - d) / self.rim).min(1.0)
    }
}

/// JS `Math.round` semantics in f32: floor(x + 0.5), clamped to a byte.
/// The TS-parity contract died with the TS app (`f005dbe`); pixel math now
/// runs in f32 for throughput. Determinism is preserved: every operation is
/// a correctly-rounded IEEE-754 f32 (+ − × ÷ sqrt floor), so identical
/// inputs still yield identical bytes on every target. Output may differ by
/// ~1 LSB from the retired f64 blend — goldens were re-baselined.
#[inline]
fn js_round32(v: f32) -> u8 {
    let r = (v + 0.5).floor();
    if r <= 0.0 {
        0
    } else if r >= 255.0 {
        255
    } else {
        r as u8
    }
}

impl TileGrid {
    pub fn new(size: PageSize, tile_size: u32) -> Self {
        let cols = size.width.div_ceil(tile_size) as usize;
        let rows = size.height.div_ceil(tile_size) as usize;
        Self {
            tile_size,
            cols,
            rows,
            size,
            flat: vec![None; cols * rows],
            dirty: Vec::new(),
            dirty_seen: HashSet::new(),
            save_pending: HashSet::new(),
            batch: None,
            batch_seen: HashSet::new(),
        }
    }

    pub fn in_page(&self, x: i32, y: i32) -> bool {
        x >= 0 && y >= 0 && (x as u32) < self.size.width && (y as u32) < self.size.height
    }

    pub fn tile_coords_at(&self, x: i32, y: i32) -> (usize, usize) {
        (
            (x as u32 / self.tile_size) as usize,
            (y as u32 / self.tile_size) as usize,
        )
    }

    pub fn tile_key(tx: usize, ty: usize) -> String {
        format!("{tx},{ty}")
    }

    /// Strict `"<tx>,<ty>"` parse: no extra characters, no fallback.
    pub fn parse_tile_index(key: &str) -> Option<(usize, usize)> {
        let mut it = key.split(',');
        let tx = it.next()?.parse().ok()?;
        let ty = it.next()?.parse().ok()?;
        if it.next().is_some() {
            return None;
        }
        Some((tx, ty))
    }

    pub fn tile_index(key: &str) -> (usize, usize) {
        Self::parse_tile_index(key).unwrap_or((0, 0))
    }

    #[inline]
    fn idx(&self, tx: usize, ty: usize) -> usize {
        ty * self.cols + tx
    }

    fn get_tile_mut(&mut self, tx: usize, ty: usize) -> &mut Vec<u8> {
        let i = self.idx(tx, ty);
        if self.flat[i].is_none() {
            let n = (self.tile_size * self.tile_size * 4) as usize;
            self.flat[i] = Some(vec![0u8; n]);
        }
        self.flat[i].as_mut().unwrap()
    }

    fn tile_slice(&self, tx: usize, ty: usize) -> Option<&[u8]> {
        self.flat[self.idx(tx, ty)].as_deref()
    }

    pub fn get_pixel(&self, x: i32, y: i32) -> Option<[u8; 4]> {
        if !self.in_page(x, y) {
            return None;
        }
        let (tx, ty) = self.tile_coords_at(x, y);
        let Some(t) = self.tile_slice(tx, ty) else {
            return Some([0, 0, 0, 0]); // unallocated tile reads transparent
        };
        let lx = (x - tx as i32 * self.tile_size as i32) as usize;
        let ly = (y - ty as i32 * self.tile_size as i32) as usize;
        let o = (ly * self.tile_size as usize + lx) * 4;
        Some([t[o], t[o + 1], t[o + 2], t[o + 3]])
    }

    /// Direct pixel write (marks tile dirty). Clipped to page.
    pub fn set_pixel(&mut self, x: i32, y: i32, r: u8, g: u8, b: u8, a: u8) {
        if !self.in_page(x, y) {
            return;
        }
        let (tx, ty) = self.tile_coords_at(x, y);
        let i = self.idx(tx, ty);
        if self.batch.is_some() && !self.batch_seen.contains(&i) {
            let src = self.flat[i].clone().unwrap_or_default();
            if let Some(bat) = &mut self.batch {
                bat.push((i, src));
            }
            self.batch_seen.insert(i);
        }
        let ts = self.tile_size as i32;
        let t = self.get_tile_mut(tx, ty);
        let lx = (x - tx as i32 * ts) as usize;
        let ly = (y - ty as i32 * ts) as usize;
        let o = (ly * ts as usize + lx) * 4;
        t[o] = r;
        t[o + 1] = g;
        t[o + 2] = b;
        t[o + 3] = a;
        self.mark_dirty(i);
    }

    /// PERF-04 + F32-01: zero-allocation source-over / destination-out blend
    /// of one dab pixel, computed entirely in f32 (see `js_round32`). Kept
    /// mathematically identical to the `blend_row` fast path: both run this
    /// exact op sequence, so batch/live outputs match bit-for-bit.
    #[allow(clippy::too_many_arguments)]
    pub fn blend_pixel(&mut self, x: i32, y: i32, r: u8, g: u8, b: u8, a: f64, eraser: bool) {
        if !self.in_page(x, y) {
            return;
        }
        let a = a as f32;
        if a <= 0.001 {
            return;
        }
        let (tx, ty) = self.tile_coords_at(x, y);
        let i = self.idx(tx, ty);
        if self.batch.is_some() && !self.batch_seen.contains(&i) {
            let src = self.flat[i].clone().unwrap_or_default();
            if let Some(bat) = &mut self.batch {
                bat.push((i, src));
            }
            self.batch_seen.insert(i);
        }
        let ts = self.tile_size as i32;
        let t = self.get_tile_mut(tx, ty);
        let lx = (x - tx as i32 * ts) as usize;
        let ly = (y - ty as i32 * ts) as usize;
        let o = (ly * ts as usize + lx) * 4;
        let da = t[o + 3] as f32 / 255.0;
        if eraser {
            t[o + 3] = js_round32(da * (1.0 - a) * 255.0);
        } else {
            let na = a + da * (1.0 - a);
            let inv = if na == 0.0 { 1.0 } else { na };
            t[o] = js_round32((r as f32 * a + t[o] as f32 * da * (1.0 - a)) / inv);
            t[o + 1] = js_round32((g as f32 * a + t[o + 1] as f32 * da * (1.0 - a)) / inv);
            t[o + 2] = js_round32((b as f32 * a + t[o + 2] as f32 * da * (1.0 - a)) / inv);
            t[o + 3] = js_round32(na * 255.0);
        }
        self.mark_dirty(i);
    }

    fn mark_dirty(&mut self, i: usize) {
        // save_pending is independent of the upload drain set: stroke_push /
        // page_stamp drain `dirty` to hand tiles to Dart, but raster save
        // must still know which tiles changed since the last save.
        self.save_pending.insert(i);
        if self.dirty_seen.insert(i) {
            self.dirty.push(i);
        }
    }

    /// Tiles with unsaved raster changes (keys `"tx,ty"`), then clear.
    pub fn take_save_pending(&mut self) -> Vec<String> {
        let out: Vec<String> = self
            .save_pending
            .iter()
            .map(|&i| {
                let ty = i / self.cols;
                let tx = i - ty * self.cols;
                Self::tile_key(tx, ty)
            })
            .collect();
        self.save_pending.clear();
        out
    }

    /// Row-span blend fast path (frame-budget work): one tile lookup and one
    /// dirty mark per span instead of per pixel, with the EXACT `blend_pixel`
    /// f32 math so output stays bit-identical. Falls back to per-pixel
    /// blending while a batch snapshot is active so undo snapshots stay
    /// exact (the f32 closure value widens to f64 losslessly and narrows
    /// back identically inside `blend_pixel`).
    #[allow(clippy::too_many_arguments)]
    pub fn blend_row<F>(
        &mut self,
        x0: i32,
        x1: i32,
        y: i32,
        r: u8,
        g: u8,
        b: u8,
        eraser: bool,
        alpha: F,
    ) where
        F: Fn(i32) -> f32,
    {
        if y < 0 || y >= self.size.height as i32 {
            return;
        }
        let x0 = x0.max(0);
        let x1 = x1.min(self.size.width as i32 - 1);
        if x0 > x1 {
            return;
        }
        // TIER-B-CPU (same fix as blend_row_soft): undo-snapshot first-touch
        // is pixel-independent — register once per tile below and run the
        // span loop even while batching. Bit-exact for the same reasons.
        let ts = self.tile_size as i32;
        let ty = y / ts;
        let ly = (y - ty * ts) as usize;
        let mut x = x0;
        while x <= x1 {
            let tx = x / ts;
            let span_end = ((tx + 1) * ts - 1).min(x1);
            let i = self.idx(tx as usize, ty as usize);
            if self.batch.is_some() && !self.batch_seen.contains(&i) {
                let src = self.flat[i].clone().unwrap_or_default();
                if let Some(bat) = &mut self.batch {
                    bat.push((i, src));
                }
                self.batch_seen.insert(i);
            }
            let t = self.get_tile_mut(tx as usize, ty as usize);
            let base = ly * ts as usize;
            let mut wrote = false;
            let mut px = x;
            while px <= span_end {
                let a = alpha(px);
                if a <= 0.001 {
                    px += 1;
                    continue;
                }
                let o = (base + (px - tx * ts) as usize) * 4;
                let da = t[o + 3] as f32 / 255.0;
                if eraser {
                    t[o + 3] = js_round32(da * (1.0 - a) * 255.0);
                } else {
                    let na = a + da * (1.0 - a);
                    let inv = if na == 0.0 { 1.0 } else { na };
                    t[o] = js_round32((r as f32 * a + t[o] as f32 * da * (1.0 - a)) / inv);
                    t[o + 1] = js_round32((g as f32 * a + t[o + 1] as f32 * da * (1.0 - a)) / inv);
                    t[o + 2] = js_round32((b as f32 * a + t[o + 2] as f32 * da * (1.0 - a)) / inv);
                    t[o + 3] = js_round32(na * 255.0);
                }
                wrote = true;
                px += 1;
            }
            if wrote {
                self.mark_dirty(i);
            }
            x = span_end + 1;
        }
    }

    /// Tier-A fast path for soft dabs (2026-12-18): ONE call per row that
    /// blends three homogeneous spans — left rim ramp, constant-alpha core,
    /// right rim ramp. The alpha expression is the same f32 math as the old
    /// `stamp_dab` closure (`ca * min((r - d)/rim, 1)`, d = sqrt(dx² + dy²)),
    /// but with no closure indirection the spans auto-vectorize; the core
    /// span replaces the `min(…, 1)` clamp with geometry, agreeing up to a
    /// possible ±1 LSB at the exact band boundary (F32-01-class quantization,
    /// FMA-contraction precedent). Batch/undo-snapshot mode falls back to
    /// per-pixel `blend_pixel` so undo semantics are untouched.
    #[allow(clippy::too_many_arguments)]
    pub fn blend_row_soft(
        &mut self,
        x0: i32,
        x1: i32,
        core_lo: i32,
        core_hi: i32,
        y: i32,
        col_r: u8,
        col_g: u8,
        col_b: u8,
        eraser: bool,
        ramp: &SoftRamp,
    ) {
        if y < 0 || y >= self.size.height as i32 {
            return;
        }
        let x0 = x0.max(0);
        let x1 = x1.min(self.size.width as i32 - 1);
        if x0 > x1 {
            return;
        }
        // TIER-B-CPU (2026-12-18): batch/undo-snapshot mode NO LONGER falls
        // back to per-pixel blend_pixel. The only per-stroke work the undo
        // snapshot needs is the tile before-image at FIRST TOUCH — which is
        // pixel-independent — so it is hoisted to once per tile below and
        // the span fast path runs for every stroke. Bit-exactness: the
        // before-image is captured before any pixel of this stroke can have
        // modified that tile (same guarantee as the retired fallback, which
        // registered inside blend_pixel at its first painted pixel), and
        // blend_run mirrors blend_pixel's f32 ops one-for-one. Worst-case
        // deviation vs the old path: a tile may be snapshotted when a span
        // touched it but every pixel landed under the alpha guard — undo
        // then restores identical bytes (wasted 256 KB clone, no visual or
        // hash effect).
        let ts = self.tile_size as i32;
        let ty = y / ts;
        let ly = (y - ty * ts) as usize;
        let mut x = x0;
        while x <= x1 {
            let tx = x / ts;
            let seg_hi = ((tx + 1) * ts - 1).min(x1);
            let i = self.idx(tx as usize, ty as usize);
            if self.batch.is_some() && !self.batch_seen.contains(&i) {
                let src = self.flat[i].clone().unwrap_or_default();
                if let Some(bat) = &mut self.batch {
                    bat.push((i, src));
                }
                self.batch_seen.insert(i);
            }
            let t = self.get_tile_mut(tx as usize, ty as usize);
            let base = ly * ts as usize;
            let mut wrote = false;
            // Partition exactly [x..=seg_hi] into ramp/core/ramp runs.
            // Runs must never cross the tile boundary (index safety) and
            // an empty core band (core_lo > core_hi) means all-ramp.
            let has_core = core_lo <= core_hi;
            let tile_left = tx * ts;
            if !has_core {
                wrote |= Self::blend_run(t, base, tile_left, x, seg_hi, None, col_r, col_g, col_b, eraser, ramp);
            } else {
                let left_end = (core_lo - 1).min(seg_hi);
                if x <= left_end {
                    wrote |= Self::blend_run(t, base, tile_left, x, left_end, None, col_r, col_g, col_b, eraser, ramp);
                }
                let a = core_lo.max(x);
                let b = core_hi.min(seg_hi);
                if a <= b {
                    wrote |= Self::blend_run(t, base, tile_left, a, b, Some(ramp.ca), col_r, col_g, col_b, eraser, ramp);
                }
                let rstart = (core_hi + 1).max(x);
                if rstart <= seg_hi {
                    wrote |= Self::blend_run(t, base, tile_left, rstart, seg_hi, None, col_r, col_g, col_b, eraser, ramp);
                }
            }
            if wrote {
                self.mark_dirty(i);
            }
            x = seg_hi + 1;
        }
    }

    /// One homogeneous span within a single tile row. `constant = Some(a)`
    /// paints every pixel at fixed alpha; `None` evaluates the rim ramp.
    /// Straight-line inner loop (no closures, no tile lookups, no early
    /// exit other than the alpha guard) so LLVM can vectorize; the blend
    /// expression mirrors `blend_pixel` op-for-op.
    /// Dispatcher: complete 8-pixel groups go through the runtime-detected
    /// AVX2 path (paint tools only); the scalar loop keeps textured/eraser
    /// spans and every remainder. Output is bit-identical across paths —
    /// see `simd_x86` module docs and the equivalence test.
    #[allow(clippy::too_many_arguments)]
    fn blend_run(
        t: &mut [u8],
        base: usize,
        tile_left: i32,
        xa: i32,
        xb: i32,
        constant: Option<f32>,
        col_r: u8,
        col_g: u8,
        col_b: u8,
        eraser: bool,
        ramp: &SoftRamp,
    ) -> bool {
        if !eraser {
            #[cfg(target_arch = "x86_64")]
            {
                if simd_x86::have_avx2() {
                    let mut wrote = false;
                    let mut px = xa;
                    while px + 8 <= xb + 1 {
                        let o = (base + (px - tile_left) as usize) * 4;
                        if o + 32 > t.len() {
                            break; // row-edge safety; scalar finishes
                        }
                        wrote |= unsafe {
                            simd_x86::blend_run8(t, o, px, constant, col_r, col_g, col_b, ramp)
                        };
                        px += 8;
                    }
                    if px > xb {
                        return wrote;
                    }
                    let tail = Self::blend_run_scalar(
                        t, base, tile_left, px, xb, constant, col_r, col_g, col_b, false, ramp,
                    );
                    return wrote || tail;
                }
            }
        }
        Self::blend_run_scalar(
            t, base, tile_left, xa, xb, constant, col_r, col_g, col_b, eraser, ramp,
        )
    }

    #[allow(clippy::too_many_arguments)]
    #[inline(always)]
    fn blend_run_scalar(
        t: &mut [u8],
        base: usize,
        tile_left: i32,
        xa: i32,
        xb: i32,
        constant: Option<f32>,
        col_r: u8,
        col_g: u8,
        col_b: u8,
        eraser: bool,
        ramp: &SoftRamp,
    ) -> bool {
        let mut wrote = false;
        for px in xa..=xb {
            let a = match constant {
                Some(c) => c,
                None => ramp.alpha(px),
            };
            if a <= 0.001 {
                continue;
            }
            let o = (base + (px - tile_left) as usize) * 4;
            let da = t[o + 3] as f32 / 255.0;
            if eraser {
                t[o + 3] = js_round32(da * (1.0 - a) * 255.0);
            } else {
                let na = a + da * (1.0 - a);
                let inv = if na == 0.0 { 1.0 } else { na };
                t[o] = js_round32((col_r as f32 * a + t[o] as f32 * da * (1.0 - a)) / inv);
                t[o + 1] = js_round32((col_g as f32 * a + t[o + 1] as f32 * da * (1.0 - a)) / inv);
                t[o + 2] = js_round32((col_b as f32 * a + t[o + 2] as f32 * da * (1.0 - a)) / inv);
                t[o + 3] = js_round32(na * 255.0);
            }
            wrote = true;
        }
        wrote
    }

    pub fn mark_all_dirty(&mut self) {
        for i in 0..self.cols * self.rows {
            self.mark_dirty(i);
        }
    }

    /// True when unsaved dirty tiles are pending (eviction guard).
    pub fn has_dirty(&self) -> bool {
        !self.dirty.is_empty()
    }

    /// BUG-R3-03: true when pixels exist that are not yet on disk —
    /// surface eviction must never drop these.
    pub fn has_unsaved(&self) -> bool {
        !self.dirty.is_empty() || !self.save_pending.is_empty()
    }

    /// BUG-R3-01: (tx, ty) of every allocated tile, row-major.
    pub fn allocated_tiles(&self) -> Vec<(usize, usize)> {
        let mut out = Vec::new();
        for (i, slot) in self.flat.iter().enumerate() {
            if slot.is_some() {
                out.push((i % self.cols, i / self.cols));
            }
        }
        out
    }

    /// PERF-NEW-02.2: drain the dirty set as `(tx, ty)` coords - the live
    /// path never round-trips through `"tx,ty"` Strings.
    pub fn take_dirty_coords(&mut self) -> Vec<(usize, usize)> {
        let out = self
            .dirty
            .iter()
            .map(|&i| {
                let ty = i / self.cols;
                let tx = i - ty * self.cols;
                (tx, ty)
            })
            .collect();
        self.dirty.clear();
        self.dirty_seen.clear();
        out
    }

    /// PERF-NEW-02.1/3: ONE allocation of premultiplied upload bytes.
    /// Unallocated tiles return zeros; `a == 0` / `a == 255` skip the
    /// multiply; the general case rounds (`+127`) instead of truncating so
    /// anti-aliased edges do not darken by 1 LSB.
    pub fn tile_bytes_premultiplied(&self, tx: usize, ty: usize) -> Vec<u8> {
        let n = self.tile_size as usize;
        let mut out = vec![0u8; n * n * 4];
        let Some(src) = self.tile_slice(tx, ty) else {
            return out;
        };
        for i in (0..out.len()).step_by(4) {
            let s = &src[i..i + 4];
            let dst = &mut out[i..i + 4];
            let a = s[3] as u32;
            if a == 0 {
                continue; // already zeroed
            }
            if a == 255 {
                dst[0] = s[0];
                dst[1] = s[1];
                dst[2] = s[2];
                dst[3] = 255;
            } else {
                dst[0] = ((s[0] as u32 * a + 127) / 255) as u8;
                dst[1] = ((s[1] as u32 * a + 127) / 255) as u8;
                dst[2] = ((s[2] as u32 * a + 127) / 255) as u8;
                dst[3] = s[3];
            }
        }
        out
    }

    pub fn take_dirty(&mut self) -> Vec<String> {
        let out = self
            .dirty
            .iter()
            .map(|&i| {
                let ty = i / self.cols;
                let tx = i - ty * self.cols;
                Self::tile_key(tx, ty)
            })
            .collect();
        self.dirty.clear();
        self.dirty_seen.clear();
        out
    }

    pub fn begin_batch(&mut self) {
        self.batch = Some(Vec::new());
        self.batch_seen.clear();
    }

    /// End batch; returns (before-images keyed "tx,ty", touched keys in
    /// first-touch order).
    pub fn end_batch(&mut self) -> Option<(TileImages, Vec<String>)> {
        let bat = self.batch.take()?;
        let mut images = HashMap::new();
        let mut keys = Vec::new();
        for (i, data) in bat {
            let ty = i / self.cols;
            let tx = i - ty * self.cols;
            let k = Self::tile_key(tx, ty);
            keys.push(k.clone());
            images.insert(k, data);
        }
        Some((images, keys))
    }

    pub fn snapshot_tiles(&self, keys: &[String]) -> TileImages {
        let mut out = HashMap::new();
        for k in keys {
            let (tx, ty) = Self::tile_index(k);
            if let Some(t) = self.tile_slice(tx, ty) {
                out.insert(k.clone(), t.to_vec());
            }
        }
        out
    }

    /// Clear RGBA where `allow` (row-major, `aw` wide) is 0 inside `bounds`
    /// (x, y, w, h in page px) — the gutter clip (slice I): ink may live in
    /// cells (and outside the content box) but never in the gaps between
    /// cells. Returns the changed tile keys ("tx,ty").
    pub fn clip_inside(
        &mut self,
        allow: &[u8],
        aw: usize,
        bounds: (i32, i32, i32, i32),
    ) -> Vec<String> {
        let (bx, by, bw, bh) = bounds;
        let ts = self.tile_size as i32;
        let tsu = self.tile_size as usize;
        let pw = self.size.width as i32;
        let ph = self.size.height as i32;
        let mut keys = Vec::new();
        for ty in 0..self.rows {
            let y0 = ty as i32 * ts;
            let y1 = (y0 + ts).min(ph);
            if y1 <= by || y0 >= by + bh {
                continue;
            }
            for tx in 0..self.cols {
                let x0 = tx as i32 * ts;
                let x1 = (x0 + ts).min(pw);
                if x1 <= bx || x0 >= bx + bw {
                    continue;
                }
                let i = self.idx(tx, ty);
                let Some(tile) = self.flat[i].as_deref_mut() else {
                    continue;
                };
                let mut changed = false;
                for y in y0.max(by)..y1.min(by + bh) {
                    for x in x0.max(bx)..x1.min(bx + bw) {
                        let ai = ((y - by) as usize) * aw + ((x - bx) as usize);
                        if ai < allow.len() && allow[ai] == 0 {
                            let d = (((y - y0) as usize) * tsu + (x - x0) as usize) * 4;
                            if d + 3 < tile.len()
                                && (tile[d] != 0
                                    || tile[d + 1] != 0
                                    || tile[d + 2] != 0
                                    || tile[d + 3] != 0)
                            {
                                tile[d] = 0;
                                tile[d + 1] = 0;
                                tile[d + 2] = 0;
                                tile[d + 3] = 0;
                                changed = true;
                            }
                        }
                    }
                }
                if changed {
                    self.mark_dirty(i);
                    self.save_pending.insert(i);
                    keys.push(format!("{tx},{ty}"));
                }
            }
        }
        keys
    }

    pub fn restore_tiles(&mut self, snap: &TileImages) -> Vec<String> {
        let mut keys = Vec::new();
        for (k, data) in snap {
            // Security review H1 (2026-12-19): snapshot keys arrive from
            // disk (history.json) and must never index the grid unchecked.
            // A bogus "999,0" panicked flat[]; near-usize::MAX keys wrapped
            // idx() and silently aliased a real tile; malformed keys fell
            // back to (0,0) and overwrote it. Same rule as PagePersistence
            // ::load: strict parse + in-grid bounds, else skip the entry.
            let Some((tx, ty)) = Self::parse_tile_index(k) else {
                continue;
            };
            if tx >= self.cols || ty >= self.rows {
                continue;
            }
            let i = self.idx(tx, ty);
            if data.is_empty() {
                // BUG-RUST-03a: the batch captured an unallocated tile;
                // return it to the zero-memory transparent state instead of
                // copying a 0-byte slice into an allocated tile (panic).
                self.flat[i] = None;
            } else {
                let expected = (self.tile_size as usize) * (self.tile_size as usize) * 4;
                if data.len() != expected {
                    continue;
                }
                let t = self.get_tile_mut(tx, ty);
                t.copy_from_slice(data);
            }
            self.mark_dirty(i);
            keys.push(k.clone());
        }
        keys
    }

    /// Replace one tile's pixels (persistence load path); allocates if the
    /// tile was unallocated. Wrong-sized buffers are ignored, never panic.
    pub fn set_tile(&mut self, tx: usize, ty: usize, rgba: &[u8]) {
        if ty >= self.rows || tx >= self.cols {
            return;
        }
        let want = (self.tile_size as usize) * (self.tile_size as usize) * 4;
        if rgba.len() != want {
            return;
        }
        let i = self.idx(tx, ty);
        let t = self.get_tile_mut(tx, ty);
        t.copy_from_slice(rgba);
        self.mark_dirty(i);
    }

    /// Full bytes of one tile (zeros when unallocated) — the upload path.
    pub fn tile_bytes(&self, tx: usize, ty: usize) -> Vec<u8> {
        match self.tile_slice(tx, ty) {
            Some(t) => t.to_vec(),
            // in-page but unallocated: transparent zeros (never empty — the
            // PNG encoder and stamp upload expect a full tile)
            None if ty < self.rows && tx < self.cols => {
                let n = self.tile_size as usize;
                vec![0u8; n * n * 4]
            }
            None => Vec::new(),
        }
    }

    /// Copy whole tiles into a dst buffer (stride = dst_width pixels).
    pub fn copy_tiles_into(&self, dst: &mut [u8], dst_width: usize) {
        for ty in 0..self.rows {
            for tx in 0..self.cols {
                let Some(t) = self.tile_slice(tx, ty) else { continue };
                let x0 = (tx * self.tile_size as usize) as i32;
                let y0 = (ty * self.tile_size as usize) as i32;
                let w = std::cmp::min(self.tile_size as i32, self.size.width as i32 - x0) as usize;
                let h = std::cmp::min(self.tile_size as i32, self.size.height as i32 - y0) as usize;
                for row in 0..h {
                    let src = row * self.tile_size as usize * 4;
                    let d = ((y0 + row as i32) as usize * dst_width + x0 as usize) * 4;
                    dst[d..d + w * 4].copy_from_slice(&t[src..src + w * 4]);
                }
            }
        }
    }
}
#[cfg(test)]
mod simd_equiv {
    //! AVX2 span blend must be BIT-identical to the scalar reference on
    //! randomized tile content, across ramp and constant spans, partial
    //! groups, full groups and the alpha-guard boundary. The dispatcher's
    //! chunk+tail split is mirrored here so any mismatch is SIMD vs scalar
    //! math only. (Whole-pipeline determinism stays guarded by hash01.)
    use crate::raster::{PageSize, SoftRamp, TileGrid};

    struct Lcg(u32);
    impl Lcg {
        fn next(&mut self) -> u8 {
            self.0 = self.0.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (self.0 >> 23) as u8
        }
    }

    #[test]
    #[cfg(target_arch = "x86_64")]
    fn avx2_blend_matches_scalar_bit_exact() {
        if !super::simd_x86::have_avx2() {
            eprintln!("no AVX2 on this host; equivalence probe skipped");
            return;
        }
        let ts = 64usize;
        let mut seed = Lcg(0xC0FFEE);
        for trial in 0..24 {
            let mut base_tile = vec![0u8; ts * ts * 4];
            for b in base_tile.iter_mut() {
                *b = seed.next();
            }
            let row = (trial % 16) + 1;
            let base = row * ts; // PIXEL offset (o multiplies by 4 downstream)
            let x0 = ((trial * 7) % 40) as i32;
            let x1 = x0 + (trial % 30) as i32 + 1; // spans 2..31 px, tails galore
            let ramp = SoftRamp {
                xc: 20.5 + trial as f32 * 0.37,
                dy2: (trial % 9) as f32 * 1.75,
                r: 6.0 + (trial % 17) as f32,
                rim: [0.5f32, 1.0, 2.5, 4.0][trial % 4],
                ca: 0.05 + (trial % 19) as f32 * 0.05, // crosses the 0.001 guard
            };
            for constant in [None, Some(0.85f32), Some(0.0009f32)] {
                let mut a = base_tile.clone();
                let mut b = base_tile.clone();
                let w_s = TileGrid::blend_run_scalar(
                    &mut a, base, 0, x0, x1, constant, 210, 40, 90, false, &ramp,
                );
                // dispatcher-mirror: 8-chunks via AVX2 then scalar tail
                let mut wrote = false;
                let mut px = x0;
                while px + 8 <= x1 + 1 {
                    let o = (base + px as usize) * 4;
                    if o + 32 > b.len() {
                        break;
                    }
                    wrote |= unsafe {
                        super::simd_x86::blend_run8(&mut b, o, px, constant, 210, 40, 90, &ramp)
                    };
                    px += 8;
                }
                if px <= x1 {
                    wrote |= TileGrid::blend_run_scalar(
                        &mut b, base, 0, px, x1, constant, 210, 40, 90, false, &ramp,
                    );
                }
                assert_eq!(w_s, wrote, "wrote-flag mismatch trial {trial} c={constant:?}");
                assert_eq!(a, b, "bytes diverge trial {trial} const={constant:?}");
            }
        }
    }

    #[test]
    fn grid_smoke_for_simd_page() {
        // keep PageSize import used on non-x86 too
        let g = TileGrid::new(PageSize { width: 64, height: 64 }, 64);
        assert_eq!(g.cols, 1);
        assert_eq!(g.rows, 1);
    }
}
