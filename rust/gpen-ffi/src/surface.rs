//! Unified surface registry (review BUG-FFI-02): ONE owner of the persistent
//! `TileGrid`s that stroke sessions and selection edits both mutate. Before
//! this, `stroke.rs` and `selection.rs` kept disconnected static maps — the
//! magic wand / copy / paste could never see drawn ink, and every new stroke
//! wiped the previous one's pixels. Surfaces are page- or cell-canvas-sized
//! grids keyed by opaque u32 handles; callers borrow via `with_grid*`.
use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};

use gpen_core::raster::{PageSize, TileGrid};

struct Registry {
    next: u32,
    surfaces: HashMap<u32, TileGrid>,
}

fn registry() -> &'static Mutex<Registry> {
    static REG: OnceLock<Mutex<Registry>> = OnceLock::new();
    REG.get_or_init(|| {
        Mutex::new(Registry {
            next: 1,
            surfaces: HashMap::new(),
        })
    })
}

fn lock() -> std::sync::MutexGuard<'static, Registry> {
    registry().lock().unwrap_or_else(|e| e.into_inner())
}

/// Open a persistent surface (page or cell canvas); returns the handle.
pub fn surface_open(width: u32, height: u32) -> u32 {
    // SEC-NEW-02.4: 0 is the error sentinel; absurd sizes must not allocate
    if width == 0 || height == 0 || width > 8192 || height > 8192 {
        return 0;
    }
    let mut reg = lock();
    let id = reg.next;
    reg.next = reg.next.saturating_add(1);
    if id == 0 {
        return 0;
    }
    reg.surfaces
        .insert(id, TileGrid::new(PageSize { width, height }, 256));
    id
}

/// Close a surface; false for unknown handles.
pub fn surface_close(id: u32) -> bool {
    lock().surfaces.remove(&id).is_some()
}

/// True when the handle is live.
pub fn has(id: u32) -> bool {
    lock().surfaces.contains_key(&id)
}

/// Mutable borrow of a surface grid for the duration of `f`.
pub fn with_grid<R>(id: u32, f: impl FnOnce(&mut TileGrid) -> R) -> Option<R> {
    let mut reg = lock();
    reg.surfaces.get_mut(&id).map(f)
}

/// Shared borrow of a surface grid.
pub fn with_grid_ro<R>(id: u32, f: impl FnOnce(&TileGrid) -> R) -> Option<R> {
    let reg = lock();
    reg.surfaces.get(&id).map(f)
}