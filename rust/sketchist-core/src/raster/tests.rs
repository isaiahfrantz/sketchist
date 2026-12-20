//! M2a regression lock — ports the deterministic assertions of the TS raster
//! suites (`tileGrid.test.ts`, `raster.test.ts`, `tools.test.ts`) to cargo.
use super::dab::{flood_fill, hash01, ribbon_dab, smudge_dab, spray_dab, stamp_dab, stamp_image_dab, Rgba, StampMask};
use super::stroke::{render_stroke, samples_to_dabs, IncrementalDabber};
use super::tool::{DabRenderer, ToolSpec};
use super::{PageSize, TileGrid};
use crate::input::StylusSample;

fn grid() -> TileGrid {
    TileGrid::new(PageSize { width: 520, height: 520 }, 256)
}

fn sample(x: f64, y: f64, t: f64, pressure: f64) -> StylusSample {
    StylusSample {
        x,
        y,
        t,
        pressure,
        tilt_x: 0.0,
        tilt_y: 0.0,
        altitude_angle: None,
        azimuth_angle: None,
        twist: None,
        pointer_type: crate::input::PointerType::Pen,
        buttons: 0,
        is_primary: true,
    }
}

/// Clone helper (ToolSpec is Copy-free by design; tests need owned copies).
fn clone_spec(t: &ToolSpec) -> ToolSpec {
    ToolSpec {
        paints: true,
        id: t.id,
        name: t.name,
        pack: t.pack,
        renderer: t.renderer,
        color: t.color,
        base_size: t.base_size,
        spacing: t.spacing,
        texture_jitter: t.texture_jitter,
        dynamics: t.dynamics,
        smoothing: t.smoothing,
        fill_tolerance: t.fill_tolerance,
        fill_contiguous: t.fill_contiguous,
        spray: t.spray,
        ribbon: t.ribbon,
    }
}

fn pen() -> ToolSpec {
    super::tool::CORE_PACK
        .iter()
        .find(|t| t.id == "core.pen")
        .map(clone_spec)
        .unwrap()
}

fn solid(color: (u8, u8, u8), base: f64) -> ToolSpec {
    ToolSpec {
        paints: true,
        id: "test.solid",
        name: "test",
        pack: "test",
        renderer: DabRenderer::Solid,
        color,
        base_size: base,
        spacing: 0.1,
        texture_jitter: 0.0,
        dynamics: super::tool::DynamicsMapping {
            size: (1.0, 1.0),
            opacity: (1.0, 1.0),
            velocity_taper: None,
        },
        smoothing: 0.0,
        fill_tolerance: 32.0,
        fill_contiguous: true,
        spray: None,
        ribbon: None,
    }
}

#[test]
fn tile_grid_pixel_roundtrip_and_clipping() {
    let mut g = grid();
    assert_eq!(g.get_pixel(0, 0), Some([0, 0, 0, 0]));
    g.set_pixel(300, 260, 10, 20, 30, 255);
    assert_eq!(g.get_pixel(300, 260), Some([10, 20, 30, 255]));
    g.set_pixel(-1, 0, 255, 255, 255, 255);
    g.set_pixel(520, 0, 255, 255, 255, 255);
    assert_eq!(g.get_pixel(-1, 0), None);
    assert_eq!(g.get_pixel(520, 0), None);
    // seam: both tiles of the 256 boundary keep their own pixels
    g.set_pixel(255, 255, 1, 1, 1, 255);
    g.set_pixel(256, 256, 2, 2, 2, 255);
    assert_eq!(g.get_pixel(255, 255), Some([1, 1, 1, 255]));
    assert_eq!(g.get_pixel(256, 256), Some([2, 2, 2, 255]));
}

