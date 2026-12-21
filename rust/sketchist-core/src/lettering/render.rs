//! Lettering raster export — renders persisted top objects (balloons + text
//! fields) into straight-alpha RGBA overlays, one per z-layer (under / over
//! the cell borders), so every export format (PNG/SVG/PDF/CBZ/webtoon)
//! finally carries the page's lettering.
//!
//! Mirrors the on-screen painters — `flutter/lib/balloons.dart`
//! `_paintSpeech`/`_paintThought` (+ trail) and `text_fields.dart`
//! `paintTextFieldBody` — and reuses the same layout sources as the app:
//! `wrap_text` + `measure_text` over the bundled TTFs (wrapping matches the
//! app exactly; `TextPainter`'s default `textWidthBasis.parent` means
//! center/right align within the full layout width). Glyphs rasterize
//! through `ab_glyph`'s own outline rasterizer (`OutlinedGlyph::draw`
//! coverage callback) — `ab_glyph_rasterizer` is already in the tree as an
//! `ab_glyph` dependency, so this adds **no new crates**.
//!
//! Documented deviations:
//! * glyph antialiasing differs from Flutter's TextPainter (same bundled
//!   fonts, different rasterizer);
//! * synthetic-bold families (no bundled Bold face) render with the bold
//!   advance the metrics convention adds (`+size·0.04`) but normal weight;
//! * `contain_in_cell` and rotation are not applied (default off; the
//!   current UI never emits non-zero rotation);
//! * thought-cloud lobes fill individually (opaque fills make the union
//!   exact) and stroke as a true union outline (mask + dilation).

use super::geometry::wrap_text;
use super::metrics::{bundled_font_for, measure_text};
use super::types::Rgb;
// NB: aliased on purpose — under rustc 1.100 the bare name `TextAlign` in a
// qualified pattern/expression resolves as an *expression* ("expected a
// pattern, found an expression") in same-crate import contexts; the alias
// compiles clean. Keep using `Align::…` here (and the ffi constructs
// `OverlayText { align: sketchist_core::lettering::types::TextAlign::… }`,
// the same type).
use super::types::TextAlign as Align;
use ab_glyph::{point, Font, FontRef, Glyph, PxScale, ScaleFont};

const TAU: f64 = std::f64::consts::TAU;

/// One persisted balloon top object (the flat `BalloonSpec.toJsonMap`
/// dialect sketchist-ffi parses).
#[derive(Clone, Debug, PartialEq)]
pub struct OverlayBalloon {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    /// `balloonType == "thought"`.
    pub thought: bool,
    pub tail_x: f64,
    pub tail_y: f64,
    pub tail_width: f64,
    pub trail_count: i32,
    pub fill: Rgb,
    pub border: Rgb,
    pub border_width: f64,
    pub on_top: bool,
}

