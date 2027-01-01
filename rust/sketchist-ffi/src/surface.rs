//! Unified surface registry (review BUG-FFI-02): ONE owner of the persistent
//! `TileGrid`s that stroke sessions and selection edits both mutate. Before
//! this, `stroke.rs` and `selection.rs` kept disconnected static maps — the
//! magic wand / copy / paste could never see drawn ink, and every new stroke
//! wiped the previous one's pixels. Surfaces are page- or cell-canvas-sized
//! grids keyed by opaque u32 handles; callers borrow via `with_grid*`.
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, RwLock};

use sketchist_core::raster::{PageSize, TileGrid};

/// Resident-surface ceiling before quiescent eviction (PERF-NEW-04.5).
pub const MAX_RESIDENT_SURFACES: usize = 32;

static LRU_TICK: AtomicU64 = AtomicU64::new(1);

struct SurfaceEntry {
    grid: Arc<Mutex<TileGrid>>,
    last_used: AtomicU64,
}

struct Registry {
    next: u32,
    /// PERF-NEW-01: every surface lives behind its OWN mutex; the registry
    /// lock is held only to clone the Arc (~nanoseconds), so a long stroke on
    /// one surface no longer blocks every other surface in the process.
    surfaces: HashMap<u32, SurfaceEntry>,
}

fn registry() -> &'static RwLock<Registry> {
    static REG: OnceLock<RwLock<Registry>> = OnceLock::new();
    REG.get_or_init(|| {
        RwLock::new(Registry {
            next: 1,
            surfaces: HashMap::new(),
        })
    })
}

fn read_reg() -> std::sync::RwLockReadGuard<'static, Registry> {
    registry().read().unwrap_or_else(|e| e.into_inner())
}

fn write_reg() -> std::sync::RwLockWriteGuard<'static, Registry> {
    registry().write().unwrap_or_else(|e| e.into_inner())
}

/// Clone the surface Arc (read lock only, no write-lock contention on the
/// 120 Hz hot path) and bump its atomic LRU tick.
fn arc_for(id: u32) -> Option<Arc<Mutex<TileGrid>>> {
    let reg = read_reg();
    let entry = reg.surfaces.get(&id)?;
    let tick = LRU_TICK.fetch_add(1, Ordering::Relaxed);
    entry.last_used.store(tick, Ordering::Relaxed);
    Some(Arc::clone(&entry.grid))
}

/// Evict one quiescent (no live session, no unsaved ink) least-recently-used
/// surface if resident count is at the ceiling. Never locks a surface mutex
/// while holding the registry lock (prevents lock-order deadlocks).
fn maybe_evict_one() {
    let candidates: Vec<(u32, u64, Arc<Mutex<TileGrid>>)> = {
        let reg = read_reg();
        if reg.surfaces.len() < MAX_RESIDENT_SURFACES {
            return;
        }
        let mut list: Vec<_> = reg
            .surfaces
            .iter()
            .map(|(&id, entry)| {
                (
                    id,
                    entry.last_used.load(Ordering::Relaxed),
                    Arc::clone(&entry.grid),
                )
            })
            .collect();
        list.sort_by_key(|(_, tick, _)| *tick);
        list
    };
    let victim = candidates.into_iter().find_map(|(id, _, grid)| {
        if crate::stroke::session_count_for_surface(id) != 0 {
            return None;
        }
        let g = grid.lock().unwrap_or_else(|e| e.into_inner());
        // BUG-R3-03: evict only fully-persisted surfaces; save_pending ink must survive.
        (!g.has_unsaved()).then_some(id)
    });
    if let Some(v) = victim {
        let mut reg = write_reg();
        if reg.surfaces.len() >= MAX_RESIDENT_SURFACES
            && crate::stroke::session_count_for_surface(v) == 0
        {
            reg.surfaces.remove(&v);
        }
    }
}

/// Insert an already-initialized `TileGrid` into the registry without nesting
/// storage and surface locks.
pub(crate) fn surface_insert(grid: TileGrid) -> u32 {
    maybe_evict_one();
    let mut reg = write_reg();
    let id = reg.next;
    reg.next = reg.next.saturating_add(1);
    if id == 0 {
        return 0;
    }
    let tick = LRU_TICK.fetch_add(1, Ordering::Relaxed);
    reg.surfaces.insert(
        id,
        SurfaceEntry {
            grid: Arc::new(Mutex::new(grid)),
            last_used: AtomicU64::new(tick),
        },
    );
    id
}

/// Open a persistent surface (page or cell canvas); returns the handle.
pub fn surface_open(width: u32, height: u32) -> u32 {
    // SEC-NEW-02.4: 0 is the error sentinel; absurd sizes must not allocate
    if width == 0 || height == 0 || width > 8192 || height > 8192 {
        return 0;
    }
    surface_insert(TileGrid::new(PageSize { width, height }, 256))
}

/// Close a surface; false for unknown handles. Stroke sessions bound to it
/// are purged too (PERF-NEW-04.5).
pub fn surface_close(id: u32) -> bool {
    let existed = {
        let mut reg = write_reg();
        reg.surfaces.remove(&id).is_some()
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