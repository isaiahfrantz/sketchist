//! Live stroke sessions over the raster core (M2b): Dart pushes stabilized-or-
//! raw samples per pointer event; Rust smooths, interpolates dabs and stamps
//! them, returning only the tiles that changed (dirty-tile upload contract,
//! ARCHITECTURE_PLAN.md §4/§5). Sessions are opaque u32 handles.
use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};

use flutter_rust_bridge::frb;

use gpen_core::input::Stabilizer;
use gpen_core::input::StylusSample;
use gpen_core::input::PointerType;
use gpen_core::raster::stroke::IncrementalDabber;
use gpen_core::raster::tool::{CORE_PACK, ToolSpec};
use gpen_core::raster::TileGrid;
use gpen_core::raster::PageSize;

/// One raw pointer sample as delivered by the platform (page coords, ms).
#[frb]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SampleDto {
    pub x: f64,
    pub y: f64,
    pub t: f64,
    pub pressure: f64,
}

/// A tile that changed: origin + straight-alpha RGBA bytes (tile_size^2 * 4).
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct DirtyTile {
    pub tx: u32,
    pub ty: u32,
    pub data: Vec<u8>,
}

struct Session {
    grid: TileGrid,
    spec: ToolSpec,
    dabber: IncrementalDabber,
    /// BUG-RUST-01: smoothing state lives for the whole stroke, not per push.
    stabilizer: Stabilizer,
}

struct Registry {
    next: u32,
    sessions: HashMap<u32, Session>,
}

fn registry() -> &'static Mutex<Registry> {
    static REG: OnceLock<Mutex<Registry>> = OnceLock::new();
    REG.get_or_init(|| {
        Mutex::new(Registry {
            next: 1,
            sessions: HashMap::new(),
        })
    })
}

fn lock() -> std::sync::MutexGuard<'static, Registry> {
    registry().lock().unwrap_or_else(|e| e.into_inner())
}

fn spec_for(tool_id: &str) -> ToolSpec {
    CORE_PACK
        .iter()
        .find(|t| t.id == tool_id)
        .cloned()
        .unwrap_or_else(|| CORE_PACK[0].clone())
}

/// Open a stroke session on a fresh page grid. Returns the session handle.
#[frb]
pub fn stroke_open(tool_id: String, width: u32, height: u32) -> u32 {
    let mut reg = lock();
    let id = reg.next;
    reg.next += 1;
    reg.sessions.insert(
        id,
        Session {
            grid: TileGrid::new(PageSize { width, height }, 256),
            spec: spec_for(&tool_id),
            dabber: IncrementalDabber::new(spec_for(&tool_id)),
            stabilizer: Stabilizer::new(spec_for(&tool_id).smoothing),
        },
    );
    id
}

