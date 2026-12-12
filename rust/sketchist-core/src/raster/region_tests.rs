//! Region-op parity tests ported from `lettering.test.ts` (clipboard rects).
use super::*;
use crate::raster::dab::deposit;
use crate::raster::{PageSize, TileGrid};

fn grid(w: usize, h: usize) -> TileGrid {
    TileGrid::new(PageSize { width: w as u32, height: h as u32 }, 64)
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

fn ink_count(data: &[u8]) -> usize {
    data.iter().skip(3).step_by(4).filter(|a| **a > 0).count()
}

#[test]
fn extract_then_blit_round_trips_pixels_between_grids() {
    let mut src = grid(200, 200);
    disk(&mut src, 100, 100, 15, [10, 20, 30]);
    let (clip, cw, ch) = extract_rect(&src, 80.0, 80.0, 40.0, 40.0);
    assert_eq!(cw, 40);
    assert_eq!(ch, 40);
    assert!(ink_count(&clip) > 50);

    let mut dst = grid(200, 200);
    let n = blit_raster(&mut dst, 20.0, 20.0, &clip, cw, ch, 1.0);
    assert!(n > 50);
    // pixels landed offset by (-60,-60) from the source dab center
    let p = dst.get_pixel(40, 40).unwrap();
    assert!(p[3] > 100);
    assert!(p[0] <= 20); // color preserved-ish (10,20,30 blended)
    assert_eq!(dst.get_pixel(100, 100).unwrap()[3], 0);
}

#[test]
fn blit_honors_opacity_and_clips_at_page_edges() {
    let mut src = grid(64, 64);
    src.set_pixel(10, 10, 255, 0, 0, 255);
    let (clip, cw, ch) = extract_rect(&src, 0.0, 0.0, 64.0, 64.0);
    let mut dst = grid(64, 64);
    blit_raster(&mut dst, 0.0, 0.0, &clip, cw, ch, 0.5);
    assert!(dst.get_pixel(10, 10).unwrap()[3] < 200); // ~half alpha
    // pasted partly off-page: only the in-page part lands, no panic
    let mut dst2 = grid(64, 64);
    blit_raster(&mut dst2, 50.0, 50.0, &clip, cw, ch, 1.0);
    assert!(dst2.get_pixel(60, 60).unwrap()[3] > 0);
}

#[test]
fn erase_rect_clears() {
    let mut g = grid(100, 100);
    disk(&mut g, 50, 50, 20, [0, 0, 0]);
    let before = (0..100)
        .flat_map(|y| (0..100).map(move |x| (x, y)))
        .filter(|&(x, y)| g.get_pixel(x, y).unwrap()[3] > 0)
        .count();
    erase_rect(&mut g, 25.0, 25.0, 50, 50);
    let after = (0..100)
        .flat_map(|y| (0..100).map(move |x| (x, y)))
        .filter(|&(x, y)| g.get_pixel(x, y).unwrap()[3] > 0)
        .count();
    assert!(after < before);
    assert_eq!(g.get_pixel(50, 50).unwrap()[3], 0);
}

#[test]
fn extract_rect_clips_to_the_page() {
    let g = grid(64, 64);
    let (_, w, h) = extract_rect(&g, 50.0, 50.0, 100.0, 100.0);
    assert_eq!(w, 14); // 64-50
    assert_eq!(h, 14);
    let (data, w2, h2) = extract_rect(&g, 100.0, 100.0, 10.0, 10.0);
    assert_eq!(w2, 0);
    assert_eq!(h2, 0);
    assert!(data.is_empty());
}