/// One persisted text-field top object (the flat `TextFieldSpec.toJsonMap`
/// dialect).
#[derive(Clone, Debug, PartialEq)]
pub struct OverlayText {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    pub content: String,
    pub font_family: String,
    pub font_size: f64,
    pub align: Align,
    pub color: Rgb,
    pub bold: bool,
    pub border_color: Rgb,
    /// 0 hides the border (the text bar's thickness-0 convention).
    pub border_width: f64,
    /// `gutterEnabled ? gutterWidth : 0` — the on-screen content inset.
    pub inset: f64,
    pub on_top: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub enum OverlayObject {
    Balloon(OverlayBalloon),
    Text(OverlayText),
}

/// Render z-ordered top objects into two straight-alpha RGBA overlays of
/// `w×h` page pixels: `(under_cell_borders, over_cell_borders)`. Objects
/// route by their `on_top` flag, preserving array order within each layer
/// (the persisted z-order).
pub fn render_overlays(objects: &[OverlayObject], w: u32, h: u32) -> (Vec<u8>, Vec<u8>) {
    let mut under = Canvas::new(w, h);
    let mut over = Canvas::new(w, h);
    for o in objects {
        let canvas = match o {
            OverlayObject::Balloon(b) if !b.on_top => &mut under,
            OverlayObject::Text(t) if !t.on_top => &mut under,
            _ => &mut over,
        };
        match o {
            OverlayObject::Balloon(b) => paint_balloon(canvas, b),
            OverlayObject::Text(t) => paint_text(canvas, t),
        }
    }
    (under.rgba, over.rgba)
}

/// src-over blend a page-space overlay onto a base buffer (`base_w×base_h`,
/// possibly bleed-expanded), placing the overlay's `(0,0)` at pixel
/// `(ox, oy)`.
#[allow(clippy::too_many_arguments)]
pub fn blend_overlay(
    base: &mut [u8],
    base_w: u32,
    base_h: u32,
    overlay: &[u8],
    overlay_w: u32,
    overlay_h: u32,
    ox: i64,
    oy: i64,
) {
    let (bw, bh) = (base_w as usize, base_h as usize);
    let (ow, oh) = (overlay_w as usize, overlay_h as usize);
    if overlay.len() < ow * oh * 4 || base.len() < bw * bh * 4 {
        return;
    }
    for y in 0..oh {
        for x in 0..ow {
            let sa = overlay[(y * ow + x) * 4 + 3];
            if sa == 0 {
                continue;
            }
            let dx = x as i64 + ox;
            let dy = y as i64 + oy;
            if dx < 0 || dy < 0 || dx >= bw as i64 || dy >= bh as i64 {
                continue;
            }
            let p = (dy as usize * bw + dx as usize) * 4;
            let s = sa as f32 / 255.0;
            let da = base[p + 3] as f32 / 255.0;
            let oa = s + da * (1.0 - s);
            if oa <= 0.0 {
                continue;
            }
            base[p] = ((overlay[(y * ow + x) * 4] as f32 * s
                + base[p] as f32 * da * (1.0 - s))
                / oa)
                .round()
                .min(255.0) as u8;
            base[p + 1] = ((overlay[(y * ow + x) * 4 + 1] as f32 * s
                + base[p + 1] as f32 * da * (1.0 - s))
                / oa)
                .round()
                .min(255.0) as u8;
            base[p + 2] = ((overlay[(y * ow + x) * 4 + 2] as f32 * s
                + base[p + 2] as f32 * da * (1.0 - s))
                / oa)
                .round()
                .min(255.0) as u8;
            base[p + 3] = (oa * 255.0).round().min(255.0) as u8;
        }
    }
}

// -- canvas primitives ------------------------------------------------------

struct Canvas {
    rgba: Vec<u8>,
    w: usize,
    h: usize,
}

impl Canvas {
    fn new(w: u32, h: u32) -> Self {
        Self {
            rgba: vec![0; (w as usize) * (h as usize) * 4],
            w: w as usize,
            h: h as usize,
        }
    }

    fn put_opaque(&mut self, x: i64, y: i64, c: Rgb) {
        if x < 0 || y < 0 || x >= self.w as i64 || y >= self.h as i64 {
            return;
        }
        let p = (y as usize * self.w + x as usize) * 4;
        self.rgba[p] = c.r;
        self.rgba[p + 1] = c.g;
        self.rgba[p + 2] = c.b;
        self.rgba[p + 3] = 255;
    }

    /// src-over one pixel with a coverage value (0..1) — used for glyph AA.
    fn put_covered(&mut self, x: i64, y: i64, c: Rgb, cov: f32) {
        if x < 0 || y < 0 || x >= self.w as i64 || y >= self.h as i64 || cov <= 0.0 {
            return;
        }
        let s = cov.min(1.0);
        let p = (y as usize * self.w + x as usize) * 4;
        let da = self.rgba[p + 3] as f32 / 255.0;
        let oa = s + da * (1.0 - s);
        self.rgba[p] =
            ((c.r as f32 * s + self.rgba[p] as f32 * da * (1.0 - s)) / oa).round() as u8;
        self.rgba[p + 1] =
            ((c.g as f32 * s + self.rgba[p + 1] as f32 * da * (1.0 - s)) / oa).round() as u8;
        self.rgba[p + 2] =
            ((c.b as f32 * s + self.rgba[p + 2] as f32 * da * (1.0 - s)) / oa).round() as u8;
        self.rgba[p + 3] = (oa * 255.0).round().min(255.0) as u8;
    }

