use super::geometry::*;
use super::presets::*;
use super::types::*;
use crate::cells::types::{Pt, Rgb};

fn balloon() -> BalloonObject {
    make_balloon(100.0, 100.0, 200.0, 120.0)
}

fn approx(a: f64, b: f64, eps: f64) {
    assert!((a - b).abs() <= eps, "{a} vs {b}");
}

#[test]
fn ellipse_flattens_to_segments_on_the_ellipse() {
    let b = balloon();
    let poly = balloon_polygon(&b);
    assert_eq!(poly.len(), BALLOON_SEGMENTS);
    let (cx, cy, rx, ry) = (200.0, 160.0, 100.0, 60.0);
    for p in &poly {
        let n = ((p.x - cx) / rx).powi(2) + ((p.y - cy) / ry).powi(2);
        approx(n, 1.0, 1e-6);
    }
}

#[test]
fn rect_balloon_gives_four_corners() {
    let mut b = balloon();
    b.shape = BalloonShape::Rect;
    assert_eq!(
        balloon_polygon(&b),
        vec![
            Pt { x: 100.0, y: 100.0 },
            Pt { x: 300.0, y: 100.0 },
            Pt { x: 300.0, y: 220.0 },
            Pt { x: 100.0, y: 220.0 },
        ]
    );
}

#[test]
fn rotation_rotates_the_outline_about_the_center() {
    let mut b = balloon();
    b.rotation = std::f64::consts::FRAC_PI_2;
    let poly = balloon_polygon(&b);
    let mut x0 = f64::INFINITY;
    let mut x1 = f64::NEG_INFINITY;
    let mut y0 = f64::INFINITY;
    let mut y1 = f64::NEG_INFINITY;
    for p in &poly {
        x0 = x0.min(p.x);
        x1 = x1.max(p.x);
        y0 = y0.min(p.y);
        y1 = y1.max(p.y);
    }
    assert!(y1 - y0 > x1 - x0, "a 90deg-rotated wide ellipse is tall");
}

#[test]
fn point_in_balloon_respects_shape_and_rotation() {
    let b = balloon();
    assert!(point_in_balloon(Pt { x: 200.0, y: 160.0 }, &b));
    assert!(!point_in_balloon(Pt { x: 200.0, y: 95.0 }, &b));
    let mut rb = balloon();
    rb.shape = BalloonShape::Rect;
    assert!(point_in_balloon(Pt { x: 299.0, y: 119.0 }, &rb));
    let mut r = balloon();
    r.rotation = std::f64::consts::FRAC_PI_2;
    assert!(point_in_balloon(Pt { x: 200.0, y: 65.0 }, &r));
    assert!(!point_in_balloon(Pt { x: 200.0, y: 50.0 }, &r));
    assert!(point_in_balloon(Pt { x: 200.0, y: 160.0 }, &r));
}

#[test]
fn pointed_tail_reaches_anchor_and_is_deterministic() {
    let b = balloon();
    let tail = BalloonTail {
        anchor: Pt { x: 200.0, y: 400.0 },
        style: TailStyle::Pointed,
        curvature: 0.0,
        width: 40.0,
    };
    let line = &tail_polylines(&b, &tail)[0];
    assert!(line
        .iter()
        .any(|p| (p.x - 200.0).abs() < 1e-6 && (p.y - 400.0).abs() < 1e-6));
    assert_eq!(tail_polylines(&b, &tail), tail_polylines(&b, &tail));
}

#[test]
fn curvature_bends_the_middle_off_the_straight_path() {
    let b = balloon();
    let mk = |c: f64| {
        tail_polylines(
            &b,
            &BalloonTail {
                anchor: Pt { x: 400.0, y: 160.0 },
                style: TailStyle::Pointed,
                curvature: c,
                width: 40.0,
            },
        )[0]
        .clone()
    };
    let (mid_s, mid_b) = (mk(0.0)[1], mk(1.0)[1]);
    let d = ((mid_b.x - mid_s.x).powi(2) + (mid_b.y - mid_s.y).powi(2)).sqrt();
    assert!(d > 1.0);
}

#[test]
fn rounded_is_denser_thought_has_puffs_shout_zigzags() {
    let b = balloon();
    let pointed = BalloonTail {
        anchor: Pt { x: 200.0, y: 400.0 },
        style: TailStyle::Pointed,
        curvature: 0.0,
        width: 40.0,
    };
    let mut rounded = pointed;
    rounded.style = TailStyle::Rounded;
    assert!(tail_polylines(&b, &rounded)[0].len() > tail_polylines(&b, &pointed)[0].len());
    let mut thought = pointed;
    thought.style = TailStyle::Thought;
    assert_eq!(tail_polylines(&b, &thought).len(), 3); // triangle + 2 puffs
    let mut shout = pointed;
    shout.style = TailStyle::Shout;
    assert!(tail_polylines(&b, &shout)[0].len() > 10);
}

