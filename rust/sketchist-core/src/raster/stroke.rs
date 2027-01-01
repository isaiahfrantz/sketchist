//! Stroke interpolation + renderer dispatch — Rust port of
//! `packages/engine/src/raster/stroke.ts`. Distance-based spacing along
//! segments; pressure/velocity mapped per tool; spacing debt carries across
//! events so dab rhythm is identical regardless of event batching.
use super::dab::{
    flood_fill, ribbon_dab, smudge_dab, spray_dab, stamp_dab, stamp_image_dab, Rgba, StampMask,
};
use crate::input::StylusSample;
use super::tool::{DabRenderer, ToolSpec};
use super::TileGrid;

/// Interpolated dab along a stroke, carrying dynamics at its position.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Dab {
    pub x: f64,
    pub y: f64,
    pub radius: f64,
    pub opacity: f64,
    pub angle: Option<f64>,
}

fn velocity_of(prev: Option<&StylusSample>, s: &StylusSample) -> f64 {
    match prev {
        Some(p) if s.t > p.t => {
            ((s.x - p.x).powi(2) + (s.y - p.y).powi(2)).sqrt() / (s.t - p.t)
        }
        _ => 0.0,
    }
}

/// Segment interpolation shared by full-stroke and incremental modes.
#[derive(Default)]
pub struct DabWalk {
    last: Option<StylusSample>,
    carry: f64,
}

impl DabWalk {
    /// Emit dabs covered by advancing from the last sample to `s`.
    pub fn segment(&mut self, s: &StylusSample, out: &mut Vec<Dab>, spec: &ToolSpec) {
        let spacing = spec.spacing_for();
        let angle = match self.last {
            Some(p) => (s.y - p.y).atan2(s.x - p.x),
            None => 0.0,
        };
        let prev = self.last;
        let Some(prev) = prev else {
            if s.x.is_finite() && s.y.is_finite() {
                self.last = Some(*s);
            }
            return;
        };
        if !s.x.is_finite() || !s.y.is_finite() || !spacing.is_finite() || spacing <= 0.0 {
            return;
        }
        let vel = velocity_of(Some(&prev), s);
        let seg_len = ((s.x - prev.x).powi(2) + (s.y - prev.y).powi(2)).sqrt();
        if seg_len.is_finite() && seg_len > 0.0 && seg_len <= 65_536.0 {
            const MAX_DABS_PER_SEG: usize = 16_384;
            let mut dist = self.carry;
            let mut t = 0.0;
            let mut count = 0usize;
            while dist + spacing <= seg_len && count < MAX_DABS_PER_SEG {
                t += spacing / seg_len;
                let f = t.min(1.0);
                out.push(Dab {
                    x: prev.x + (s.x - prev.x) * f,
                    y: prev.y + (s.y - prev.y) * f,
                    radius: spec.base_size * spec.size_for(
                        prev.pressure + (s.pressure - prev.pressure) * f,
                        vel,
                    ),
                    opacity: spec.opacity_for(prev.pressure + (s.pressure - prev.pressure) * f),
                    angle: Some(angle),
                });
                dist += spacing;
                count += 1;
            }
            self.carry = dist - seg_len;
        }
        self.last = Some(*s);
    }
}

/// Pure function: samples (already stabilized, page coords, t in ms) -> dabs.
/// `final` adds the closing tip dab so strokes aren't clipped at the last
/// spacing boundary. Dab 0 carries NO angle (BUG-19.5 parity: live vs redo).
pub fn samples_to_dabs(spec: &ToolSpec, samples: &[StylusSample], final_tip: bool) -> Vec<Dab> {
    let mut dabs: Vec<Dab> = Vec::new();
    if samples.is_empty() {
        return dabs;
    }
    dabs.push(Dab {
        x: samples[0].x,
        y: samples[0].y,
        radius: spec.base_size * spec.size_for(samples[0].pressure, 0.0),
        opacity: spec.opacity_for(samples[0].pressure),
        angle: None,
    });
    let mut walk = DabWalk::default();
    for s in samples {
        walk.segment(s, &mut dabs, spec);
    }
    if final_tip {
        let s = samples[samples.len() - 1];
        let prev = samples.get(samples.len() - 2);
        let last_angle = match prev {
            Some(p) => (s.y - p.y).atan2(s.x - p.x),
            None => 0.0,
        };
        let vel = velocity_of(prev, &s);
        dabs.push(Dab {
            x: s.x,
            y: s.y,
            radius: spec.base_size * spec.size_for(s.pressure, vel),
            opacity: spec.opacity_for(s.pressure),
            angle: Some(last_angle),
        });
    }
    dabs
}

