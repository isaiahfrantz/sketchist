//! Cell clipping of page paint — the golden rule both the TS compositor
//! (`apps/web/src/lib/compositor.ts`, ctx.clip path) and the Rust compositor
//! must match: pixels outside every `clip_overlying` cell are cleared.
use super::geometry::{point_in_polygon, shape_polygon, Box};
use super::types::Cell;

pub fn clip_rect_to_cells(
    rgba: &mut [u8],
    w: usize,
    h: usize,
    rect: Box,
    cells: &[Cell],
) {
    let polys: Vec<Vec<super::types::Pt>> = cells
        .iter()
        .filter(|c| c.clip_overlying)
        .map(|c| shape_polygon(&c.shape))
        .collect();
    if polys.is_empty() {
        return;
    }
    let x0 = (rect.x.max(0.0)).floor() as usize;
    let y0 = (rect.y.max(0.0)).floor() as usize;
    let x1 = (rect.x + rect.w).ceil().min(w as f64) as usize;
    let y1 = (rect.y + rect.h).ceil().min(h as f64) as usize;
    for y in y0..y1 {
        for x in x0..x1 {
            let p = super::types::Pt { x: x as f64 + 0.5, y: y as f64 + 0.5 };
            let inside = polys.iter().any(|poly| point_in_polygon(p, poly));
            if !inside {
                let idx = (y * w + x) * 4 + 3;
                if idx < rgba.len() {
                    rgba[idx] = 0;
                }
            }
        }
    }
}