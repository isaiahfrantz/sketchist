//! Balloon/tail geometry + lettering wrap/fit — port of `objects/geometry.ts`.
use super::types::{BalloonObject, BalloonShape, BalloonTail, TailStyle};
use crate::cells::types::Pt;

pub const BALLOON_SEGMENTS: usize = 48;

/// Balloon outline as a closed polygon (page space, rotation applied).
pub fn balloon_polygon(b: &BalloonObject) -> Vec<Pt> {
    let cx = b.x + b.w / 2.0;
    let cy = b.y + b.h / 2.0;
    let rx = b.w / 2.0;
    let ry = b.h / 2.0;
    let cos = b.rotation.cos();
    let sin = b.rotation.sin();
    let rot = |px: f64, py: f64| -> Pt {
        Pt {
            x: cx + (px - cx) * cos - (py - cy) * sin,
            y: cy + (px - cx) * sin + (py - cy) * cos,
        }
    };
    let mut out: Vec<Pt> = Vec::new();
    if b.shape == BalloonShape::Ellipse {
        for i in 0..BALLOON_SEGMENTS {
            let t = (i as f64 / BALLOON_SEGMENTS as f64) * std::f64::consts::TAU;
            out.push(rot(cx + t.cos() * rx, cy + t.sin() * ry));
        }
    } else {
        for (px, py) in [
            (b.x, b.y),
            (b.x + b.w, b.y),
            (b.x + b.w, b.y + b.h),
            (b.x, b.y + b.h),
        ] {
            out.push(rot(px, py));
        }
    }
    out
}

pub fn point_in_balloon(p: Pt, b: &BalloonObject) -> bool {
    let cx = b.x + b.w / 2.0;
    let cy = b.y + b.h / 2.0;
    let cos = (-b.rotation).cos();
    let sin = (-b.rotation).sin();
    let dx = p.x - cx;
    let dy = p.y - cy;
    let lx = dx * cos - dy * sin + cx;
    let ly = dx * sin + dy * cos + cy;
    if b.shape == BalloonShape::Ellipse {
        let rx = b.w / 2.0;
        let ry = b.h / 2.0;
        ((lx - cx) / rx).powi(2) + ((ly - cy) / ry).powi(2) <= 1.0
    } else {
        (b.x..=b.x + b.w).contains(&lx) && (b.y..=b.y + b.h).contains(&ly)
    }
}

/// Tail geometry: polyline(s) from the balloon edge to the anchor.
/// Deterministic; curvature bends the sides; styles: pointed (sharp tip),
/// rounded (quadratic-sampled soft tip), thought (triangle + puff circles),
/// shout (zigzag spike train).
pub fn tail_polylines(b: &BalloonObject, tail: &BalloonTail) -> Vec<Vec<Pt>> {
    let cx = b.x + b.w / 2.0;
    let cy = b.y + b.h / 2.0;
    let a = tail.anchor;
    // direction center -> anchor in the balloon's unrotated frame
    let cos = (-b.rotation).cos();
    let sin = (-b.rotation).sin();
    let dx = a.x - cx;
    let dy = a.y - cy;
    let lx = dx * cos - dy * sin + cx;
    let ly = dx * sin + dy * cos + cy;
    let ang = (ly - cy).atan2(lx - cx);
    let rx = b.w / 2.0;
    let ry = b.h / 2.0;
    // base points on the edge around `ang`
    let spread = (0.5f64).min((tail.width / 2.0) / rx.hypot(ry).max(20.0));
    let edge = |t: f64| -> Pt {
        let ca = (ang + t).cos();
        let sa = (ang + t).sin();
        let (px, py) = if b.shape == BalloonShape::Ellipse {
            (cx + ca * rx, cy + sa * ry)
        } else {
            let rr = rx / ca.abs().max(0.2);
            let rg = ry / sa.abs().max(0.2);
            (cx + ca * rr.min(rg), cy + sa * rr.min(rg))
        };
        // rotate back to page space
        let c2 = b.rotation.cos();
        let s2 = b.rotation.sin();
        let ox = px - cx;
        let oy = py - cy;
        Pt { x: cx + ox * c2 - oy * s2, y: cy + ox * s2 + oy * c2 }
    };
    let p1 = edge(-spread);
    let p2 = edge(spread);
    let bend = tail.curvature * (60.0f64).min((a.x - cx).hypot(a.y - cy) * 0.35);
    // perpendicular offset for the bend
    let mx = a.x - cx;
    let my = a.y - cy;
    let ml = mx.hypot(my).max(1.0);
    let nx = -my / ml;
    let ny = mx / ml;
    let ctrl = Pt {
        x: (p1.x + p2.x) / 2.0 + nx * bend,
        y: (p1.y + p2.y) / 2.0 + ny * bend,
    };

    if tail.style == TailStyle::Pointed {
        return vec![vec![p1, ctrl, a, p2, p1]];
    }
    if tail.style == TailStyle::Rounded {
        // BUG-10: walk p1 -> ctrl1 -> a -> ctrl2 -> p2 monotonically (the old
        // second loop ran backwards, emitting a bowtie), with a per-side
        // control point so the tail keeps thickness near the tip.
        let mut pts = vec![p1];
        let n = 12;
        let quad = |from: Pt, c: Pt, to: Pt, t: f64| -> Pt {
            let q1 = Pt { x: from.x + (c.x - from.x) * t, y: from.y + (c.y - from.y) * t };
            let q2 = Pt { x: c.x + (to.x - c.x) * t, y: c.y + (to.y - c.y) * t };
            Pt { x: q1.x + (q2.x - q1.x) * t, y: q1.y + (q2.y - q1.y) * t }
        };
        let ctrl1 = Pt { x: (p1.x + a.x) / 2.0 + nx * bend, y: (p1.y + a.y) / 2.0 + ny * bend };
        let ctrl2 = Pt { x: (a.x + p2.x) / 2.0 + nx * bend, y: (a.y + p2.y) / 2.0 + ny * bend };
        for i in 1..n {
            pts.push(quad(p1, ctrl1, a, i as f64 / n as f64));
        }
        pts.push(a);
        for i in 1..n {
            pts.push(quad(a, ctrl2, p2, i as f64 / n as f64));
        }
        pts.push(p2);
        pts.push(p1);
        return vec![pts];
    }
    if tail.style == TailStyle::Thought {
        // straight-ish triangle + two puff circles between balloon and anchor
        let tri = vec![p1, a, p2, p1];
        let mut out = vec![tri];
        for (t, r) in [(0.45, 7.0), (0.72, 11.0)] {
            let px = p1.x + (a.x - p1.x) * t;
            let py = p1.y + (a.y - p1.y) * t;
            let mut circle: Vec<Pt> = (0..20)
                .map(|i| {
                    let th = (i as f64 / 20.0) * std::f64::consts::TAU;
                    Pt { x: px + th.cos() * r, y: py + th.sin() * r }
                })
                .collect();
            circle.push(circle[0]);
            out.push(circle);
        }
        return out;
    }
    // shout: zigzag spike train from p1 to a to p2
    let zig = |from: Pt, to: Pt, spikes: usize, amp: f64| -> Vec<Pt> {
        let mut pts: Vec<Pt> = Vec::with_capacity(spikes + 1);
        let vx = to.x - from.x;
        let vy = to.y - from.y;
        let l = vx.hypot(vy).max(1.0);
        let px = -vy / l;
        let py = vx / l;
        for i in 0..=spikes {
            let t = i as f64 / spikes as f64;
            let side = if i % 2 == 0 { 1.0 } else { -1.0 };
            let off = if i == 0 || i == spikes { 0.0 } else { side * amp };
            pts.push(Pt {
                x: from.x + vx * t + px * off,
                y: from.y + vy * t + py * off,
            });
        }
        pts
    };
    // BUG-10: zig already walks a -> p2; reversing it jumped p2 -> a -> p2.
    let mut line = zig(p1, a, 6, 9.0);
    line.extend(zig(a, p2, 6, 9.0).into_iter().skip(1));
    line.push(p1);
    vec![line]
}

