//! Tool manifests — Rust port of `packages/engine/src/raster/toolSpec.ts`.
//! Tools are data, not code: the engine has eight dab renderers and the core
//! pack is a table (DESIGN.md §4.2).
use crate::input::{StylusSample, stabilize_samples};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DabRenderer {
    Solid,
    Textured,
    Eraser,
    Fill,
    Spray,
    Ribbon,
    Stamp,
    Smudge,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct DynamicsMapping {
    /// value = min + (max - min) * input
    pub size: (f64, f64),
    pub opacity: (f64, f64),
    /// [px/ms that starts tapering, min multiplier]
    pub velocity_taper: Option<(f64, f64)>,
}

#[derive(Clone, Debug)]
pub struct ToolSpec {
    pub id: &'static str,
    pub name: &'static str,
    pub pack: &'static str,
    pub renderer: DabRenderer,
    /// false for tools that are not stroke-paintable (fill / magic wand):
    /// opening them as a stroke would silently paint black (review BUG-RUST-02.2)
    pub paints: bool,
    pub color: (u8, u8, u8),
    /// px radius at full pressure
    pub base_size: f64,
    /// px between dabs (fraction of diameter when < 1)
    pub spacing: f64,
    /// 0..1 skip-probability of dabs (pencil/pastel grain)
    pub texture_jitter: f64,
    pub dynamics: DynamicsMapping,
    /// 0..0.95 streamline default
    pub smoothing: f64,
    pub fill_tolerance: f64,
    pub fill_contiguous: bool,
    /// (flow, density)
    pub spray: Option<(f64, usize)>,
    /// ribbon aspect ratio
    pub ribbon: Option<f64>,
}

impl ToolSpec {
    /// Pressure + (optional) velocity -> size multiplier.
    pub fn size_for(&self, pressure: f64, velocity_px_ms: f64) -> f64 {
        let (smin, smax) = self.dynamics.size;
        // sentinel (0.5, "no sensor") passes through as mid
        let p = if pressure == 0.5 { 0.5 } else { pressure.clamp(0.0, 1.0) };
        let mut m = smin + (smax - smin) * p;
        if let Some((start, min)) = self.dynamics.velocity_taper {
            if velocity_px_ms > start {
                let over = ((velocity_px_ms - start) / start).min(1.0);
                m = (m * (1.0 - 0.5 * over)).max(min);
            }
        }
        m
    }

    pub fn opacity_for(&self, pressure: f64) -> f64 {
        let (omin, omax) = self.dynamics.opacity;
        omin + (omax - omin) * pressure.clamp(0.0, 1.0)
    }

    /// Spacing in px for a dab sequence.
    pub fn spacing_for(&self) -> f64 {
        let diam = self.base_size * 2.0;
        if self.spacing < 1.0 {
            (diam * self.spacing).max(1.0)
        } else {
            self.spacing
        }
    }

    /// Streamline-smooth a raw sample list in place (stabilizer port).
    pub fn stabilize(&self, samples: &mut [StylusSample]) {
        stabilize_samples(samples, self.smoothing);
    }
}

const fn dynm(smin: f64, smax: f64, omin: f64, omax: f64) -> DynamicsMapping {
    DynamicsMapping {
        size: (smin, smax),
        opacity: (omin, omax),
        velocity_taper: None,
    }
}

/// The shipped core pack (12 tools) — mirrors CORE_PACK in toolSpec.ts.
pub const CORE_PACK: &[ToolSpec] = &[
    ToolSpec {
        id: "core.pen",
        name: "Pen",
        pack: "core",
        renderer: DabRenderer::Solid,
        paints: true,
        color: (16, 16, 20),
        base_size: 7.0,
        spacing: 0.18,
        texture_jitter: 0.0,
        dynamics: DynamicsMapping {
            size: (0.15, 1.0),
            opacity: (0.7, 1.0),
            velocity_taper: Some((6.0, 0.55)),
        },
        smoothing: 0.35,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: None,
    },
    ToolSpec {
        id: "core.pencil",
        name: "Pencil",
        pack: "core",
        renderer: DabRenderer::Textured,
        paints: true,
        color: (60, 58, 55),
        base_size: 4.0,
        spacing: 0.35,
        texture_jitter: 0.45,
        dynamics: dynm(0.3, 1.0, 0.25, 0.75),
        smoothing: 0.25,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: None,
    },
    ToolSpec {
        id: "core.brush",
        name: "Brush",
        pack: "core",
        renderer: DabRenderer::Solid,
        paints: true,
        color: (210, 70, 60),
        base_size: 18.0,
        spacing: 0.12,
        texture_jitter: 0.0,
        dynamics: dynm(0.2, 1.0, 0.08, 0.4),
        smoothing: 0.5,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: None,
    },
    ToolSpec {
        id: "core.eraser",
        name: "Eraser",
        pack: "core",
        renderer: DabRenderer::Eraser,
        paints: true,
        color: (0, 0, 0),
        base_size: 12.0,
        spacing: 0.15,
        texture_jitter: 0.0,
        dynamics: dynm(0.5, 1.0, 0.9, 1.0),
        smoothing: 0.2,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: None,
    },
    ToolSpec {
        id: "core.fill",
        name: "Fill",
        pack: "core",
        renderer: DabRenderer::Fill,
        paints: false,
        color: (120, 180, 230),
        base_size: 0.0,
        spacing: 1.0,
        texture_jitter: 0.0,
        dynamics: dynm(1.0, 1.0, 1.0, 1.0),
        smoothing: 0.0,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: None,
    },
    ToolSpec {
        id: "core.pastel",
        name: "Pastel",
        pack: "core",
        renderer: DabRenderer::Textured,
        paints: true,
        color: (88, 82, 96),
        base_size: 10.0,
        spacing: 0.3,
        texture_jitter: 0.55,
        dynamics: dynm(0.35, 1.0, 0.18, 0.5),
        smoothing: 0.3,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: None,
    },
    ToolSpec {
        id: "core.chalk",
        name: "Chalk",
        pack: "core",
        renderer: DabRenderer::Textured,
        paints: true,
        color: (235, 232, 226),
        base_size: 8.0,
        spacing: 0.28,
        texture_jitter: 0.68,
        dynamics: DynamicsMapping {
            size: (0.4, 1.0),
            opacity: (0.22, 0.6),
            velocity_taper: Some((8.0, 0.6)),
        },
        smoothing: 0.25,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: None,
    },
    ToolSpec {
        id: "core.flatbrush",
        name: "Flat brush",
        pack: "core",
        renderer: DabRenderer::Ribbon,
        paints: true,
        color: (40, 90, 160),
        base_size: 9.0,
        spacing: 0.14,
        texture_jitter: 0.0,
        dynamics: dynm(0.3, 1.0, 0.4, 0.9),
        smoothing: 0.4,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: Some(2.6),
    },
    ToolSpec {
        id: "core.airbrush",
        name: "Airbrush",
        pack: "core",
        renderer: DabRenderer::Spray,
        paints: true,
        color: (200, 60, 90),
        base_size: 16.0,
        spacing: 0.1,
        texture_jitter: 0.0,
        dynamics: dynm(0.4, 1.0, 0.3, 1.0),
        smoothing: 0.45,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: Some((0.3, 26)),
        ribbon: None,
    },
    ToolSpec {
        id: "core.stamp",
        name: "Stamp",
        pack: "core",
        renderer: DabRenderer::Stamp,
        paints: true,
        color: (30, 30, 34),
        base_size: 14.0,
        spacing: 0.9,
        texture_jitter: 0.0,
        dynamics: dynm(0.6, 1.0, 0.7, 1.0),
        smoothing: 0.1,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: None,
    },
    ToolSpec {
        id: "core.smudge",
        name: "Smudge",
        pack: "core",
        renderer: DabRenderer::Smudge,
        paints: true,
        color: (30, 30, 34),
        base_size: 18.0,
        spacing: 0.12,
        texture_jitter: 0.0,
        dynamics: dynm(0.2, 1.0, 0.2, 1.0),
        smoothing: 0.3,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: None,
    },
    ToolSpec {
        id: "core.magic",
        name: "Magic select",
        pack: "core",
        renderer: DabRenderer::Solid,
        paints: false,
        color: (30, 30, 34),
        base_size: 8.0,
        spacing: 1.0,
        texture_jitter: 0.0,
        dynamics: dynm(0.0, 1.0, 0.0, 1.0),
        smoothing: 0.0,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: None,
    },
];