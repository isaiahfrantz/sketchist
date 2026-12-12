//! sketchist-ffi — the ONLY crate Dart sees (ARCHITECTURE_PLAN.md §3/§4).
//!
//! M1c ships the Stylus-Lab probe surface over `sketchist-core::input`: stream
//! smoothing plus running lab stats (sample Hz, gap p50/p95). Later milestones
//! add raster/document/storage APIs; the hot stroke path stays synchronous
//! with batched samples, IO stays async.
mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge. This line may not be accurate, and you can change it according to your needs. */
pub mod cells;
pub mod export;
pub mod lettering;
pub mod library;
pub mod providers;
pub mod stamps;
pub mod surface;
pub mod selection;
pub mod stroke;

use std::sync::{Mutex, OnceLock};

use sketchist_core::input::{
    stabilize_samples, PointerType, Quantile, RateCounter, StylusSample,
};

/// One 2D point (frb-safe DTO; tuples are not a stable FFI type yet).
#[flutter_rust_bridge::frb]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Point {
    pub x: f64,
    pub y: f64,
}

/// Running lab readout (port of the stylus-lab stats row).
#[flutter_rust_bridge::frb]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct LabStats {
    pub hz: f64,
    pub p50: f64,
    pub p95: f64,
    pub count: u64,
}

/// Streamline-smooth a point stream (port of `stabilizeSamples`).
#[flutter_rust_bridge::frb]
pub fn smooth_points(points: Vec<Point>, amount: f64) -> Vec<Point> {
    let mut samples: Vec<StylusSample> = points
        .iter()
        .enumerate()
        .map(|(i, p)| StylusSample {
            x: p.x,
            y: p.y,
            t: i as f64,
            pressure: 0.5,
            tilt_x: 0.0,
            tilt_y: 0.0,
            altitude_angle: None,
            azimuth_angle: None,
            twist: None,
            pointer_type: PointerType::Pen,
            buttons: 0,
            is_primary: true,
        })
        .collect();
    stabilize_samples(&mut samples, amount);
    samples.iter().map(|s| Point { x: s.x, y: s.y }).collect()
}

struct Lab {
    rate: RateCounter,
    gaps: Quantile,
}

fn lab() -> &'static Mutex<Lab> {
    static LAB: OnceLock<Mutex<Lab>> = OnceLock::new();
    LAB.get_or_init(|| {
        Mutex::new(Lab {
            rate: RateCounter::new(),
            gaps: Quantile::new(),
        })
    })
}

fn lock_lab() -> std::sync::MutexGuard<'static, Lab> {
    lab().lock().unwrap_or_else(|e| e.into_inner())
}

/// Record one raw sample arrival (`now_ms` on the event timeOrigin; `gap_ms`
/// is the interval since the previous raw sample, if any). Returns the
/// running readout.
#[flutter_rust_bridge::frb]
pub fn lab_tick(now_ms: f64, gap_ms: Option<f64>) -> LabStats {
    let mut l = lock_lab();
    l.rate.tick(now_ms);
    if let Some(g) = gap_ms {
        l.gaps.push(g);
    }
    LabStats {
        hz: l.rate.rate(now_ms, 1000.0),
        p50: l.gaps.at(0.5).unwrap_or(0.0),
        p95: l.gaps.at(0.95).unwrap_or(0.0),
        count: l.gaps.count() as u64,
    }
}

/// Clear the lab session (route change / new book).
#[flutter_rust_bridge::frb]
pub fn lab_reset() {
    let mut l = lock_lab();
    l.rate = RateCounter::new();
    l.gaps = Quantile::new();
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn smooth_points_passthrough_and_smoothing() {
        let pts = vec![Point { x: 0.0, y: 0.0 }, Point { x: 20.0, y: 0.0 }];
        let pass = smooth_points(pts.clone(), 0.0);
        assert_eq!(pass, pts);
        let sm = smooth_points(pts, 0.5);
        assert!(sm[1].x > 0.0 && sm[1].x < 20.0);
        assert_eq!(sm[1].y, 0.0);
    }

    #[test]
    fn lab_tick_accumulates_hz_and_quantiles() {
        lab_reset();
        let a = lab_tick(0.0, None);
        assert_eq!(a.count, 0);
        let b = lab_tick(10.0, Some(10.0));
        assert_eq!(b.count, 1);
        assert_eq!(b.p50, 10.0);
        assert_eq!(b.hz, 2.0); // two ticks in the 1s window ending at 10ms
        let c = lab_tick(20.0, Some(10.0));
        assert_eq!(c.count, 2);
        assert_eq!(c.p50, 10.0);
        assert_eq!(c.p95, 10.0);
        lab_reset();
        assert_eq!(lab_tick(30.0, None).count, 0);
    }
}