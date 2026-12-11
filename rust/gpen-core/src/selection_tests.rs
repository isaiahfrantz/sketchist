//! Parity tests ported from `packages/engine/test/selection.test.ts` (M4).
use super::*;
use crate::raster::dab::deposit;
use crate::raster::{PageSize, TileGrid};

#[test]
fn stretch_and_grow_reject_non_finite_and_huge_inputs() {
    // SEC-NEW-02.2: no panic, no OOM, mask preserved on reject
    let mut g = grid(64, 64);
    deposit(&mut g, 10, 10, 255, 0, 0, 1.0, false);
    let m = SelMask {
        ox: 8,
        oy: 8,
        w: 8,
        h: 8,
        data: vec![1u8; 64],
        edge: Vec::new(),
    };
    let a = stretch_mask(&mut g, &m, f64::NAN, 1.0).unwrap();
    assert_eq!((a.w, a.h), (8, 8));
    let b = stretch_mask(&mut g, &m, 1e15, 1.0).unwrap();
    assert_eq!((b.w, b.h), (8, 8));
    let c = grow_mask(&m, f64::INFINITY, None).unwrap();
    assert_eq!((c.w, c.h), (8, 8));
    let d = grow_mask(&m, 64.0, None).unwrap();
    assert!(d.w > 8, "finite radius still grows");
}

fn grid(w: usize, h: usize) -> TileGrid {
    TileGrid::new(PageSize { width: w as u32, height: h as u32 }, 256)
}

fn disk(g: &mut TileGrid, cx: i32, cy: i32, r: i32, rgb: [u8; 3]) {
    for dy in -r..=r {
        for dx in -r..=r {
            if dx * dx + dy * dy <= r * r {
                deposit(g, cx + dx, cy + dy, rgb[0], rgb[1], rgb[2], 1.0, false);
            }
        }
    }
}

fn count(m: &SelMask) -> usize {
    m.data.iter().filter(|v| **v != 0).count()
}

fn at(m: &SelMask, x: i32, y: i32) -> u8 {
    m_at(m, x, y)
}

fn alpha(g: &TileGrid, x: i32, y: i32) -> u8 {
    g.get_pixel(x, y).map(|p| p[3]).unwrap_or(0)
}

/// Asymmetric mark: horizontal run (20..30, y=50) + tail UP from its right
/// end (x=30, y=40..50) — flip/rotate results are unambiguous.
fn l_shape() -> TileGrid {
    let mut g = grid(200, 120);
    for x in 20..=30 {
        g.set_pixel(x, 50, 0, 0, 0, 255);
    }
    for y in 40..=50 {
        g.set_pixel(30, y, 0, 0, 0, 255);
    }
    g
}

#[test]
fn flood_selects_only_the_clicked_blob() {
    let mut g = grid(200, 120);
    disk(&mut g, 40, 40, 8, [30, 30, 30]);
    disk(&mut g, 150, 40, 8, [30, 30, 30]);
    let m = flood_select(&g, 40.0, 40.0, &FloodOpts::default()).unwrap();
    assert!(count(&m) > 50);
    assert_eq!(at(&m, 40, 40), 1);
    assert_eq!(at(&m, 150, 40), 0);
}

#[test]
fn flood_returns_null_on_empty_paper() {
    let g = grid(200, 120);
    assert!(flood_select(&g, 10.0, 10.0, &FloodOpts::default()).is_none());
}

#[test]
fn flood_bridges_near_touching_strokes_but_not_far_ones() {
    let mut near = grid(200, 120);
    disk(&mut near, 40, 40, 6, [30, 30, 30]);
    disk(&mut near, 54, 40, 6, [30, 30, 30]); // ~2px edge gap
    let mn = flood_select(&near, 40.0, 40.0, &FloodOpts::default()).unwrap();
    assert_eq!(at(&mn, 54, 40), 1, "the second stroke joined");
    let mut far = grid(200, 120);
    disk(&mut far, 40, 40, 6, [30, 30, 30]);
    disk(&mut far, 120, 40, 6, [30, 30, 30]);
    let mf = flood_select(&far, 40.0, 40.0, &FloodOpts::default()).unwrap();
    assert_eq!(at(&mf, 120, 40), 0);
}

#[test]
fn flood_keeps_different_colours_separate() {
    let mut g = grid(200, 120);
    disk(&mut g, 40, 40, 8, [30, 30, 30]);
    disk(&mut g, 52, 40, 8, [200, 20, 20]); // touching, red
    let m = flood_select(&g, 40.0, 40.0, &FloodOpts::default()).unwrap();
    assert_eq!(at(&m, 60, 40), 0, "red centre not selected from dark seed");
}