    /// Analytic scanline ellipse fill (opaque).
    fn fill_ellipse(&mut self, cx: f64, cy: f64, rx: f64, ry: f64, c: Rgb) {
        if rx <= 0.0 || ry <= 0.0 {
            return;
        }
        let y0 = (cy - ry).floor().max(0.0) as i64;
        let y1 = (cy + ry).ceil().min(self.h as f64) as i64;
        for y in y0..y1 {
            let dy = (y as f64 + 0.5 - cy) / ry;
            if dy.abs() >= 1.0 {
                continue;
            }
            let dx = rx * (1.0 - dy * dy).sqrt();
            let x0 = (cx - dx).floor().max(0.0) as i64;
            let x1 = (cx + dx).ceil().min(self.w as f64) as i64;
            for x in x0..x1 {
                self.put_opaque(x, y, c);
            }
        }
    }

    /// Scanline even-odd polygon fill (opaque) — convex shapes only
    /// (tails, text-field borders); parity == nonzero winding for convex.
    fn fill_polygon(&mut self, pts: &[(f64, f64)], c: Rgb) {
        if pts.len() < 3 {
            return;
        }
        let ymin = pts
            .iter()
            .map(|p| p.1.floor() as i64)
            .min()
            .unwrap_or(0)
            .max(0);
        let ymax = pts
            .iter()
            .map(|p| p.1.ceil() as i64)
            .max()
            .unwrap_or(0)
            .min(self.h as i64 - 1);
        let mut xs: Vec<f64> = Vec::new();
        for y in ymin..=ymax {
            xs.clear();
            let yc = y as f64 + 0.5;
            for i in 0..pts.len() {
                let (x1, y1) = pts[i];
                let (x2, y2) = pts[(i + 1) % pts.len()];
                if (y1 <= yc && y2 > yc) || (y2 <= yc && y1 > yc) {
                    xs.push(x1 + (yc - y1) * (x2 - x1) / (y2 - y1));
                }
            }
            xs.sort_by(|a, b| a.partial_cmp(b).unwrap_or(std::cmp::Ordering::Equal));
            for pair in xs.as_chunks::<2>().0 {
                let x0 = pair[0].floor().max(0.0) as i64;
                let x1 = pair[1].ceil().min(self.w as f64) as i64;
                for x in x0..x1 {
                    self.put_opaque(x, y, c);
                }
            }
        }
    }

    /// Stamp one hard-edged disc (round join/stamp convention).
    fn stamp_disc(&mut self, cx: f64, cy: f64, r: f64, c: Rgb) {
        if !r.is_finite() || r <= 0.0 || r > 512.0 {
            return;
        }
        let ri = r.ceil() as i64;
        let r2 = r * r;
        for dy in -ri..=ri {
            for dx in -ri..=ri {
                let fx = dx as f64;
                let fy = dy as f64;
                if fx * fx + fy * fy > r2 {
                    continue;
                }
                self.put_opaque((cx + fx).floor() as i64, (cy + fy).floor() as i64, c);
            }
        }
    }

