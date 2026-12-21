//! sketchist-ffi `stamps` — custom stamp library CRUD & stamp-editor surface helpers.
//!
//! Stamps persist in the library's `stamps/` folder via `sketchist_storage::StampStore`
//! (automatically included in remote syncs via `GPEN_SYNC_ROOTS`). Editing uses a
//! regular surface from the shared registry (`surface::surface_open(256, 256)`)
//! so every normal drawing tool, fill, and undo/redo work identically inside the
//! small preview and full-screen stamp editor.

use flutter_rust_bridge::frb;
use sketchist_storage::{valid_id, StampMeta, StampStore};

use crate::stroke::{drain_dirty, DirtyTile};
use crate::surface::{with_grid, with_grid_ro};

/// One saved custom stamp (metadata + PNG bytes for thumbnail & brush mask).
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct StampDto {
    pub id: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub png: Vec<u8>,
    pub created_at: String,
}

fn now_ms() -> String {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis().to_string())
        .unwrap_or_else(|_| "0".into())
}

fn slug_for_stamp(name: &str, existing: &[StampMeta]) -> String {
    let mut slug: String = name
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() {
                c.to_ascii_lowercase()
            } else {
                '-'
            }
        })
        .collect();
    while slug.contains("--") {
        slug = slug.replace("--", "-");
    }
    let slug = slug.trim_matches('-');
    let base = if slug.is_empty() {
        "stamp".to_string()
    } else {
        format!("stamp-{slug}")
    };
    if !existing.iter().any(|s| s.id == base) {
        return base;
    }
    for n in 2..10_000 {
        let cand = format!("{base}-{n}");
        if !existing.iter().any(|s| s.id == cand) {
            return cand;
        }
    }
    format!("{base}-{}", now_ms())
}

/// List every saved custom stamp with its PNG bytes for thumbnails & stamping.
#[frb]
pub fn stamps_list() -> Vec<StampDto> {
    crate::library::with_local_store(|store| {
        let mut ss = StampStore::new(store);
        let metas = ss.list();
        let mut out = Vec::with_capacity(metas.len());
        for m in metas {
            let Some(png) = ss.read_png(&m.id) else {
                continue;
            };
            out.push(StampDto {
                id: m.id,
                name: m.name,
                width: m.width,
                height: m.height,
                png,
                created_at: m.created_at,
            });
        }
        out
    })
}

/// Create or update a custom stamp from PNG bytes. Requires a non-empty name.
#[frb]
pub fn stamps_save(
    id: Option<String>,
    name: String,
    png: Vec<u8>,
) -> Result<StampDto, String> {
    let trimmed = name.trim().to_string();
    if trimmed.is_empty() {
        return Err("Stamp needs a name".into());
    }
    let (_, w, h) = sketchist_format::decode_tile_png(&png, 1024)
        .map_err(|e| format!("invalid stamp PNG: {e}"))?;
    crate::library::with_local_store(|store| {
        let mut ss = StampStore::new(store);
        let existing = ss.list();
        let final_id = match id.as_deref().map(str::trim).filter(|s| !s.is_empty()) {
            Some(explicit) => {
                if !valid_id(explicit) {
                    return Err("invalid stamp id".into());
                }
                explicit.to_string()
            }
            None => slug_for_stamp(&trimmed, &existing),
        };
        let created_at = existing
            .iter()
            .find(|s| s.id == final_id)
            .map(|s| s.created_at.clone())
            .unwrap_or_else(now_ms);
        let meta = StampMeta {
            id: final_id,
            name: trimmed,
            width: w,
            height: h,
            tileable: false,
            created_at,
        };
        ss.save(&meta, &png)?;
        Ok(StampDto {
            id: meta.id,
            name: meta.name,
            width: meta.width,
            height: meta.height,
            png,
            created_at: meta.created_at,
        })
    })
}

/// Delete a custom stamp by id.
#[frb]
pub fn stamps_delete(id: String) -> Result<bool, String> {
    if !valid_id(&id) {
        return Err("invalid stamp id".into());
    }
    crate::library::with_local_store(|store| {
        let mut ss = StampStore::new(store);
        ss.remove(&id);
    });
    Ok(true)
}

fn clear_grid(grid: &mut sketchist_core::raster::TileGrid) {
    let zero = vec![0u8; (grid.tile_size * grid.tile_size * 4) as usize];
    let tiles = grid.allocated_tiles();
    for (tx, ty) in tiles {
        grid.set_tile(tx, ty, &zero);
    }
    grid.mark_all_dirty();
}

const MAX_RAW_RGBA_DIM: u32 = 8192;

fn raw_rgba_len(sw: u32, sh: u32) -> Option<usize> {
    if sw == 0 || sh == 0 || sw > MAX_RAW_RGBA_DIM || sh > MAX_RAW_RGBA_DIM {
        return None;
    }
    (sw as usize)
        .checked_mul(sh as usize)
        .and_then(|pixels| pixels.checked_mul(4))
}