#[test]
fn tile_grid_dirty_keys_insertion_order_and_batch_restore() {
    let mut g = grid();
    g.set_pixel(10, 10, 1, 0, 0, 255);
    g.set_pixel(300, 300, 0, 1, 0, 255);
    let dirty = g.take_dirty();
    assert_eq!(dirty, vec!["0,0".to_string(), "1,1".to_string()]);
    assert!(g.take_dirty().is_empty());
    g.begin_batch();
    g.set_pixel(10, 10, 9, 9, 9, 255);
    let (before, keys) = g.end_batch().unwrap();
    assert_eq!(keys, vec!["0,0".to_string()]);
    // before-image is the WHOLE tile: pixel (10,10) lives at tile offset 10280
    assert_eq!(&before["0,0"][10280..10284], &[1, 0, 0, 255]);
    g.restore_tiles(&before);
    assert_eq!(g.get_pixel(10, 10), Some([1, 0, 0, 255]));
}

#[test]
fn blend_pixel_is_bit_identical_to_reference_deposit_math() {
    // reference = the pre-PERF-04 getPixel+setPixel math, verbatim
    let mut a = grid();
    let mut b = grid();
    let paint = |g: &mut TileGrid, x: i32, y: i32, c: (u8, u8, u8), al: f64, er: bool| {
        if al <= 0.001 {
            return;
        }
        let cur = g.get_pixel(x, y).unwrap_or([0, 0, 0, 0]);
        let da = cur[3] as f64 / 255.0;
        if er {
            let nv = (da * (1.0 - al) * 255.0 + 0.5).floor() as u8;
            g.set_pixel(x, y, cur[0], cur[1], cur[2], nv);
        } else {
            let na = al + da * (1.0 - al);
            let inv = if na == 0.0 { 1.0 } else { na };
            let f = |s: f64, d: f64| ((s * al + d * da * (1.0 - al)) / inv + 0.5).floor() as u8;
            g.set_pixel(
                x,
                y,
                f(c.0 as f64, cur[0] as f64),
                f(c.1 as f64, cur[1] as f64),
                f(c.2 as f64, cur[2] as f64),
                (na * 255.0 + 0.5).floor() as u8,
            );
        }
    };
    for x in 100..400 {
        let al = 0.2 + 0.6 * ((x % 13) as f64 / 13.0);
        a.blend_pixel(x, 250, 200, 90, 40, al, false);
        paint(&mut b, x, 250, (200, 90, 40), al, false);
    }
    for x in 240..270 {
        a.blend_pixel(x, 250, 0, 0, 0, 0.4, true);
        paint(&mut b, x, 250, (0, 0, 0), 0.4, true);
    }
    let mut ba = vec![0u8; 520 * 520 * 4];
    let mut bb = vec![0u8; 520 * 520 * 4];
    a.copy_tiles_into(&mut ba, 520);
    b.copy_tiles_into(&mut bb, 520);
    assert_eq!(ba, bb, "blend_pixel diverged from reference deposit math");
}

#[test]
fn hash01_is_deterministic_and_in_range() {
    for (x, y) in [(0.0, 0.0), (3.7, -2.1), (255.5, 256.5), (1024.0, 3.0)] {
        let v1 = hash01(x, y, 42);
        let v2 = hash01(x, y, 42);
        assert_eq!(v1, v2);
        assert!((0.0..1.0).contains(&v1));
    }
    assert_ne!(hash01(0.0, 0.0, 1), hash01(0.0, 0.0, 2));
}

#[test]
fn stamp_dab_core_falloff_jitter_eraser() {
    let c = Rgba { r: 200, g: 10, b: 10, a: 1.0 };
    let mut g = grid();
    stamp_dab(&mut g, 100.0, 100.0, 6.0, c, 1.0, false, 0.0, 0);
    assert_eq!(g.get_pixel(100, 100), Some([200, 10, 10, 255]));
    let rim = g.get_pixel(105, 100).unwrap_or([0, 0, 0, 0]);
    assert!(rim[3] > 0 && rim[3] < 255, "rim must fall off: {rim:?}");
    let mut g2 = grid();
    stamp_dab(&mut g2, 100.0, 100.0, 6.0, c, 1.0, false, 1.0, 7);
    assert_eq!(g2.get_pixel(100, 100), Some([0, 0, 0, 0]));
    let mut g3 = grid();
    stamp_dab(&mut g3, 50.0, 50.0, 8.0, c, 1.0, false, 0.0, 0);
    let before = g3.get_pixel(50, 50).unwrap();
    stamp_dab(&mut g3, 50.0, 50.0, 8.0, c, 1.0, true, 0.0, 0);
    let after = g3.get_pixel(50, 50).unwrap();
    // destination-out only scales alpha; rgb is kept (straight alpha)
    assert_eq!(after[3], 0);
    assert_eq!((after[0], after[1], after[2]), (before[0], before[1], before[2]));
}