    /// Stroke a closed polyline by walking its perimeter at half-pixel steps
    /// and stamping discs (approximates Flutter's round-join center stroke).
    fn stroke_closed(&mut self, pts: &[(f64, f64)], width: f64, c: Rgb) {
        if pts.len() < 2 || !width.is_finite() || width <= 0.0 || width > 64.0 {
            return;
        }
        let r = width / 2.0;
        let n = pts.len();
        for i in 0..n {
            let a = pts[i];
            let b = pts[(i + 1) % n];
            let len = ((b.0 - a.0).powi(2) + (b.1 - a.1).powi(2)).sqrt();
            if !len.is_finite() || len < 1e-9 || len > 10_000.0 {
                continue;
            }
            let steps = (len / 0.5).ceil() as i64;
            for s in 0..=steps {
                let t = (s as f64 * 0.5 / len).min(1.0);
                self.stamp_disc(a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t, r, c);
            }
        }
    }

    fn ellipse_pts(cx: f64, cy: f64, rx: f64, ry: f64, n: usize) -> Vec<(f64, f64)> {
        (0..n)
            .map(|k| {
                let a = k as f64 / n as f64 * TAU;
                (cx + rx * a.cos(), cy + ry * a.sin())
            })
            .collect()
    }
}

// -- balloon painters (balloons.dart parity) --------------------------------

fn paint_balloon(canvas: &mut Canvas, b: &OverlayBalloon) {
    let cx = b.x + b.w / 2.0;
    let cy = b.y + b.h / 2.0;
    let rx = (b.w / 2.0).max(0.5);
    let ry = (b.h / 2.0).max(0.5);
    if b.thought {
        // Garfield-style cloud: core ellipse (rx·1.5 × ry·1.5) + ten lobes,
        // then the shrinking trail bubbles toward the anchor.
        let mut ellipses: Vec<(f64, f64, f64, f64)> =
            vec![(cx, cy, rx * 0.75, ry * 0.75)];
        for i in 0..10 {
            let theta = i as f64 / 10.0 * TAU;
            let lobe_r = rx.min(ry) * if i % 2 == 0 { 0.42 } else { 0.32 };
            ellipses.push((
                cx + theta.cos() * rx * 0.72,
                cy + theta.sin() * ry * 0.72,
                lobe_r,
                lobe_r,
            ));
        }
        for e in &ellipses {
            canvas.fill_ellipse(e.0, e.1, e.2, e.3, b.fill);
        }
        stroke_union(canvas, &ellipses, b.border_width, b.border);
        paint_trail(canvas, b, cx, cy, rx, ry);
    } else {
        // Speech: tapered tail (base tucked under the body) then the body.
        let theta = (b.tail_y - cy).atan2(b.tail_x - cx);
        let half_base = (b.tail_width / 2.0).clamp(4.0, 240.0);
        let delta = half_base / (24.0f64).max((rx + ry) / 2.0);
        let edge = |a: f64| (cx + rx * a.cos(), cy + ry * a.sin());
        let e1 = edge(theta - delta);
        let e2 = edge(theta + delta);
        let anchor = (b.tail_x, b.tail_y);
        canvas.fill_polygon(&[e1, anchor, e2], b.fill);
        canvas.stroke_closed(&[e1, anchor, e2], b.border_width, b.border);
        canvas.fill_ellipse(cx, cy, rx, ry, b.fill);
        canvas.stroke_closed(
            &Canvas::ellipse_pts(cx, cy, rx, ry, 96),
            b.border_width,
            b.border,
        );
    }
}

/// Trail bubbles between the cloud edge and the anchor (`_paintThought`).
fn paint_trail(canvas: &mut Canvas, b: &OverlayBalloon, cx: f64, cy: f64, rx: f64, ry: f64) {
    let adx = b.tail_x - cx;
    let ady = b.tail_y - cy;
    let dist = (adx * adx + ady * ady).sqrt();
    if dist <= 1.0 {
        return;
    }
    let theta = ady.atan2(adx);
    let edge_x = cx + theta.cos() * rx * 0.95;
    let edge_y = cy + theta.sin() * ry * 0.95;
    let min_dim = rx.min(ry) * 2.0; // min(b.w, b.h)
    let n = b.trail_count.clamp(1, 8);
    for i in 0..n {
        let frac = if n == 1 {
            0.6
        } else {
            0.35 + 0.55 * (i as f64 / (n - 1) as f64)
        };
        let px = edge_x + (b.tail_x - edge_x) * frac;
        let py = edge_y + (b.tail_y - edge_y) * frac;
        let r = min_dim * (0.11 - 0.02 * i as f64).max(0.035);
        canvas.fill_ellipse(px, py, r, r, b.fill);
        canvas.stroke_closed(
            &Canvas::ellipse_pts(px, py, r, r, 32),
            b.border_width,
            b.border,
        );
    }
}

/// True union outline of the cloud ellipses: rasterize the union mask,
/// dilate by the border half-width, paint the ring (dilated − mask).
fn stroke_union(canvas: &mut Canvas, ellipses: &[(f64, f64, f64, f64)], width: f64, c: Rgb) {
    if !width.is_finite() || width <= 0.0 || width > 64.0 {
        return;
    }
    let mut x0 = f64::MAX;
    let mut y0 = f64::MAX;
    let mut x1 = f64::MIN;
    let mut y1 = f64::MIN;
    for e in ellipses {
        x0 = x0.min(e.0 - e.2);
        y0 = y0.min(e.1 - e.3);
        x1 = x1.max(e.0 + e.2);
        y1 = y1.max(e.1 + e.3);
    }
    let bx0 = (x0.floor().max(0.0)) as usize;
    let by0 = (y0.floor().max(0.0)) as usize;
    let bx1 = (x1.ceil().min(canvas.w as f64 - 0.5)) as usize;
    let by1 = (y1.ceil().min(canvas.h as f64 - 0.5)) as usize;
    if bx1 < bx0 || by1 < by0 {
        return;
    }
    let bw = bx1 - bx0 + 1;
    let bh = by1 - by0 + 1;
    let mut mask = vec![0u8; bw * bh];
    for e in ellipses {
        let ry = e.3;
        let ry0 = ((e.1 - ry).floor().max(0.0)) as i64;
        let ry1 = ((e.1 + ry).ceil().min(canvas.h as f64)) as i64;
        for y in ry0..ry1 {
            let dy = (y as f64 + 0.5 - e.1) / ry;
            if dy.abs() >= 1.0 {
                continue;
            }
            let dx = e.2 * (1.0 - dy * dy).sqrt();
            let rx0 = ((e.0 - dx).floor().max(bx0 as f64)) as i64;
            let rx1 = ((e.0 + dx).ceil().min(bx1 as f64)) as i64;
            for x in rx0..=rx1 {
                if x >= bx0 as i64 && x <= bx1 as i64 {
                    mask[(y - by0 as i64) as usize * bw + (x - bx0 as i64) as usize] = 1;
                }
            }
        }
    }
    // Separable dilation by the border half-width.
    let r = (width / 2.0).ceil().max(1.0) as usize;
    let mut tmp = vec![0u8; bw * bh];
    for y in 0..bh {
        for x in 0..bw {
            let mut m = 0u8;
            for k in x.saturating_sub(r)..=(x + r).min(bw - 1) {
                m = m.max(mask[y * bw + k]);
            }
            tmp[y * bw + x] = m;
        }
    }
    let mut dil = vec![0u8; bw * bh];
    for y in 0..bh {
        for x in 0..bw {
            let mut m = 0u8;
            for k in y.saturating_sub(r)..=(y + r).min(bh - 1) {
                m = m.max(tmp[k * bw + x]);
            }
            dil[y * bw + x] = m;
        }
    }
    for y in 0..bh {
        for x in 0..bw {
            let i = y * bw + x;
            if dil[i] == 1 && mask[i] == 0 {
                canvas.put_opaque((bx0 + x) as i64, (by0 + y) as i64, c);
            }
        }
    }
}

// -- text field painter (text_fields.dart parity) ----------------------------

fn paint_text(canvas: &mut Canvas, t: &OverlayText) {
    if t.border_width > 0.0 {
        canvas.stroke_closed(
            &[
                (t.x, t.y),
                (t.x + t.w, t.y),
                (t.x + t.w, t.y + t.h),
                (t.x, t.y + t.h),
            ],
            t.border_width,
            t.border_color,
        );
    }
    if t.content.is_empty() {
        return;
    }
    let (bytes, style) = bundled_font_for(&t.font_family);
    let Ok(font) = FontRef::try_from_slice(bytes) else {
        return; // defensive: never panic on an export path
    };
    let size = t.font_size.max(1.0);
    let scale = PxScale::from(size as f32);
    let sfont = font.as_scaled(scale);
    let synthetic_bold = t.bold && style != "Bold";
    let align_w = (t.w - 8.0 - t.inset * 2.0).max(8.0);
    // wrap_text over the same measure closure the app's wrap FFI uses —
    // identical line breaks.
    let lines = wrap_text(
        &t.content,
        align_w,
        &|s| measure_text(&t.font_family, size, t.bold, s),
        None,
    );
    let line_h = size * 1.15; // TextStyle(height: 1.15)
    let total_h = lines.len() as f64 * line_h;
    let center_off = ((t.h - t.inset * 2.0 - total_h) / 2.0)
        .clamp(t.inset, (t.h - t.inset - 2.0).max(t.inset));
    let ty = t.y + t.inset + center_off;
    let left = t.x + 4.0 + t.inset;
    let ascent = sfont.ascent() as f64;
    let descent = sfont.descent() as f64;
    for (i, line) in lines.iter().enumerate() {
        if line.is_empty() {
            continue;
        }
        let line_w = measure_text(&t.font_family, size, t.bold, line);
        // TextPainter default textWidthBasis.parent: center/right align
        // within the full layout width.
        let mut pen = match t.align {
            Align::Left => left,
            Align::Center => left + (align_w - line_w) / 2.0,
            Align::Right => left + align_w - line_w,
        };
        // Approximate Flutter's baseline placement: the font's natural box
        // centered inside the 1.15 line box (±1-2px vs the engine).
        let baseline = ty + i as f64 * line_h + (line_h - (ascent - descent)) / 2.0 + ascent;
        for ch in line.chars() {
            let gid = font.glyph_id(ch);
            if let Some(og) =
                font.outline_glyph(Glyph {
                    id: gid,
                    scale,
                    position: point(pen as f32, baseline as f32),
                })
            {
                let b = og.px_bounds();
                let ox = b.min.x.floor() as i64;
                let oy = b.min.y.floor() as i64;
                let bw = (b.max.x.ceil() as i64) - ox + 1;
                let bh = (b.max.y.ceil() as i64) - oy + 1;
                og.draw(|gx, gy, cov| {
                    if (gx as i64) < bw && (gy as i64) < bh {
                        canvas.put_covered(ox + gx as i64, oy + gy as i64, t.color, cov);
                    }
                });
            }
            pen += sfont.h_advance(gid) as f64 + if synthetic_bold { size * 0.04 } else { 0.0 };
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rgb(r: u8, g: u8, b: u8) -> Rgb {
        Rgb { r, g, b }
    }

    fn balloon(on_top: bool) -> OverlayObject {
        OverlayObject::Balloon(OverlayBalloon {
            x: 400.0,
            y: 300.0,
            w: 400.0,
            h: 240.0,
            thought: false,
            tail_x: 500.0,
            tail_y: 700.0,
            tail_width: 44.0,
            trail_count: 3,
            fill: rgb(255, 0, 0),
            border: rgb(0, 160, 0),
            border_width: 6.0,
            on_top,
        })
    }

    fn pixel(rgba: &[u8], w: u32, x: u32, y: u32) -> (u8, u8, u8, u8) {
        let p = ((y * w + x) as usize) * 4;
        (rgba[p], rgba[p + 1], rgba[p + 2], rgba[p + 3])
    }

    #[test]
    fn speech_balloon_paints_fill_tail_and_border() {
        let (under, over) = render_overlays(&[balloon(true)], 1000, 900);
        assert!(under.iter().all(|&a| a == 0), "on_top routes over");
        // Body center is the fill color.
        assert_eq!(pixel(&over, 1000, 600, 420), (255, 0, 0, 255));
        // The tail reaches its anchor (500, 700) — ink along that direction.
        assert_eq!(pixel(&over, 1000, 520, 620).3, 255, "tail fill");
        // Border ring: sample the ellipse edge near the top (600, 300±3).
        let top_edge = (300..312)
            .map(|y| pixel(&over, 1000, 600, y))
            .filter(|p| p.3 > 0 && p.1 > 100 && p.0 < 100)
            .count();
        assert!(top_edge >= 2, "green border ring at the ellipse top");
    }

    #[test]
    fn on_top_false_routes_under() {
        let (under, over) = render_overlays(&[balloon(false)], 1000, 900);
        assert!(over.iter().all(|&a| a == 0), "under object leaves over empty");
        assert!(under.iter().any(|&a| a != 0), "under carries the balloon");
    }

    #[test]
    fn thought_cloud_and_trail_render() {
        let mut b = balloon(true);
        if let OverlayObject::Balloon(ob) = &mut b {
            ob.thought = true;
        }
        let (_, over) = render_overlays(&[b], 1000, 900);
        assert_eq!(pixel(&over, 1000, 600, 420), (255, 0, 0, 255), "cloud core");
        // Trail bubbles sit between the cloud edge and the anchor.
        let trail_ink = (550..700)
            .map(|y| pixel(&over, 1000, 540, y).3)
            .filter(|a| *a > 0)
            .count();
        assert!(trail_ink > 0, "trail bubbles toward the anchor");
    }

    #[test]
    fn text_renders_glyphs_and_centering_shifts_ink() {
        let mk = |align| {
            OverlayObject::Text(OverlayText {
                x: 100.0,
                y: 100.0,
                w: 400.0,
                h: 80.0,
                content: "Hi there".to_string(),
                font_family: "Comic Neue".to_string(),
                font_size: 32.0,
                align,
                color: rgb(16, 16, 20),
                bold: false,
                border_color: rgb(16, 16, 20),
                border_width: 0.0,
                inset: 0.0,
                on_top: true,
            })
        };
        let (_, left) = render_overlays(&[mk(Align::Left)], 600, 300);
        let (_, center) = render_overlays(&[mk(Align::Center)], 600, 300);
        let first_ink = |buf: &Vec<u8>| {
            (0..600u32)
                .find(|&x| (100..180u32).any(|y| pixel(buf, 600, x, y).3 > 0))
                .unwrap_or(u32::MAX)
        };
        let (li, ci) = (first_ink(&left), first_ink(&center));
        assert!(li != u32::MAX && ci != u32::MAX, "glyphs rasterized");
        assert!(
            ci > li + 40,
            "center alignment shifts ink right (left={li}, center={ci})"
        );
    }

    #[test]
    fn blend_overlay_composites_src_over() {
        // Half-covered red over white base → blended red.
        let mut base = vec![255u8; 4 * 4];
        let overlay = {
            let mut o = vec![0u8; 4 * 4];
            o[0] = 255;
            o[1] = 0;
            o[2] = 0;
            o[3] = 128;
            o
        };
        blend_overlay(&mut base, 2, 2, &overlay, 2, 2, 0, 0);
        // 128/255-alpha red over opaque white: oa = 1, so g=b=255·(1−128/255)
        // = 127.0 → 127 (r stays 255).
        assert_eq!(&base[0..4], &[255, 127, 127, 255][..]);
        // Offset placement lands outside a 2×2 canvas → no panic, no write.
        blend_overlay(&mut base, 2, 2, &overlay, 2, 2, 5, 5);
        assert_eq!(&base[0..4], &[255, 127, 127, 255][..]);
    }
}