/// Live drawing: push raw (stabilized) samples as they arrive; get back the
/// dabs newly covered.
pub struct IncrementalDabber {
    walk: DabWalk,
    spec: ToolSpec,
}

impl IncrementalDabber {
    pub fn new(spec: ToolSpec) -> Self {
        Self { walk: DabWalk::default(), spec }
    }

    pub fn push(&mut self, s: StylusSample) -> Vec<Dab> {
        let mut out: Vec<Dab> = Vec::new();
        if self.walk.last.is_none() {
            out.push(Dab {
                x: s.x,
                y: s.y,
                radius: self.spec.base_size * self.spec.size_for(s.pressure, 0.0),
                opacity: self.spec.opacity_for(s.pressure),
                angle: None,
            });
        }
        self.walk.segment(&s, &mut out, &self.spec);
        out
    }
}

/// Renderer dispatch shared by live drawing and full-stroke rendering.
#[allow(clippy::too_many_arguments)]
pub fn stamp_dab_for(
    grid: &mut TileGrid,
    spec: &ToolSpec,
    d: &Dab,
    color: Rgba,
    eraser: bool,
    jitter: f64,
    seed: i32,
    stamp_mask: Option<&StampMask>,
) {
    match spec.renderer {
        DabRenderer::Spray => {
            let (flow, density) = spec.spray.unwrap_or((0.3, 24));
            spray_dab(
                grid, d.x, d.y, d.radius, color, d.opacity, seed, flow, density, eraser,
            );
        }
        DabRenderer::Ribbon => {
            let ratio = spec.ribbon.unwrap_or(2.5);
            ribbon_dab(
                grid,
                d.x,
                d.y,
                d.radius,
                d.angle.unwrap_or(0.0),
                color,
                d.opacity,
                ratio,
                eraser,
            );
        }
        DabRenderer::Stamp => match stamp_mask {
            Some(m) => stamp_image_dab(grid, d.x, d.y, d.radius, m, d.opacity, eraser),
            None => stamp_dab(grid, d.x, d.y, d.radius, color, d.opacity, eraser, 0.0, 0),
        },
        DabRenderer::Smudge => {
            // push pixels from behind the dab along the stroke direction
            let a = d.angle.unwrap_or(0.0);
            smudge_dab(
                grid,
                d.x - a.cos() * d.radius * 1.2,
                d.y - a.sin() * d.radius * 1.2,
                d.x,
                d.y,
                d.radius,
                d.opacity * 0.9,
            );
        }
        _ => {
            stamp_dab(grid, d.x, d.y, d.radius, color, d.opacity, eraser, jitter, seed);
        }
    }
}

/// Render stroke dabs into the grid WITHOUT draining the dirty set.
/// `final=false` reproduces exactly what the live path drew (no closing tip).
pub fn render_stroke_dabs(
    grid: &mut TileGrid,
    spec: &ToolSpec,
    samples: &[StylusSample],
    stamp_mask: Option<&StampMask>,
    final_tip: bool,
) -> usize {
    let dabs = samples_to_dabs(spec, samples, final_tip);
    let color = Rgba { r: spec.color.0, g: spec.color.1, b: spec.color.2, a: 1.0 };
    let jitter = spec.texture_jitter;
    let eraser = matches!(spec.renderer, DabRenderer::Eraser);
    let seed = (spec.id.len() * 7919) as i32;
    for d in &dabs {
        stamp_dab_for(grid, spec, d, color, eraser, jitter, seed, stamp_mask);
    }
    dabs.len()
}

/// Apply a completed sample list to the grid (paint/eraser strokes); drains
/// the dirty set. Fill tools run a single-point flood fill.
pub fn render_stroke(
    grid: &mut TileGrid,
    spec: &ToolSpec,
    samples: &[StylusSample],
    region: Option<&dyn Fn(f64, f64) -> bool>,
) -> (usize, Vec<String>) {
    if matches!(spec.renderer, DabRenderer::Fill) {
        let n = fill_at(grid, spec, samples.first(), region);
        return (n, grid.take_dirty());
    }
    let dab_count = render_stroke_dabs(grid, spec, samples, None, true);
    (dab_count, grid.take_dirty())
}

/// Single-point fill entry (fill tool).
pub fn fill_at(
    grid: &mut TileGrid,
    spec: &ToolSpec,
    at: Option<&StylusSample>,
    region: Option<&dyn Fn(f64, f64) -> bool>,
) -> usize {
    let Some(at) = at else { return 0 };
    if !matches!(spec.renderer, DabRenderer::Fill) {
        return 0;
    }
    let fill = Rgba { r: spec.color.0, g: spec.color.1, b: spec.color.2, a: 1.0 };
    flood_fill(grid, at.x, at.y, fill, spec.fill_tolerance, spec.fill_contiguous, region)
}