#[test]
fn spray_dab_is_deterministic_per_seed() {
    let c = Rgba { r: 9, g: 9, b: 9, a: 1.0 };
    let mut a = grid();
    let mut b = grid();
    let mut d = grid();
    spray_dab(&mut a, 120.0, 120.0, 10.0, c, 0.8, 5, 0.3, 26, false);
    spray_dab(&mut b, 120.0, 120.0, 10.0, c, 0.8, 5, 0.3, 26, false);
    spray_dab(&mut d, 120.0, 120.0, 10.0, c, 0.8, 6, 0.3, 26, false);
    let mut ba = vec![0u8; 520 * 520 * 4];
    let mut bb = vec![0u8; 520 * 520 * 4];
    let mut bd = vec![0u8; 520 * 520 * 4];
    a.copy_tiles_into(&mut ba, 520);
    b.copy_tiles_into(&mut bb, 520);
    d.copy_tiles_into(&mut bd, 520);
    assert_eq!(ba, bb, "same seed must reproduce");
    assert_ne!(ba, bd, "different seed must differ");
}

#[test]
fn ribbon_dab_is_stretched_along_angle() {
    let c = Rgba { r: 1, g: 2, b: 3, a: 1.0 };
    let mut g = grid();
    ribbon_dab(&mut g, 200.0, 200.0, 5.0, 0.0, c, 1.0, 3.0, false);
    let mut xs = 0;
    let mut ys = 0;
    for dx in -20..=20 {
        if g.get_pixel(200 + dx, 200).map(|p| p[3]).unwrap_or(0) > 0 {
            xs += 1;
        }
        if g.get_pixel(200, 200 + dx).map(|p| p[3]).unwrap_or(0) > 0 {
            ys += 1;
        }
    }
    assert!(xs > ys, "ribbon must stretch along its angle: xs={xs} ys={ys}");
}

#[test]
fn stamp_image_dab_blits_mask_scaled() {
    let mask = StampMask {
        width: 2,
        height: 2,
        data: vec![255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 128],
    };
    let mut g = grid();
    stamp_image_dab(&mut g, 100.0, 100.0, 5.0, &mask, 1.0, false);
    assert_eq!(g.get_pixel(97, 97).map(|p| p[0]), Some(255));
    assert!(g.get_pixel(100, 100).map(|p| p[3]).unwrap_or(0) > 0);
}

#[test]
fn smudge_dab_moves_pixels_toward_target() {
    let mut g = grid();
    let c = Rgba { r: 70, g: 70, b: 70, a: 1.0 };
    stamp_dab(&mut g, 100.0, 100.0, 6.0, c, 1.0, false, 0.0, 0);
    smudge_dab(&mut g, 100.0, 100.0, 130.0, 100.0, 6.0, 1.0);
    let dst = g.get_pixel(130, 100).unwrap_or([0, 0, 0, 0]);
    assert!(dst[3] > 0 && dst[0] > 0, "smudge must move ink: {dst:?}");
}

