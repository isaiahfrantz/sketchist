//! Selection over FFI (M4b): page-grid registry + magic-select endpoints and
//! mask ops, so Flutter drives selection without touching TileGrid directly.
use flutter_rust_bridge::frb;

use sketchist_core::raster::dab::deposit;
use sketchist_core::selection::{self, Clip, FlipAxis, SelMask};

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

/// SEC-NEW-02.3: page/mask dimension ceiling (pages are ≤ 8192 px).
pub const MAX_MASK_DIM: usize = 8192;

/// CORR-NEW-03: transform ops return the new mask PLUS the tiles the edit
/// dirtied, so Flutter can upload the changed pixels immediately.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct SelEditDto {
    pub mask: Option<SelMaskDto>,
    pub dirty: Vec<crate::stroke::DirtyTile>,
}

fn from_dto(d: &SelMaskDto) -> Option<SelMask> {
    let w = d.w as usize;
    let h = d.h as usize;
    // bounds + checked area BEFORE any allocation or indexing (32-bit safe)
    if w == 0 || h == 0 || w > MAX_MASK_DIM || h > MAX_MASK_DIM {
        return None;
    }
    let area = w.checked_mul(h)?;
    if d.data.len() != area {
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
    if w == 0 || h == 0 || w > MAX_MASK_DIM || h > MAX_MASK_DIM {
        return None;
    }
    let bytes = w.checked_mul(h).and_then(|px| px.checked_mul(4))?;
    if d.data.len() != bytes {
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

/// Open a page surface (alias of the unified surface registry).
#[frb]
pub fn page_open(width: u32, height: u32) -> u32 {
    crate::surface::surface_open(width, height)
}

/// Stamp one opaque pixel (test/UI ink).
#[frb]
pub fn page_stamp(
    page: u32,
    x: i32,
    y: i32,
    r: u8,
    g: u8,
    b: u8,
) -> Vec<crate::stroke::DirtyTile> {
    crate::surface::with_grid(page, |grid| {
        deposit(grid, x, y, r, g, b, 1.0, false);
        crate::stroke::drain_dirty(grid)
    })
    .unwrap_or_default()
}

/// Read one pixel (None outside the page); used by tests and overlays.
#[frb]
pub fn page_pixel(page: u32, x: i32, y: i32) -> Option<Vec<u8>> {
    crate::surface::with_grid_ro(page, |g| g.get_pixel(x, y))
        .flatten()
        .map(|p| p.to_vec())
}

/// Magic-select from a seed pixel.
#[frb]
pub fn sel_shape(
    page: u32,
    kind: String,
    x0: i32,
    y0: i32,
    x1: i32,
    y1: i32,
) -> Option<SelMaskDto> {
    if !crate::surface::has(page) {
        return None;
    }
    selection::shape_mask(&kind, x0, y0, x1, y1).map(|m| to_dto(&m))
}

#[frb]
pub fn sel_flood(page: u32, x: i32, y: i32, tolerance: i32, gap: i32) -> Option<SelMaskDto> {
    let opts = sketchist_core::selection::FloodOpts {
        tolerance: Some(tolerance),
        gap: Some(gap),
        ink_alpha: None,
    };
    crate::surface::with_grid_ro(page, |g| {
        selection::flood_select(g, x as f64, y as f64, &opts)
    })
    .flatten()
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
    crate::surface::with_grid_ro(page, |g| {
        from_dto(&mask).map(|m| clip_to_dto(&selection::extract_mask(g, &m)))
    })
    .flatten()
}

/// Erase every masked pixel (cut / Delete).
#[frb]
pub fn sel_erase(page: u32, mask: SelMaskDto) -> Vec<crate::stroke::DirtyTile> {
    crate::surface::with_grid(page, |grid| {
        if let Some(m) = from_dto(&mask) {
            selection::erase_mask(grid, &m);
        }
        crate::stroke::drain_dirty(grid)
    })
    .unwrap_or_default()
}

/// Paint masked ink flat, keeping alpha; returns the recolored count.
#[frb]
pub fn sel_recolor(
    page: u32,
    mask: SelMaskDto,
    r: u8,
    g: u8,
    b: u8,
) -> Vec<crate::stroke::DirtyTile> {
    crate::surface::with_grid(page, |grid| {
        if let Some(m) = from_dto(&mask) {
            selection::recolor_mask(grid, &m, [r, g, b]);
        }
        crate::stroke::drain_dirty(grid)
    })
    .unwrap_or_default()
}

/// Invert masked RGB; returns the count.
#[frb]
pub fn sel_invert(page: u32, mask: SelMaskDto) -> Vec<crate::stroke::DirtyTile> {
    crate::surface::with_grid(page, |grid| {
        if let Some(m) = from_dto(&mask) {
            selection::invert_mask(grid, &m);
        }
        crate::stroke::drain_dirty(grid)
    })
    .unwrap_or_default()
}

/// Flip masked ink h/v in place; returns the new mask.
#[frb]
pub fn sel_flip(page: u32, mask: SelMaskDto, horizontal: bool) -> Option<SelEditDto> {
    crate::surface::with_grid(page, |g| {
        from_dto(&mask).and_then(|m| {
            selection::flip_mask(
                g,
                &m,
                if horizontal { FlipAxis::H } else { FlipAxis::V },
            )
            .map(|nm| SelEditDto {
                mask: Some(to_dto(&nm)),
                dirty: crate::stroke::drain_dirty(g),
            })
        })
    })
    .flatten()
}

/// Rotate masked ink 90/180/270 clockwise about the bbox corner.
#[frb]
pub fn sel_rotate(page: u32, mask: SelMaskDto, deg: u32) -> Option<SelEditDto> {
    crate::surface::with_grid(page, |g| {
        from_dto(&mask)
            .and_then(|m| selection::rotate_mask(g, &m, deg))
            .map(|nm| SelEditDto {
                mask: Some(to_dto(&nm)),
                dirty: crate::stroke::drain_dirty(g),
            })
    })
    .flatten()
}

/// Stretch masked ink by (fx, fy).
#[frb]
pub fn sel_stretch(page: u32, mask: SelMaskDto, fx: f64, fy: f64) -> Option<SelEditDto> {
    crate::surface::with_grid(page, |g| {
        from_dto(&mask)
            .and_then(|m| selection::stretch_mask(g, &m, fx, fy))
            .map(|nm| SelEditDto {
                mask: Some(to_dto(&nm)),
                dirty: crate::stroke::drain_dirty(g),
            })
    })
    .flatten()
}

/// Paste a clip onto a page (cross-surface clipboard put).
#[frb]
pub fn sel_paste(
    page: u32,
    clip: ClipDto,
    dx: i32,
    dy: i32,
) -> Vec<crate::stroke::DirtyTile> {
    crate::surface::with_grid(page, |grid| {
        if let Some(c) = clip_from_dto(&clip) {
            selection::paste_clip(grid, &c, dx, dy);
        }
        crate::stroke::drain_dirty(grid)
    })
    .unwrap_or_default()
}

/// Close a page; returns false for an unknown handle.
#[frb]
pub fn page_close(page: u32) -> bool {
    crate::surface::surface_close(page)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dto_and_surface_guards_reject_oversized_inputs() {
        // SEC-NEW-02.3/02.4
        assert_eq!(crate::surface::surface_open(0, 100), 0);
        assert_eq!(crate::surface::surface_open(9000, 10), 0);
        let huge = SelMaskDto {
            ox: 0,
            oy: 0,
            w: 100000,
            h: 100000,
            data: vec![],
            edge: vec![],
        };
        assert!(sel_grow(huge, 1.0, None, None).is_none());
        let clip = ClipDto {
            data: vec![],
            width: 100000,
            height: 100000,
            ox: 0,
            oy: 0,
        };
        sel_paste(0, clip, 0, 0); // unknown page: must not panic
    }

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
        assert!(!sel_recolor(p, m.clone(), 255, 0, 0).is_empty());
        assert_eq!(page_pixel(p, 25, 50), Some(vec![255, 0, 0, 255]));
        assert!(!sel_invert(p, m.clone()).is_empty());
        assert_eq!(page_pixel(p, 25, 50), Some(vec![0, 255, 255, 255]));
        let m2 = sel_flip(p, m.clone(), true)
            .expect("flip")
            .mask
            .expect("flip mask");
        assert_eq!((m2.w, m2.h), (m.w, m.h));
        let (mw, mh) = (m.w, m.h);
        let m3 = sel_rotate(p, m, 90)
            .expect("rotate")
            .mask
            .expect("rotate mask");
        assert_eq!((m3.w, m3.h), (mh, mw));
        let p2 = l_page();
        let m4 = sel_flood(p2, 25, 50, 48, 6).unwrap();
        let mw4 = m4.w;
        let m5 = sel_stretch(p2, m4, 2.0, 1.0)
            .expect("stretch")
            .mask
            .expect("stretch mask");
        assert!(m5.w > mw4);
        page_close(p);
        page_close(p2);
    }

    #[test]
    fn mutating_selection_endpoints_return_dirty_tiles() {
        // CORR-NEW-03: erase/paste must hand the changed tiles back
        let p = l_page();
        page_stamp(p, 25, 25, 0, 0, 0);
        page_stamp(p, 30, 25, 0, 0, 0);
        let m = sel_flood(p, 25, 25, 48, 6).unwrap();
        let clip = sel_extract(p, m.clone()).expect("clip");
        assert!(!sel_erase(p, m.clone()).is_empty(), "erase dirties tiles");
        assert!(!sel_paste(p, clip, 10, 0).is_empty(), "paste dirties tiles");
        page_close(p);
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
    #[test]
    fn sel_shape_builds_masks_on_a_live_surface() {
        let p = page_open(64, 64);
        let rect = sel_shape(p, "rect".into(), 4, 4, 11, 11).unwrap();
        assert_eq!(rect.data.iter().filter(|d| **d == 1).count(), 64);
        let ell = sel_shape(p, "ellipse".into(), 0, 0, 8, 8).unwrap();
        assert_eq!(ell.data[0], 0);
        assert!(sel_shape(p, "blob".into(), 0, 0, 4, 4).is_none());
        // dead surface refused
        page_close(p);
        assert!(sel_shape(p, "rect".into(), 0, 0, 4, 4).is_none());
    }
}
