//! Unified surface registry (review BUG-FFI-02): ONE owner of the persistent
//! `TileGrid`s that stroke sessions and selection edits both mutate. Before
//! this, `stroke.rs` and `selection.rs` kept disconnected static maps — the
//! magic wand / copy / paste could never see drawn ink, and every new stroke
//! wiped the previous one's pixels. Surfaces are page- or cell-canvas-sized
//! grids keyed by opaque u32 handles; callers borrow via `with_grid*`.
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock, RwLock};

use sketchist_core::raster::{PageSize, TileGrid};

/// Resident-surface ceiling before quiescent eviction (PERF-NEW-04.5).
pub const MAX_RESIDENT_SURFACES: usize = 32;

struct Registry {
    next: u32,
    /// PERF-NEW-01: every surface lives behind its OWN mutex; the registry
    /// lock is held only to clone the Arc (~nanoseconds), so a long stroke on
    /// one surface no longer blocks every other surface in the process.
    surfaces: HashMap<u32, Arc<Mutex<TileGrid>>>,
    /// Least-recently-used first (PERF-NEW-04.5).
    lru: Vec<u32>,
}

fn registry() -> &'static RwLock<Registry> {
    static REG: OnceLock<RwLock<Registry>> = OnceLock::new();
    REG.get_or_init(|| {
        RwLock::new(Registry {
            next: 1,
            surfaces: HashMap::new(),
            lru: Vec::new(),
        })
    })
}

fn read_reg() -> std::sync::RwLockReadGuard<'static, Registry> {
    registry().read().unwrap_or_else(|e| e.into_inner())
}

fn write_reg() -> std::sync::RwLockWriteGuard<'static, Registry> {
    registry().write().unwrap_or_else(|e| e.into_inner())
}

/// Clone the surface Arc (registry lock released immediately) and refresh the
/// LRU position. Lock order is always registry -> surface, never the reverse.
fn arc_for(id: u32) -> Option<Arc<Mutex<TileGrid>>> {
    let arc = read_reg().surfaces.get(&id).cloned()?;
    let mut reg = write_reg();
    if let Some(pos) = reg.lru.iter().position(|x| *x == id) {
        reg.lru.remove(pos);
    }
    reg.lru.push(id);
    Some(arc)
}

/// Open a persistent surface (page or cell canvas); returns the handle.
pub fn surface_open(width: u32, height: u32) -> u32 {
    // SEC-NEW-02.4: 0 is the error sentinel; absurd sizes must not allocate
    if width == 0 || height == 0 || width > 8192 || height > 8192 {
        return 0;
    }
    let mut reg = write_reg();
    // PERF-NEW-04.5: cap resident grids; evict only quiescent surfaces
    // (no live session, fully drained) so eviction never loses pixels.
    if reg.surfaces.len() >= MAX_RESIDENT_SURFACES {
        let victim = reg.lru.iter().copied().find(|id| {
            crate::stroke::session_count_for_surface(*id) == 0
                && reg
                    .surfaces
                    .get(id)
                    .map(|a| {
                        let g = a.lock().unwrap_or_else(|e| e.into_inner());
                        // BUG-R3-03: evict only fully-persisted surfaces;
                        // save_pending ink must survive eviction.
                        !g.has_unsaved()
                    })
                    .unwrap_or(false)
        });
        if let Some(v) = victim {
            reg.surfaces.remove(&v);
            reg.lru.retain(|x| *x != v);
        }
    }
    let id = reg.next;
    reg.next = reg.next.saturating_add(1);
    if id == 0 {
        return 0;
    }
    reg.surfaces.insert(
        id,
        Arc::new(Mutex::new(TileGrid::new(PageSize { width, height }, 256))),
    );
    reg.lru.push(id);
    id
}

/// Close a surface; false for unknown handles. Stroke sessions bound to it
/// are purged too (PERF-NEW-04.5).
pub fn surface_close(id: u32) -> bool {
    let existed = {
        let mut reg = write_reg();
        let existed = reg.surfaces.remove(&id).is_some();
        if existed {
            reg.lru.retain(|x| *x != id);
        }
        existed
    };
    if existed {
        crate::stroke::purge_sessions_for_surface(id);
        crate::stroke::forget_history(id);
    }
    existed
}

/// True when the handle is live.
pub fn has(id: u32) -> bool {
    read_reg().surfaces.contains_key(&id)
}

/// Mutable borrow of a surface grid for the duration of `f`.
pub fn with_grid<R>(id: u32, f: impl FnOnce(&mut TileGrid) -> R) -> Option<R> {
    let arc = arc_for(id)?;
    let mut grid = arc.lock().unwrap_or_else(|e| e.into_inner());
    Some(f(&mut grid))
}

/// Shared borrow of a surface grid.
pub fn with_grid_ro<R>(id: u32, f: impl FnOnce(&TileGrid) -> R) -> Option<R> {
    let arc = arc_for(id)?;
    let grid = arc.lock().unwrap_or_else(|e| e.into_inner());
    Some(f(&grid))
}

/// BUG-R3-01: every allocated tile of an open surface (premultiplied bytes),
/// so Dart can paint a reopened page before the first new stroke.
pub fn surface_tiles(surface: u32) -> Vec<crate::stroke::DirtyTile> {
    with_grid_ro(surface, |g| {
        g.allocated_tiles()
            .into_iter()
            .map(|(tx, ty)| crate::stroke::DirtyTile {
                tx: tx as u32,
                ty: ty as u32,
                data: g.tile_bytes_premultiplied(tx, ty),
            })
            .collect()
    })
    .unwrap_or_default()
}