#[test]
fn grow_dilates_and_shrink_erodes_within_bounds() {
    let mut g = grid(200, 120);
    disk(&mut g, 40, 40, 8, [30, 30, 30]);
    let m = flood_select(&g, 40.0, 40.0, &FloodOpts::default()).unwrap();
    let grown = grow_mask(&m, 3.0, None).unwrap();
    assert!(count(&grown) > count(&m));
    // grow keeps the ink's page position (§6.38 scratch-offset bug)
    assert_eq!(at(&grown, 40, 40), 1);
    assert!(grown.ox <= m.ox);
    assert!(grown.ox >= m.ox - 3);
    assert_eq!(grown.w, m.w + 6);
    let shrunk = shrink_mask(&m, 2).unwrap();
    assert!(count(&shrunk) < count(&m));
    assert!(shrunk.ox >= m.ox);
    assert!(shrunk.ox + shrunk.w as i32 <= m.ox + m.w as i32);
    assert_eq!(at(&shrunk, 40, 40), 1);
    // a 1px mark erodes away entirely
    let mut thin = grid(200, 120);
    thin.set_pixel(50, 50, 30, 30, 30, 255);
    let mt = flood_select(&thin, 50.0, 50.0, &FloodOpts::default()).unwrap();
    assert!(shrink_mask(&mt, 2).is_none());
}

#[test]
fn extract_and_erase_round_trip_the_masked_ink() {
    let g = l_shape();
    let m = flood_select(&g, 25.0, 50.0, &FloodOpts::default()).unwrap();
    let clip = extract_mask(&g, &m);
    assert_eq!(clip.width, 11);
    assert_eq!(clip.height, 11);
    let mut g = g;
    erase_mask(&mut g, &m);
    assert_eq!(alpha(&g, 25, 50), 0);
    assert_eq!(alpha(&g, 30, 42), 0);
}

#[test]
fn recolor_keeps_alpha_and_invert_flips_rgb() {
    let g = l_shape();
    let m = flood_select(&g, 25.0, 50.0, &FloodOpts::default()).unwrap();
    let mut g = g;
    assert!(recolor_mask(&mut g, &m, [255, 0, 0]) > 0);
    assert_eq!(g.get_pixel(25, 50), Some([255, 0, 0, 255]));
    assert!(invert_mask(&mut g, &m) > 0);
    assert_eq!(g.get_pixel(25, 50), Some([0, 255, 255, 255]));
}

#[test]
fn flip_h_mirrors_the_object_in_place() {
    let g = l_shape();
    let m = flood_select(&g, 25.0, 50.0, &FloodOpts::default()).unwrap();
    let mut g = g;
    let m2 = flip_mask(&mut g, &m, FlipAxis::H).unwrap();
    assert_eq!(alpha(&g, 30, 42), 0, "tail left the right end");
    assert_eq!(alpha(&g, 20, 42), 255, "tail moved to the left end");
    assert_eq!(at(&m2, 20, 42), 1);
}

#[test]
fn rotate_90_turns_run_vertical_and_tail_horizontal() {
    let g = l_shape();
    let m = flood_select(&g, 25.0, 50.0, &FloodOpts::default()).unwrap();
    assert_eq!(alpha(&g, 20, 45), 0, "blank before the rotate");
    let mut g = g;
    let m2 = rotate_mask(&mut g, &m, 90).unwrap();
    assert_eq!((m2.w, m2.h), (m.h, m.w));
    assert_eq!(alpha(&g, 30, 42), 0, "tail moved off the right end");
    assert_eq!(alpha(&g, 20, 45), 255, "run became a vertical line");
}

#[test]
fn stretch_widens_the_object() {
    let g = l_shape();
    let m = flood_select(&g, 25.0, 50.0, &FloodOpts::default()).unwrap();
    let mut g = g;
    let m2 = stretch_mask(&mut g, &m, 2.0, 1.0).unwrap();
    assert!(m2.w > m.w);
    assert_eq!(m2.h, m.h);
}