/// Word-wrap `content` to maxWidth using an injected measure function (the
/// app supplies canvas measureText; tests supply a stub). Honors display
/// transformation (all-caps etc.) via `transform`. Returns lines.
pub fn wrap_text(
    content: &str,
    max_width: f64,
    measure: &dyn Fn(&str) -> f64,
    transform: Option<&dyn Fn(&str) -> String>,
) -> Vec<String> {
    let mut lines: Vec<String> = Vec::new();
    for para in content.split('\n') {
        let words: Vec<&str> = para.split_whitespace().collect();
        if words.is_empty() {
            lines.push(String::new());
            continue;
        }
        let mut cur = String::new();
        for w0 in words {
            let w = match transform {
                Some(t) => t(w0),
                None => w0.to_string(),
            };
            let cand = if cur.is_empty() { w.clone() } else { format!("{cur} {w}") };
            if !cur.is_empty() && measure(&cand) > max_width {
                lines.push(std::mem::take(&mut cur));
                cur = w;
            } else {
                cur = cand;
            }
        }
        if !cur.is_empty() {
            lines.push(cur);
        }
    }
    if lines.is_empty() {
        lines.push(String::new());
    }
    lines
}

/// Auto-fit: shrink fontSize until every wrapped line fits `max_width` and
/// the block height fits `max_height` (or until min_size). Returns the size.
pub fn fit_font_size(
    style: &super::types::LetteringStyle,
    max_width: f64,
    max_height: f64,
    measure: &dyn Fn(&str, f64) -> f64,
    transform: Option<&dyn Fn(&str) -> String>,
    min_size: f64,
) -> f64 {
    let min_size = if min_size.is_finite() {
        min_size.clamp(1.0, 512.0)
    } else {
        8.0
    };
    if !max_width.is_finite()
        || !max_height.is_finite()
        || max_width <= 0.0
        || max_height <= 0.0
    {
        return min_size;
    }
    let mut size = if style.font_size.is_finite() {
        style.font_size.clamp(min_size, 512.0)
    } else {
        min_size
    };
    while size > min_size {
        let line_height = size * 1.15;
        let lines = wrap_text(&style.content, max_width, &|w| measure(w, size), transform);
        let height_ok = (lines.len() as f64) * line_height <= max_height;
        // BUG-10: a single long word overflows horizontally — shrink until
        // every line (not just the block height) fits the width
        let width_ok = lines.iter().all(|l| measure(l, size) <= max_width);
        if height_ok && width_ok {
            return size;
        }
        size -= 1.0;
    }
    min_size
}