/// Blit straight-alpha RGBA (`sw × sh`) centered & aspect-fitted onto `grid`.
fn blit_rgba_centered(
    grid: &mut sketchist_core::raster::TileGrid,
    rgba: &[u8],
    sw: u32,
    sh: u32,
) {
    let Some(want) = raw_rgba_len(sw, sh) else {
        return;
    };
    if rgba.len() != want {
        return;
    }
    let gw = grid.size.width;
    let gh = grid.size.height;
    let margin = 12u32;
    let avail_w = gw.saturating_sub(margin * 2).max(1) as f64;
    let avail_h = gh.saturating_sub(margin * 2).max(1) as f64;
    // Scale down if larger than the stamp canvas; keep 1:1 if it fits nicely,
    // or gently scale up very tiny stamps if desired? Keeping 1:1 when <= avail
    // preserves pixel fidelity when re-editing an existing stamp.
    let scale = (avail_w / sw as f64).min(avail_h / sh as f64).min(1.0);
    let dw = ((sw as f64) * scale).round().max(1.0) as u32;
    let dh = ((sh as f64) * scale).round().max(1.0) as u32;
    let ox = (gw.saturating_sub(dw) / 2) as i32;
    let oy = (gh.saturating_sub(dh) / 2) as i32;
    for py in 0..dh {
        let sy = (((py as f64 / dh as f64) * sh as f64).floor() as u32).min(sh - 1);
        for px in 0..dw {
            let sx = (((px as f64 / dw as f64) * sw as f64).floor() as u32).min(sw - 1);
            let si = (sy as usize) * (sw as usize) * 4 + (sx as usize) * 4;
            let a = rgba[si + 3];
            if a == 0 {
                continue;
            }
            grid.set_pixel(
                ox + px as i32,
                oy + py as i32,
                rgba[si],
                rgba[si + 1],
                rgba[si + 2],
                a,
            );
        }
    }
}

/// Clear a stamp-editor surface and load a PNG stamp image centered on it.
#[frb]
pub fn stamps_load_surface(surface: u32, png: Vec<u8>) -> Vec<DirtyTile> {
    let Ok((rgba, w, h)) = sketchist_format::decode_tile_png(&png, 1024) else {
        return Vec::new();
    };
    with_grid(surface, |grid| {
        clear_grid(grid);
        blit_rgba_centered(grid, &rgba, w, h);
        drain_dirty(grid)
    })
    .unwrap_or_default()
}

/// Clear a stamp-editor surface and load raw straight-alpha RGBA (e.g. from a
/// selection `ClipDto`) centered and scaled-to-fit on it.
#[frb]
pub fn stamps_load_rgba_surface(
    surface: u32,
    rgba: Vec<u8>,
    width: u32,
    height: u32,
) -> Vec<DirtyTile> {
    let Some(want) = raw_rgba_len(width, height) else {
        return Vec::new();
    };
    if rgba.len() != want {
        return Vec::new();
    }
    with_grid(surface, |grid| {
        clear_grid(grid);
        blit_rgba_centered(grid, &rgba, width, height);
        drain_dirty(grid)
    })
    .unwrap_or_default()
}

/// Clear all ink from a stamp-editor surface.
#[frb]
pub fn stamps_clear_surface(surface: u32) -> Vec<DirtyTile> {
    with_grid(surface, |grid| {
        clear_grid(grid);
        drain_dirty(grid)
    })
    .unwrap_or_default()
}