#[test]
fn bug04_bounded_gap_bridging() {
    let mut g = grid(400, 400);
    for y in 100..=110 {
        g.set_pixel(100, y, 10, 10, 10, 255); // stroke A
    }
    for y in 114..=320 {
        g.set_pixel(100, y, 10, 10, 10, 255); // stroke B (4px gap)
    }
    g.set_pixel(200, 100, 10, 10, 10, 255); // unrelated C
    let opts = FloodOpts { gap: Some(6), ..Default::default() };
    let m = flood_select(&g, 100.0, 105.0, &opts).unwrap();
    assert_eq!(at(&m, 100, 105), 1); // A
    assert_eq!(at(&m, 100, 200), 1); // B joined via the 4px gap
    assert_eq!(at(&m, 100, 320), 1);
    assert_eq!(at(&m, 200, 100), 0, "C stays out (100px of empty paper)");
}

#[test]
fn bug11_grow_mask_stays_on_page() {
    let mut g = grid(200, 200);
    g.set_pixel(1, 1, 10, 10, 10, 255);
    let opts = FloodOpts { gap: Some(0), ..Default::default() };
    let m = flood_select(&g, 1.0, 1.0, &opts).unwrap();
    let bounds = (200usize, 200usize);
    let grown = grow_mask(&m, 4.0, Some(bounds)).unwrap();
    // 1px at (1,1) grown by 4: scratch 9x9 starting at -3 → clipped to 0..5
    assert_eq!(grown.ox, 0);
    assert_eq!(grown.oy, 0);
    assert_eq!(grown.w, 6);
    assert_eq!(grown.h, 6);
    // opposite corner clamps at 194..199
    g.set_pixel(198, 198, 10, 10, 10, 255);
    let m2 = flood_select(&g, 198.0, 198.0, &opts).unwrap();
    let grown2 = grow_mask(&m2, 4.0, Some(bounds)).unwrap();
    assert_eq!(grown2.ox, 194);
    assert_eq!(grown2.oy, 194);
    assert_eq!(grown2.w, 6);
    assert_eq!(grown2.h, 6);
    // without bounds the origin is still never negative
    let grown3 = grow_mask(&m, 4.0, None).unwrap();
    assert!(grown3.ox >= 0);
    assert!(grown3.oy >= 0);
    for e in &grown.edge {
        assert!(((e >> 16) as i32) < 100);
        assert!(((e & 0xffff) as i32) < 100);
    }
}

#[test]
fn paste_clip_moves_ink_between_surfaces() {
    let g = l_shape();
    let m = flood_select(&g, 25.0, 50.0, &FloodOpts::default()).unwrap();
    let clip = extract_mask(&g, &m);
    let mut dst = grid(200, 200);
    paste_clip(&mut dst, &clip, 100, 100);
    // clip origin (20,40) + paste delta; (20,50) is a run pixel → (120,150)
    assert!(alpha(&dst, 120, 150) > 200);
    assert_eq!(alpha(&dst, 190, 190), 0);
    // source surface untouched by the paste
    assert_eq!(alpha(&g, 25, 50), 255);
}

#[test]
fn rotate_rejects_invalid_degrees_without_panicking() {
    let mut g = grid(64, 64);
    g.set_pixel(5, 5, 0, 0, 0, 255);
    let m = flood_select(&g, 5.0, 5.0, &FloodOpts::default()).unwrap();
    assert!(rotate_mask(&mut g, &m, 45).is_none());
    assert!(rotate_mask(&mut g, &m, 90).is_some());
}

#[test]
fn paste_keeps_alpha_one_pixels() {
    // BUG-RUST-04: alpha==1 (1/255 = 0.00392) must survive the blit gate
    let clip = Clip {
        data: vec![128, 64, 32, 1],
        width: 1,
        height: 1,
        ox: 0,
        oy: 0,
    };
    let mut dst = grid(8, 8);
    paste_clip(&mut dst, &clip, 2, 2);
    assert!(dst.get_pixel(2, 2).unwrap()[3] > 0);
}
#[test]
fn shape_mask_rect_and_ellipse() {
    let m = shape_mask("rect", 0, 0, 3, 3).unwrap();
    assert_eq!(m.data.iter().filter(|d| **d == 1).count(), 16);
    assert!(!m.edge.is_empty(), "rect boundary feeds the ants overlay");
    let e = shape_mask("ellipse", 0, 0, 4, 4).unwrap();
    assert_eq!(e.data[(2 * e.w) + 2], 1, "center selected");
    assert_eq!(e.data[0], 0, "corner not selected");
    assert!(shape_mask("blob", 0, 0, 1, 1).is_none(), "unknown kind refused");
    assert!(shape_mask("rect", 0, 0, 0, 0).is_some(), "single pixel ok");
}