#[test]
fn flood_fill_contiguous_global_and_region() {
    let mut g = grid();
    for x in 50..150 {
        g.set_pixel(x, 50, 0, 0, 0, 255);
        g.set_pixel(x, 150, 0, 0, 0, 255);
    }
    for y in 50..150 {
        g.set_pixel(50, y, 0, 0, 0, 255);
        g.set_pixel(150, y, 0, 0, 0, 255);
    }
    let fill = Rgba { r: 255, g: 0, b: 0, a: 1.0 };
    let n = flood_fill(&mut g, 100.0, 100.0, fill, 32.0, true, None);
    assert_eq!(n, 99 * 99, "contiguous fill stops at walls");
    assert_eq!(g.get_pixel(200, 200), Some([0, 0, 0, 0]));
    let n2 = flood_fill(&mut g, 200.0, 200.0, Rgba { r: 0, g: 255, b: 0, a: 1.0 }, 32.0, false, None);
    assert!(n2 > 99 * 99);
    let mut g3 = grid();
    for y in 0..20 {
        g3.set_pixel(19, y, 0, 0, 0, 255); // wall inside the region stops the fill
    }
    let n3 = flood_fill(&mut g3, 10.0, 10.0, fill, 32.0, true, Some(&|x, y| x < 20.0 && y < 20.0));
    assert!(n3 > 0 && n3 < 400);
    assert_eq!(g3.get_pixel(30, 10), Some([0, 0, 0, 0]));
}

#[test]
fn samples_to_dabs_spacing_carry_and_parity() {
    let spec = pen();
    let spacing = spec.spacing_for();
    assert!(spacing > 0.0);
    let mut long = Vec::new();
    for i in 0..40 {
        long.push(sample(10.0 + i as f64 * 5.0, 10.0, i as f64 * 16.0, 0.8));
    }
    let dabs = samples_to_dabs(&spec, &long, false); // parity target: live path (no tip)
    let expected = (195.0 / spacing).floor() as usize + 2;
    assert!(
        (dabs.len() as i64 - expected as i64).abs() <= 1,
        "dabs={} expected~{expected}",
        dabs.len()
    );
    assert_eq!(dabs[0].angle, None, "first dab carries no angle (BUG-19.5)");
    let tipped = samples_to_dabs(&spec, &long, true);
    assert_eq!(tipped.len(), dabs.len() + 1, "final tip adds one dab");
    assert!(tipped[tipped.len() - 1].angle.is_some(), "closing tip carries the angle");
    // incremental parity: same samples streamed == one-shot (final tip)
    let mut inc = IncrementalDabber::new(clone_spec(&spec));
    let mut streamed: Vec<super::stroke::Dab> = Vec::new();
    for s in &long {
        streamed.extend(inc.push(*s));
    }
    assert_eq!(streamed.len(), dabs.len(), "incremental must match one-shot");
    for (a, b) in streamed.iter().zip(dabs.iter()) {
        assert!((a.x - b.x).abs() < 1e-9 && (a.radius - b.radius).abs() < 1e-9);
    }
}

#[test]
fn render_stroke_paints_eraser_clears_and_fill_floods() {
    let spec = solid((16, 16, 20), 6.0);
    let mut g = grid();
    let samples = vec![
        sample(60.0, 60.0, 0.0, 1.0),
        sample(200.0, 60.0, 32.0, 1.0),
        sample(340.0, 60.0, 64.0, 1.0),
    ];
    let (dabs, dirty) = render_stroke(&mut g, &spec, &samples, None);
    assert!(dabs >= 2);
    assert!(!dirty.is_empty());
    assert!(g.get_pixel(200, 60).map(|p| p[3]).unwrap_or(0) > 0);
    let mut er = solid((0, 0, 0), 6.0);
    er.renderer = DabRenderer::Eraser;
    render_stroke(&mut g, &er, &samples, None);
    // destination-out scales alpha only; rgb bytes survive
    assert_eq!(g.get_pixel(200, 60).map(|p| p[3]), Some(0));
    let mut g2 = grid();
    for x in 50..150 {
        g2.set_pixel(x, 50, 0, 0, 0, 255);
        g2.set_pixel(x, 150, 0, 0, 0, 255);
    }
    for y in 50..150 {
        g2.set_pixel(50, y, 0, 0, 0, 255);
        g2.set_pixel(150, y, 0, 0, 0, 255);
    }
    let mut fill = solid((120, 180, 230), 0.0);
    fill.renderer = DabRenderer::Fill;
    let (n, _) = render_stroke(&mut g2, &fill, &[sample(100.0, 100.0, 0.0, 0.5)], None);
    assert_eq!(n, 99 * 99);
    assert_eq!(g2.get_pixel(100, 100), Some([120, 180, 230, 255]));
}