#[test]
fn tails_work_for_rect_balloons() {
    let mut r = balloon();
    r.shape = BalloonShape::Rect;
    let line = tail_polylines(
        &r,
        &BalloonTail {
            anchor: Pt { x: 200.0, y: 400.0 },
            style: TailStyle::Pointed,
            curvature: 0.0,
            width: 40.0,
        },
    )[0]
    .clone();
    assert_eq!(line.len(), 5);
}

#[test]
fn wrap_text_wraps_newlines_and_transforms() {
    let measure = |w: &str| -> f64 { (w.len() as f64) * 10.0 };
    let lines = wrap_text("hello brave new world", 100.0, &measure, None);
    assert_eq!(lines, vec!["hello", "brave new", "world"]);
    assert_eq!(wrap_text("a\n\nb", 1000.0, &measure, None), vec!["a", "", "b"]);
    let upper = |s: &str| -> String { s.to_uppercase() };
    let lines = wrap_text("hi", 100.0, &|w| measure(&w.to_uppercase()), Some(&upper));
    assert_eq!(lines, vec!["HI"]);
}

#[test]
fn fit_font_size_shrinks_until_the_block_fits() {
    let mut style = default_lettering("aaaa bbbb cccc dddd");
    style.font_size = 40.0;
    let measure_at = |w: &str, size: f64| -> f64 { (w.len() as f64) * size * 0.5 };
    let size = fit_font_size(&style, 100.0, 40.0, &measure_at, None, 10.0);
    assert!(size < 40.0);
    let lines = wrap_text(&style.content, 100.0, &|w| measure_at(w, size), None);
    assert!((lines.len() as f64) * size * 1.15 <= 40.0 + 1e-9);
}

#[test]
fn fit_font_size_never_goes_below_min() {
    let mut style = default_lettering(&"x".repeat(500));
    style.font_size = 40.0;
    let size = fit_font_size(
        &style,
        10.0,
        10.0,
        &|w: &str, s| (w.len() as f64) * s * 0.5,
        None,
        12.0,
    );
    assert_eq!(size, 12.0);
}

#[test]
fn factories_follow_the_spec() {
    let b = make_balloon(0.0, 0.0, 10.0, 10.0);
    assert_eq!(b.fill_mode, FillMode::Opaque);
    assert!(!b.contain_in_cell);
    assert!(b.text.all_caps);
    assert!(b.tail.is_none());
    let t = make_text(5.0, 5.0);
    assert_eq!(t.x, 5.0);
    assert_ne!(b.id, make_balloon(0.0, 0.0, 10.0, 10.0).id);
}

#[test]
fn bug10_tails_walk_without_a_jump_edge() {
    let b = balloon();
    let max_step = |pts: &[Pt]| -> f64 {
        let mut m: f64 = 0.0;
        for i in 0..pts.len() - 1 {
            let d = ((pts[i + 1].x - pts[i].x).powi(2) + (pts[i + 1].y - pts[i].y).powi(2)).sqrt();
            m = m.max(d);
        }
        m
    };
    for style in [TailStyle::Rounded, TailStyle::Shout] {
        let line = tail_polylines(
            &b,
            &BalloonTail {
                anchor: Pt { x: 100.0, y: 400.0 },
                style,
                curvature: 0.3,
                width: 24.0,
            },
        )[0]
        .clone();
        assert!(max_step(&line[..line.len() - 1]) < 40.0, "{style:?} jump edge");
    }
    let mut style = default_lettering("CRASH!");
    style.font_size = 40.0;
    let size = fit_font_size(
        &style,
        100.0,
        1000.0,
        &|w: &str, s| (w.len() as f64) * s * 0.6,
        None,
        10.0,
    );
    assert!((20.0..=28.0).contains(&size), "fitFontSize width: {size}");
}

#[test]
fn presets_are_pure_generators() {
    let base = default_lettering("boom");
    let snapshot = format!("{:?}", base);
    for p in LETTERING_PRESETS.iter() {
        let _out = (p.apply)(&base);
        assert_eq!(format!("{:?}", base), snapshot, "preset {} mutated base", p.id);
    }
    let mut zap = default_lettering("zap");
    zap.font_size = 40.0;
    let out = (get_preset("sfx").unwrap().apply)(&zap);
    assert!(out.bold && out.all_caps);
    assert!(out.font_size > zap.font_size);
    assert_eq!(out.outline, Some(Rgb { r: 255, g: 255, b: 255 }));
    assert!(out.outline_width > 0.0);

    let mut styled = default_lettering("x");
    styled.bold = true;
    styled.outline = Some(Rgb { r: 1, g: 2, b: 3 });
    styled.outline_width = 5.0;
    let plain_out = (get_preset("plain").unwrap().apply)(&styled);
    assert!(!plain_out.bold && plain_out.outline.is_none());
    let oo = (get_preset("outline-only").unwrap().apply)(&styled);
    assert_eq!(oo.color, Rgb { r: 255, g: 255, b: 255 });
    assert_eq!(oo.outline, Some(Rgb { r: 16, g: 16, b: 20 }));
    assert!(get_preset("nope").is_none());
}