/// Trim non-transparent artwork from a stamp-editor surface, encode as PNG, and
/// save it as a named custom stamp.
#[frb]
pub fn stamps_save_surface(
    surface: u32,
    id: Option<String>,
    name: String,
) -> Result<StampDto, String> {
    let trimmed_name = name.trim().to_string();
    if trimmed_name.is_empty() {
        return Err("Stamp needs a name".into());
    }
    let Some((full, gw, gh)) = with_grid_ro(surface, |grid| {
        let w = grid.size.width as usize;
        let h = grid.size.height as usize;
        let mut buf = vec![0u8; w * h * 4];
        grid.copy_tiles_into(&mut buf, w);
        (buf, w, h)
    }) else {
        return Err("Stamp editor surface is closed".into());
    };

    // Auto-trim to tight alpha bounding box (DESIGN §4.3).
    let mut min_x = gw;
    let mut min_y = gh;
    let mut max_x = 0usize;
    let mut max_y = 0usize;
    let mut any = false;
    for y in 0..gh {
        for x in 0..gw {
            if full[(y * gw + x) * 4 + 3] > 0 {
                any = true;
                min_x = min_x.min(x);
                min_y = min_y.min(y);
                max_x = max_x.max(x);
                max_y = max_y.max(y);
            }
        }
    }
    if !any {
        return Err("Draw something on the stamp canvas before saving".into());
    }

    let cw = (max_x - min_x + 1) as u32;
    let ch = (max_y - min_y + 1) as u32;
    let mut cropped = vec![0u8; (cw as usize) * (ch as usize) * 4];
    for y in 0..(ch as usize) {
        let src_off = ((min_y + y) * gw + min_x) * 4;
        let dst_off = y * (cw as usize) * 4;
        cropped[dst_off..dst_off + (cw as usize) * 4]
            .copy_from_slice(&full[src_off..src_off + (cw as usize) * 4]);
    }
    let png = sketchist_format::encode_rgba_png(&cropped, cw, ch)
        .map_err(|e| format!("encode stamp PNG: {e}"))?;
    stamps_save(id, trimmed_name, png)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::surface::{surface_close, surface_open};

    fn setup() -> (std::path::PathBuf, std::sync::MutexGuard<'static, ()>) {
        let _g = crate::library::TEST_LOCK
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let root = std::env::temp_dir().join(format!(
            "sketchist-ffi-stamps-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&root).unwrap();
        crate::library::set_config_dir_for_test(root.join("cfg"));
        crate::library::library_configure_storage(root.to_string_lossy().into_owned());
        (root, _g)
    }

    #[test]
    fn rgba_loader_rejects_extreme_dimensions_without_panicking() {
        let (_root, _guard) = setup();
        let surf = surface_open(256, 256);
        assert!(surf > 0);
        assert!(stamps_load_rgba_surface(surf, Vec::new(), u32::MAX, u32::MAX).is_empty());
        assert!(stamps_load_rgba_surface(surf, Vec::new(), 8193, 1).is_empty());
        surface_close(surf);
    }

    #[test]
    fn stamps_crud_auto_trim_and_transformed_brush_mask() {
        let (root, _guard) = setup();
        assert!(stamps_list().is_empty());

        let surf = surface_open(256, 256);
        assert!(surf > 0);
        // Blank canvas is rejected; blank name is rejected.
        assert!(stamps_save_surface(surf, None, "Empty".into()).is_err());
        assert!(stamps_save_surface(surf, None, "   ".into()).is_err());

        // Load a 20x10 red rectangle (like a selection ClipDto) onto the stamp surface.
        let mut rgba = vec![0u8; 20 * 10 * 4];
        for px in rgba.as_chunks_mut::<4>().0 {
            px[0] = 220;
            px[1] = 20;
            px[2] = 30;
            px[3] = 255;
        }
        let dirty = stamps_load_rgba_surface(surf, rgba, 20, 10);
        assert!(!dirty.is_empty());

        // Save auto-trims to 20x10 and lists back with PNG bytes.
        let saved = stamps_save_surface(surf, None, "Starburst".into()).unwrap();
        assert_eq!(saved.name, "Starburst");
        assert_eq!((saved.width, saved.height), (20, 10));
        assert_eq!(stamps_list().len(), 1);

        // Reload into a cleared surface and rename/update in place.
        stamps_clear_surface(surf);
        assert!(stamps_save_surface(surf, None, "Gone".into()).is_err());
        assert!(!stamps_load_surface(surf, saved.png.clone()).is_empty());
        let updated =
            stamps_save_surface(surf, Some(saved.id.clone()), "Starburst v2".into()).unwrap();
        assert_eq!(updated.id, saved.id);
        assert_eq!(updated.name, "Starburst v2");
        assert_eq!(stamps_list().len(), 1);

        // Transformed mask (flip + rotate 90 + blue tint) stamps onto a page surface.
        let page = surface_open(256, 256);
        let sess = crate::stroke::stroke_open(page, "core.stamp".into(), None);
        assert!(sess > 0);
        assert!(crate::stroke::stroke_set_stamp_mask_ex(
            sess,
            updated.png.clone(),
            true,
            false,
            90,
            Some(0x1976D2),
            0.8,
        ));
        let stamped = crate::stroke::stroke_push(
            sess,
            vec![crate::stroke::SampleDto {
                x: 128.0,
                y: 128.0,
                t: 0.0,
                pressure: 1.0,
                pointer_kind: crate::stroke::PointerKindDto::Pen,
                buttons: 1,
                tilt_x: 0.0,
                tilt_y: 0.0,
            }],
        );
        assert!(!stamped.is_empty());
        // Verify tinted blue pixel landed near (128, 128).
        let center_px = with_grid_ro(page, |g| g.get_pixel(128, 128)).flatten().unwrap();
        assert!(center_px[3] > 100, "stamp pixel must be painted: {center_px:?}");
        assert!(center_px[2] > center_px[0], "tint must be blue-dominant: {center_px:?}");

        crate::stroke::stroke_close(sess);
        surface_close(page);
        surface_close(surf);

        assert!(stamps_delete(saved.id).unwrap());
        assert!(stamps_list().is_empty());
        let _ = std::fs::remove_dir_all(&root);
    }
}
