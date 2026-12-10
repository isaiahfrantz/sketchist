//! Selection over FFI (M4b): page-grid registry + magic-select endpoints and
//! mask ops, so Flutter drives selection without touching TileGrid directly.
use std::collections::HashMap;
use std::sync::{Mutex, OnceLock};

use flutter_rust_bridge::frb;

use gpen_core::raster::dab::deposit;
use gpen_core::raster::{PageSize, TileGrid};
use gpen_core::selection::{self, Clip, FlipAxis, SelMask};

#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct SelMaskDto {
    pub ox: i32,
    pub oy: i32,
    pub w: u32,
    pub h: u32,
    pub data: Vec<u8>,
    pub edge: Vec<u32>,
}

#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct ClipDto {
    pub data: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub ox: i32,
    pub oy: i32,
}

struct Registry {
    next: u32,
    pages: HashMap<u32, TileGrid>,
}

fn registry() -> &'static Mutex<Registry> {
    static REG: OnceLock<Mutex<Registry>> = OnceLock::new();
    REG.get_or_init(|| {
        Mutex::new(Registry {
            next: 1,
            pages: HashMap::new(),
        })
    })
}

fn lock() -> std::sync::MutexGuard<'static, Registry> {
    registry().lock().unwrap_or_else(|e| e.into_inner())
}

fn to_dto(m: &SelMask) -> SelMaskDto {
    SelMaskDto {
        ox: m.ox,
        oy: m.oy,
        w: m.w as u32,
        h: m.h as u32,
        data: m.data.clone(),
        edge: m.edge.clone(),
    }
}

fn from_dto(d: &SelMaskDto) -> Option<SelMask> {
    let w = d.w as usize;
    let h = d.h as usize;
    if d.data.len() != w * h {
        return None; // corrupt or foreign mask: never index it
    }
    Some(SelMask {
        ox: d.ox,
        oy: d.oy,
        w,
        h,
        data: d.data.clone(),
        edge: d.edge.clone(),
    })
}

fn clip_to_dto(c: &Clip) -> ClipDto {
    ClipDto {
        data: c.data.clone(),
        width: c.width as u32,
        height: c.height as u32,
        ox: c.ox,
        oy: c.oy,
    }
}

fn clip_from_dto(d: &ClipDto) -> Option<Clip> {
    let w = d.width as usize;
    let h = d.height as usize;
    if d.data.len() != w * h * 4 {
        return None; // corrupt clip: never index it
    }
    Some(Clip {
        data: d.data.clone(),
        width: w,
        height: h,
        ox: d.ox,
        oy: d.oy,
    })
}

/// Open an empty page grid; returns the page handle.
#[frb]
pub fn page_open(width: u32, height: u32) -> u32 {
    let mut reg = lock();
    let id = reg.next;
    reg.next += 1;
    reg.pages
        .insert(id, TileGrid::new(PageSize { width, height }, 256));
    id
}

/// Stamp one opaque pixel (test/UI ink).
#[frb]
pub fn page_stamp(page: u32, x: i32, y: i32, r: u8, g: u8, b: u8) {
    if let Some(grid) = lock().pages.get_mut(&page) {
        deposit(grid, x, y, r, g, b, 1.0, false);
    }
}

/// Read one pixel (None outside the page); used by tests and overlays.
#[frb]
pub fn page_pixel(page: u32, x: i32, y: i32) -> Option<Vec<u8>> {
    lock()
        .pages
        .get(&page)
        .and_then(|g| g.get_pixel(x, y))
        .map(|p| p.to_vec())
}

/// Magic-select from a seed pixel.
#[frb]
pub fn sel_flood(page: u32, x: i32, y: i32, tolerance: i32, gap: i32) -> Option<SelMaskDto> {
    let opts = gpen_core::selection::FloodOpts {
        tolerance: Some(tolerance),
        gap: Some(gap),
        ink_alpha: None,
    };
    lock()
        .pages
        .get(&page)
        .and_then(|g| selection::flood_select(g, x as f64, y as f64, &opts))
        .map(|m| to_dto(&m))
}

/// Dilate a mask by r px, optionally clamped to page bounds.
#[frb]
pub fn sel_grow(
    mask: SelMaskDto,
    r: f64,
    bounds_w: Option<u32>,
    bounds_h: Option<u32>,
) -> Option<SelMaskDto> {
    let bounds = match (bounds_w, bounds_h) {
        (Some(w), Some(h)) => Some((w as usize, h as usize)),
        _ => None,
    };
    from_dto(&mask)
        .and_then(|m| selection::grow_mask(&m, r, bounds))
        .map(|m| to_dto(&m))
}

/// Erode a mask by r px; None when it erodes away.
#[frb]
pub fn sel_shrink(mask: SelMaskDto, r: i32) -> Option<SelMaskDto> {
    from_dto(&mask)
        .and_then(|m| selection::shrink_mask(&m, r))
        .map(|m| to_dto(&m))
}

/// Masked ink as a tight clip (clipboard copy/cut).
#[frb]
pub fn sel_extract(page: u32, mask: SelMaskDto) -> Option<ClipDto> {
    lock()
        .pages
        .get(&page)
        .and_then(|g| from_dto(&mask).map(|m| clip_to_dto(&selection::extract_mask(g, &m))))
}

/// Erase every masked pixel (cut / Delete).
#[frb]
pub fn sel_erase(page: u32, mask: SelMaskDto) {
    if let Some(grid) = lock().pages.get_mut(&page) {
        if let Some(m) = from_dto(&mask) {
            selection::erase_mask(grid, &m);
        }
    }
}