/// Push one batch of raw samples; returns the tiles that changed.
#[frb]
pub fn stroke_push(session: u32, samples: Vec<SampleDto>) -> Vec<DirtyTile> {
    let mut reg = lock();
    let Some(s) = reg.sessions.get_mut(&session) else {
        return Vec::new();
    };
    let mut pts: Vec<StylusSample> = samples
        .iter()
        .map(|p| StylusSample {
            x: p.x,
            y: p.y,
            t: p.t,
            pressure: p.pressure,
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
    // streamline smoothing lives in Rust (one source of truth with TS); the
    // Stabilizer is per-session so single-sample frames keep smoothing state.
    stabilize_with(&mut s.stabilizer, &mut pts);
    let color = gpen_core::raster::dab::Rgba {
        r: s.spec.color.0,
        g: s.spec.color.1,
        b: s.spec.color.2,
        a: 1.0,
    };
    let eraser = matches!(s.spec.renderer, gpen_core::raster::tool::DabRenderer::Eraser);
    let seed = (s.spec.id.len() * 7919) as i32;
    for p in &pts {
        // live path: stamp exactly the dabs this batch covered (no closing tip)
        let dabs = s.dabber.push(*p);
        for d in &dabs {
            gpen_core::raster::stroke::stamp_dab_for(
                &mut s.grid, &s.spec, d, color, eraser, s.spec.texture_jitter, seed, None,
            );
        }
    }
    drain_dirty(&mut s.grid)
}

/// Stabilize a batch in place with a session-owned Stabilizer.
pub(crate) fn stabilize_with(st: &mut Stabilizer, pts: &mut [StylusSample]) {
    for p in pts.iter_mut() {
        let (x, y) = st.apply(p.x, p.y);
        p.x = x;
        p.y = y;
    }
}

/// Tiles touched since the last drain, with their bytes.
fn drain_dirty(grid: &mut TileGrid) -> Vec<DirtyTile> {
    let keys = grid.take_dirty();
    keys.into_iter()
        .map(|k| {
            let (tx, ty) = TileGrid::tile_index(&k);
            DirtyTile {
                tx: tx as u32,
                ty: ty as u32,
                data: grid.tile_bytes(tx, ty),
            }
        })
        .collect()
}

/// Read one tile's bytes (for full re-upload / debugging).
#[frb]
pub fn stroke_tile(session: u32, tx: u32, ty: u32) -> Vec<u8> {
    let reg = lock();
    match reg.sessions.get(&session) {
        Some(s) => s.grid.tile_bytes(tx as usize, ty as usize),
        None => Vec::new(),
    }
}

/// PNG bytes of one tile (the Dart upload path decodes these to ui.Image).
#[frb]
pub fn stroke_tile_png(session: u32, tx: u32, ty: u32) -> Vec<u8> {
    let reg = lock();
    match reg.sessions.get(&session) {
        Some(s) => gpen_format::encode_tile_png(
            &s.grid.tile_bytes(tx as usize, ty as usize),
            s.grid.tile_size,
        ),
        None => Vec::new(),
    }
}

/// Close a session; returns false if the handle was unknown.
#[frb]
pub fn stroke_close(session: u32) -> bool {
    let mut reg = lock();
    reg.sessions.remove(&session).is_some()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn samples(n: usize) -> Vec<SampleDto> {
        (0..n)
            .map(|i| SampleDto {
                x: 40.0 + i as f64 * 9.0,
                y: 120.0,
                t: i as f64 * 8.0,
                pressure: 0.7,
            })
            .collect()
    }

    #[test]
    fn stroke_session_emits_dirty_tiles_and_closes() {
        let s = stroke_open("core.pen".to_string(), 512, 512);
        let tiles = stroke_push(s, samples(12));
        assert!(!tiles.is_empty(), "a stroke must dirty tiles");
        // every emitted tile carries a full tile of bytes
        for t in &tiles {
            assert_eq!(t.data.len(), 256 * 256 * 4);
        }
        // an empty batch (no motion) dirties nothing new
        let again = stroke_push(s, Vec::new());
        assert!(again.is_empty(), "no motion => no dirty tiles");
        // tile read matches what was emitted
        let tile0 = tiles[0].clone();
        let read = stroke_tile(s, tile0.tx, tile0.ty);
        assert_eq!(read, tile0.data);
        // PNG upload path: magic bytes for a live tile, empty for dead ones
        let png = stroke_tile_png(s, tile0.tx, tile0.ty);
        assert_eq!(&png[0..8], b"\x89PNG\r\n\x1a\n");
        assert!(stroke_close(s));
        assert!(stroke_tile_png(s, 0, 0).is_empty());
        assert!(!stroke_close(s), "closing twice is false");
        assert!(stroke_tile(s, 0, 0).is_empty());
        assert!(stroke_push(s, samples(3)).is_empty());
    }

    #[test]
    fn stroke_frame_budget_under_8ms() {
        // M2 gate: stamping a 60-sample frame (120 Hz => ~8ms budget headroom)
        let s = stroke_open("core.brush".to_string(), 1600, 2200);
        stroke_push(s, samples(4)); // warmup: tile alloc + caches
        let start = std::time::Instant::now();
        for f in 0..8 {
            let batch: Vec<SampleDto> = (0..60)
                .map(|i| SampleDto {
                    x: 100.0 + (f * 60 + i) as f64 * 4.0,
                    y: 300.0 + (i as f64 * 0.7).sin() * 40.0,
                    t: (f * 60 + i) as f64 * 4.0,
                    pressure: 0.6,
                })
                .collect();
            stroke_push(s, batch);
        }
        let per_frame = start.elapsed().as_secs_f64() * 1000.0 / 8.0;
        stroke_close(s);
        // The 8ms budget is the RELEASE contract (device frame headroom); debug
        // builds carry bounds checks and are guarded against pathological
        // regressions only. Verify the release number via `cargo test --release`.
        if cfg!(debug_assertions) {
            assert!(per_frame < 120.0, "debug frame stamping regressed: {per_frame:.2}ms");
        } else {
            assert!(per_frame < 8.0, "frame stamping took {per_frame:.2}ms (> 8ms)");
        }
    }

    #[test]
    fn stabilizer_state_survives_across_batches() {
        let sample = |x: f64| StylusSample {
            x,
            y: 10.0,
            t: 0.0,
            pressure: 0.5,
            tilt_x: 0.0,
            tilt_y: 0.0,
            altitude_angle: None,
            azimuth_angle: None,
            twist: None,
            pointer_type: PointerType::Pen,
            buttons: 0,
            is_primary: true,
        };
        let mut st = Stabilizer::new(0.5);
        let mut a = vec![sample(10.0)];
        stabilize_with(&mut st, &mut a);
        assert_eq!((a[0].x, a[0].y), (10.0, 10.0), "first point passes through");
        let mut b = vec![sample(20.0)];
        stabilize_with(&mut st, &mut b);
        assert!(
            b[0].x > 10.0 && b[0].x < 20.0,
            "second batch must smooth against the first: {}",
            b[0].x
        );
    }
}