#[test]
fn tool_dynamics_sentinel_taper_and_spacing() {
    let spec = pen();
    let mid = spec.size_for(0.5, 0.0);
    let (smin, smax) = spec.dynamics.size;
    assert!((mid - (smin + (smax - smin) * 0.5)).abs() < 1e-12);
    let fast = spec.size_for(1.0, 100.0);
    let (start, min) = spec.dynamics.velocity_taper.unwrap();
    assert!(fast >= min);
    assert!(fast < spec.size_for(1.0, 0.0));
    assert!(start > 0.0);
    assert!((spec.opacity_for(-1.0) - spec.dynamics.opacity.0).abs() < 1e-12);
    assert!((spec.opacity_for(2.0) - spec.dynamics.opacity.1).abs() < 1e-12);
    let frac = spec.spacing_for();
    assert!((frac - spec.base_size * 2.0 * spec.spacing).abs() < 1e-9);
    let mut abs = clone_spec(&spec);
    abs.spacing = 3.0;
    assert!((abs.spacing_for() - 3.0).abs() < 1e-12);
}

#[test]
fn restore_tiles_returns_unallocated_tiles_to_transparent() {
    // BUG-RUST-03a: batching over a fresh grid captured a 0-byte before-image
    let mut g = TileGrid::new(PageSize { width: 64, height: 64 }, 64);
    g.begin_batch();
    g.set_pixel(3, 3, 10, 10, 10, 255);
    let (snap, _) = g.end_batch().unwrap();
    g.set_pixel(3, 3, 9, 9, 9, 255); // tile now allocated
    let keys = g.restore_tiles(&snap);
    assert_eq!(keys.len(), 1);
    assert_eq!(g.get_pixel(3, 3).map(|p| p[3]), Some(0));
}

#[test]
fn restore_tiles_rejects_hostile_history_keys() {
    // Security review H1 (2026-12-19): keys in a page's history.json are
    // attacker-supplied. Pre-fix: "999,0" panicked flat[idx] on Undo;
    // near-usize::MAX keys wrapped idx() onto a real tile; malformed keys
    // aliased to tile (0,0) via the tile_index fallback.
    let mut g = TileGrid::new(PageSize { width: 300, height: 300 }, 256); // 2x2
    g.set_pixel(5, 5, 1, 1, 1, 255); // allocate tile (0,0) with a marker
    let n = (256 * 256 * 4) as usize;
    let mut snap: std::collections::HashMap<String, Vec<u8>> =
        std::collections::HashMap::new();
    snap.insert("999,0".to_string(), vec![7u8; n]);
    snap.insert(format!("{},{}", usize::MAX, usize::MAX), vec![7u8; n]);
    snap.insert("bogus".to_string(), vec![9u8; n]);
    snap.insert(String::new(), vec![9u8; n]);
    snap.insert("3,1".to_string(), Vec::new()); // out of bounds, unallocated
    snap.insert("1,1".to_string(), vec![3u8; n]); // the only legitimate key
    let keys = g.restore_tiles(&snap);
    assert_eq!(keys, vec!["1,1".to_string()]);
    // Tile (0,0) never aliased by the malformed/hostile entries…
    assert_eq!(g.get_pixel(5, 5).map(|p| [p[0], p[1], p[2]]), Some([1, 1, 1]));
    // …and the valid entry restored exactly.
    assert_eq!(g.get_pixel(260, 260).map(|p| p[0]), Some(3));
}