/// Paint masked ink flat, keeping alpha; returns the recolored count.
#[frb]
pub fn sel_recolor(page: u32, mask: SelMaskDto, r: u8, g: u8, b: u8) -> u32 {
    lock()
        .pages
        .get_mut(&page)
        .and_then(|grid| from_dto(&mask).map(|m| selection::recolor_mask(grid, &m, [r, g, b]) as u32))
        .unwrap_or(0)
}

/// Invert masked RGB; returns the count.
#[frb]
pub fn sel_invert(page: u32, mask: SelMaskDto) -> u32 {
    lock()
        .pages
        .get_mut(&page)
        .and_then(|grid| from_dto(&mask).map(|m| selection::invert_mask(grid, &m) as u32))
        .unwrap_or(0)
}

/// Flip masked ink h/v in place; returns the new mask.
#[frb]
pub fn sel_flip(page: u32, mask: SelMaskDto, horizontal: bool) -> Option<SelMaskDto> {
    lock().pages.get_mut(&page).and_then(|g| {
        from_dto(&mask).and_then(|m| {
            selection::flip_mask(
                g,
                &m,
                if horizontal { FlipAxis::H } else { FlipAxis::V },
            )
            .map(|nm| to_dto(&nm))
        })
    })
}

/// Rotate masked ink 90/180/270 clockwise about the bbox corner.
#[frb]
pub fn sel_rotate(page: u32, mask: SelMaskDto, deg: u32) -> Option<SelMaskDto> {
    lock()
        .pages
        .get_mut(&page)
        .and_then(|g| {
            from_dto(&mask)
                .and_then(|m| selection::rotate_mask(g, &m, deg))
                .map(|nm| to_dto(&nm))
        })
}

/// Stretch masked ink by (fx, fy).
#[frb]
pub fn sel_stretch(page: u32, mask: SelMaskDto, fx: f64, fy: f64) -> Option<SelMaskDto> {
    lock()
        .pages
        .get_mut(&page)
        .and_then(|g| {
            from_dto(&mask)
                .and_then(|m| selection::stretch_mask(g, &m, fx, fy))
                .map(|nm| to_dto(&nm))
        })
}

/// Paste a clip onto a page (cross-surface clipboard put).
#[frb]
pub fn sel_paste(page: u32, clip: ClipDto, dx: i32, dy: i32) {
    if let Some(grid) = lock().pages.get_mut(&page) {
        if let Some(c) = clip_from_dto(&clip) {
            selection::paste_clip(grid, &c, dx, dy);
        }
    }
}

/// Close a page; returns false for an unknown handle.
#[frb]
pub fn page_close(page: u32) -> bool {
    lock().pages.remove(&page).is_some()
}

#[cfg(test)]
mod tests {
    use super::*;

    /// L-shaped ink: run (20..30, y=50) + tail up at x=30 (y=40..50).
    fn l_page() -> u32 {
        let p = page_open(200, 120);
        for x in 20..=30 {
            page_stamp(p, x, 50, 0, 0, 0);
        }
        for y in 40..=50 {
            page_stamp(p, 30, y, 0, 0, 0);
        }
        p
    }

    #[test]
    fn flood_grow_extract_erase_round_trip() {
        let p = l_page();
        let m = sel_flood(p, 25, 50, 48, 6).expect("ink at the seed");
        assert!(m.data.iter().any(|v| *v != 0));
        let grown = sel_grow(m.clone(), 2.0, None, None).expect("grow");
        assert!(grown.w > m.w);
        let clip = sel_extract(p, m.clone()).expect("extract");
        assert_eq!(clip.width, 11);
        sel_erase(p, m.clone());
        assert_eq!(page_pixel(p, 25, 50), Some(vec![0, 0, 0, 0]));
        // paste the clip onto a fresh page at +100,+100
        let dst = page_open(200, 200);
        sel_paste(dst, clip, 100, 100);
        assert_eq!(page_pixel(dst, 120, 150), Some(vec![0, 0, 0, 255]));
        assert!(page_close(p) && page_close(dst));
        assert!(!page_close(p));
    }

    #[test]
    fn recolor_invert_flip_rotate_stretch_cross_the_boundary() {
        let p = l_page();
        let m = sel_flood(p, 25, 50, 48, 6).unwrap();
        assert!(sel_recolor(p, m.clone(), 255, 0, 0) > 0);
        assert_eq!(page_pixel(p, 25, 50), Some(vec![255, 0, 0, 255]));
        assert!(sel_invert(p, m.clone()) > 0);
        assert_eq!(page_pixel(p, 25, 50), Some(vec![0, 255, 255, 255]));
        let m2 = sel_flip(p, m.clone(), true).expect("flip");
        assert_eq!((m2.w, m2.h), (m.w, m.h));
        let (mw, mh) = (m.w, m.h);
        let m3 = sel_rotate(p, m, 90).expect("rotate");
        assert_eq!((m3.w, m3.h), (mh, mw));
        let p2 = l_page();
        let m4 = sel_flood(p2, 25, 50, 48, 6).unwrap();
        let mw4 = m4.w;
        let m5 = sel_stretch(p2, m4, 2.0, 1.0).expect("stretch");
        assert!(m5.w > mw4);
        page_close(p);
        page_close(p2);
    }

    #[test]
    fn corrupt_masks_are_refused_not_indexed() {
        // BUG-RUST-03g: length mismatch must yield None, never a panic
        let bad = SelMaskDto { ox: 0, oy: 0, w: 4, h: 4, data: vec![0; 3], edge: vec![] };
        assert!(sel_grow(bad.clone(), 1.0, None, None).is_none());
        let p = l_page();
        assert!(sel_extract(p, bad.clone()).is_none());
        let bad_clip = ClipDto { data: vec![0; 7], width: 2, height: 2, ox: 0, oy: 0 };
        sel_paste(p, bad_clip, 0, 0); // no panic, no-op
        page_close(p);
    }
}
