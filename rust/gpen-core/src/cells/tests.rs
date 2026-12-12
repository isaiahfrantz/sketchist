//! Parity tests ported from `packages/engine/test/cells.test.ts` and
//! `cellsClip.test.ts` (M3a gate: cargo geometry tests vs TS).
use super::clip::clip_rect_to_cells;
use super::geometry::*;
use super::linestyles::border_polylines;
use super::repeat::*;
use super::templates::*;
use super::types::*;

fn pt(x: f64, y: f64) -> Pt {
    Pt { x, y }
}

fn rect(x0: f64, y0: f64, x1: f64, y1: f64) -> CellShape {
    CellShape { kind: CellShapeKind::Rect, points: vec![pt(x0, y0), pt(x1, y1)] }
}

fn approx(a: f64, b: f64, eps: f64) {
    assert!((a - b).abs() <= eps, "{a} vs {b} (eps {eps})");
}

fn cell_with(shape: CellShape, transform: CellTransform) -> Cell {
    Cell {
        id: "c".to_string(),
        shape,
        border: default_border(),
        transform,
        clip_overlying: true,
        canvas_doc_id: "c-canvas".to_string(),
    }
}

#[test]
fn rect_flattens_to_four_corners_normalized() {
    let p = shape_polygon(&rect(100.0, 80.0, 10.0, 20.0));
    assert_eq!(
        p,
        vec![pt(10.0, 20.0), pt(100.0, 20.0), pt(100.0, 80.0), pt(10.0, 80.0)]
    );
}

#[test]
fn ellipse_polygon_lies_on_ellipse() {
    let poly = shape_polygon(&CellShape {
        kind: CellShapeKind::Ellipse,
        points: vec![pt(0.0, 0.0), pt(200.0, 100.0)],
    });
    assert_eq!(poly.len(), ELLIPSE_SEGMENTS);
    for p in &poly {
        let n = ((p.x - 100.0) / 100.0).powi(2) + ((p.y - 50.0) / 50.0).powi(2);
        approx(n, 1.0, 1e-6);
    }
}

#[test]
fn point_in_polygon_handles_concave() {
    let star = CellShape {
        kind: CellShapeKind::Polygon,
        points: vec![
            pt(0.0, 0.0),
            pt(100.0, 0.0),
            pt(100.0, 100.0),
            pt(60.0, 100.0),
            pt(60.0, 40.0),
            pt(0.0, 40.0),
        ],
    };
    assert!(point_in_shape(pt(30.0, 20.0), &star));
    assert!(point_in_shape(pt(80.0, 70.0), &star));
    assert!(!point_in_shape(pt(30.0, 70.0), &star)); // concave notch
}

#[test]
fn canvas_page_transform_round_trips() {
    let cell = cell_with(
        rect(0.0, 0.0, 10.0, 10.0),
        CellTransform { x: 30.0, y: 40.0, scale: 1.7, rotation: 0.6 },
    );
    let p = pt(123.0, 456.0);
    let back = page_to_canvas(canvas_to_page(p, &cell), &cell);
    approx(back.x, p.x, 1e-6);
    approx(back.y, p.y, 1e-6);
}

#[test]
fn nearest_point_on_polygon_edge() {
    let sq = shape_polygon(&rect(0.0, 0.0, 100.0, 100.0));
    let n = nearest_point_on_polygon(pt(120.0, 50.0), &sq).unwrap();
    approx(n.point.x, 100.0, 1e-9);
    approx(n.point.y, 50.0, 1e-9);
}

#[test]
fn vertex_edit_does_not_mutate_source() {
    let poly = CellShape {
        kind: CellShapeKind::Polygon,
        points: vec![pt(0.0, 0.0), pt(9.0, 0.0), pt(9.0, 9.0)],
    };
    let moved = with_moved_vertex(&poly, 0, pt(5.0, 5.0));
    assert_eq!(poly.points[0], pt(0.0, 0.0));
    assert_eq!(moved.points[0], pt(5.0, 5.0));
}

#[test]
fn rotate_view_pins_the_anchor_and_keeps_scale() {
    let anchor = pt(50.0, 50.0);
    let base = cell_with(rect(0.0, 0.0, 100.0, 100.0), identity_transform());
    let t = rotate_cell_view(&base, std::f64::consts::FRAC_PI_2, anchor);
    approx(t.rotation, std::f64::consts::FRAC_PI_2, 1e-9);
    approx(t.scale, 1.0, 1e-12);
    let p0 = page_to_canvas(anchor, &base);
    let rotated = cell_with(rect(0.0, 0.0, 100.0, 100.0), t);
    let back = canvas_to_page(p0, &rotated);
    approx(back.x, anchor.x, 1e-9);
    approx(back.y, anchor.y, 1e-9);
}

#[test]
fn rotate_view_turns_mapped_canvas_about_anchor() {
    let anchor = pt(50.0, 50.0);
    let d = 0.7;
    let base = cell_with(
        rect(0.0, 0.0, 10.0, 10.0),
        CellTransform { x: 30.0, y: 40.0, scale: 1.7, rotation: 0.6 },
    );
    let rot = cell_with(
        rect(0.0, 0.0, 10.0, 10.0),
        rotate_cell_view(&base, d, anchor),
    );
    let cos = d.cos();
    let sin = d.sin();
    for q in [pt(123.0, 456.0), pt(-40.0, 200.0), pt(10.0, 10.0)] {
        let p = canvas_to_page(q, &base);
        let pr = canvas_to_page(q, &rot);
        approx(pr.x, anchor.x + (p.x - anchor.x) * cos - (p.y - anchor.y) * sin, 1e-6);
        approx(pr.y, anchor.y + (p.x - anchor.x) * sin + (p.y - anchor.y) * cos, 1e-6);
    }
}

#[test]
fn rotate_plus_minus_restores_transform() {
    let anchor = pt(50.0, 50.0);
    let base = cell_with(
        rect(0.0, 0.0, 10.0, 10.0),
        CellTransform { x: 30.0, y: 40.0, scale: 1.7, rotation: 0.6 },
    );
    let t1 = rotate_cell_view(&base, 0.9, anchor);
    let mid = cell_with(rect(0.0, 0.0, 10.0, 10.0), t1);
    let t2 = rotate_cell_view(&mid, -0.9, anchor);
    approx(t2.x, base.transform.x, 1e-9);
    approx(t2.y, base.transform.y, 1e-9);
    approx(t2.rotation, base.transform.rotation, 1e-9);
    approx(t2.scale, base.transform.scale, 1e-9);
}

#[test]
fn solid_border_is_one_polyline_equal_to_outline() {
    let shape = rect(0.0, 0.0, 200.0, 100.0);
    let mut b = default_border();
    b.style = BorderStyle::Solid;
    let lines = border_polylines(&shape, &b, 1337);
    assert_eq!(lines.len(), 1);
    assert_eq!(lines[0].len(), 4);
}

#[test]
fn calligraphy_border_is_two_symmetric_strokes() {
    let shape = rect(0.0, 0.0, 200.0, 100.0);
    let mut b = default_border();
    b.style = BorderStyle::Calligraphy;
    b.width = 6.0;
    b.nib_angle = Some(0.0);
    let lines = border_polylines(&shape, &b, 1337);
    assert_eq!(lines.len(), 2);
    let mid = pt(
        (lines[0][0].x + lines[1][0].x) / 2.0,
        (lines[0][0].y + lines[1][0].y) / 2.0,
    );
    approx(mid.x, 0.0, 1e-9);
    approx(mid.y, 0.0, 1e-9);
}

#[test]
fn jagged_border_is_deterministic_and_densifies() {
    let shape = rect(0.0, 0.0, 200.0, 100.0);
    let mut b = default_border();
    b.style = BorderStyle::Jagged;
    b.width = 8.0;
    let a1 = border_polylines(&shape, &b, 42)[0].clone();
    let a2 = border_polylines(&shape, &b, 42)[0].clone();
    assert_eq!(a1, a2);
    assert!(a1.len() > 4);
    let a3 = border_polylines(&shape, &b, 43)[0].clone();
    assert_ne!(a3, a1);
}

#[test]
fn every_template_fits_inside_the_page() {
    let (w, h) = (1600.0, 2200.0);
    for t in TEMPLATES.iter() {
        for c in (t.make)(w, h) {
            let b = shape_bounds(&c.shape);
            assert!(b.x >= 0.0 && b.y >= 0.0);
            assert!(b.x + b.w <= w + 1e-9);
            assert!(b.y + b.h <= h + 1e-9);
        }
    }
}

#[test]
fn grid_and_koma_templates_have_their_cell_counts() {
    let (w, h) = (1600.0, 2200.0);
    assert_eq!((get_template("grid-3x3").unwrap().make)(w, h).len(), 9);
    let k = (get_template("4koma").unwrap().make)(w, h);
    assert_eq!(k.len(), 4);
    assert!(k[1].shape.points[0].y > k[0].shape.points[0].y);
    assert!(get_template("nope").is_none());
}

#[test]
fn cells_default_to_clip_solid_identity() {
    let c = (get_template("single").unwrap().make)(1600.0, 2200.0)[0].clone();
    assert!(c.clip_overlying);
    assert_eq!(c.border.style, BorderStyle::Solid);
    assert_eq!(c.transform, identity_transform());
    assert!(c.canvas_doc_id.contains(&c.id));
}

#[test]
fn cell_ids_are_unique() {
    let mut ids = std::collections::HashSet::new();
    for _ in 0..500 {
        ids.insert(new_cell_id());
    }
    assert_eq!(ids.len(), 500);
}

#[test]
fn content_box_is_page_inset_by_margin_fraction() {
    assert_eq!(PAGE_MARGIN_FRAC, 0.04);
    let box_ = page_content_bounds(1600.0, 2200.0, PAGE_MARGIN_FRAC);
    assert_eq!(box_, Box { x: 64.0, y: 64.0, w: 1472.0, h: 2072.0 });
}

#[test]
fn stock_template_cells_are_page_bound() {
    let box_ = page_content_bounds(1600.0, 2200.0, PAGE_MARGIN_FRAC);
    for t in TEMPLATES.iter() {
        for c in (t.make)(1600.0, 2200.0) {
            let b = shape_bounds(&c.shape);
            assert!(b.x >= box_.x - 0.01 && b.y >= box_.y - 0.01);
            assert!(b.x + b.w <= box_.x + box_.w + 0.01);
            assert!(b.y + b.h <= box_.y + box_.h + 0.01);
        }
    }
}

#[test]
fn clamp_point_pins_into_box() {
    let box_ = page_content_bounds(1600.0, 2200.0, PAGE_MARGIN_FRAC);
    assert_eq!(clamp_point_to_box(pt(-50.0, 5000.0), box_), pt(64.0, 2136.0));
    assert_eq!(clamp_point_to_box(pt(400.0, 400.0), box_), pt(400.0, 400.0));
}

#[test]
fn clamp_shape_translates_off_page_shape_inside() {
    let box_ = page_content_bounds(1600.0, 2200.0, PAGE_MARGIN_FRAC);
    let clamped = clamp_shape_to_box(&rect(-100.0, -100.0, 100.0, 100.0), box_);
    let b = shape_bounds(&clamped);
    assert_eq!(b.x, 64.0);
    assert_eq!(b.y, 64.0);
    assert_eq!(b.w, 200.0);
    assert_eq!(b.h, 200.0);
}

#[test]
fn clamp_shape_pulls_over_right_bottom_back() {
    let box_ = page_content_bounds(1600.0, 2200.0, PAGE_MARGIN_FRAC);
    let b = shape_bounds(&clamp_shape_to_box(&rect(1400.0, 2000.0, 1700.0, 2400.0), box_));
    approx(b.x + b.w, 1536.0, 1e-9);
    approx(b.y + b.h, 2136.0, 1e-9);
}

#[test]
fn clamp_shape_leaves_inside_shape_untouched() {
    let box_ = page_content_bounds(1600.0, 2200.0, PAGE_MARGIN_FRAC);
    let r = rect(200.0, 200.0, 600.0, 800.0);
    assert_eq!(clamp_shape_to_box(&r, box_), r);
}

#[test]
fn clamp_shape_pins_oversized_to_box_origin() {
    let box_ = page_content_bounds(1600.0, 2200.0, PAGE_MARGIN_FRAC);
    let b = shape_bounds(&clamp_shape_to_box(&rect(0.0, 0.0, 3000.0, 3000.0), box_));
    assert_eq!(b.x, 64.0);
    assert_eq!(b.y, 64.0);
}

#[test]
fn clamp_works_for_freehand_vertex_lists() {
    let box_ = page_content_bounds(1600.0, 2200.0, PAGE_MARGIN_FRAC);
    let poly = CellShape {
        kind: CellShapeKind::Freehand,
        points: vec![pt(-10.0, 1900.0), pt(50.0, 2300.0), pt(90.0, 2000.0)],
    };
    let b = shape_bounds(&clamp_shape_to_box(&poly, box_));
    assert_eq!(b.x, 64.0);
    approx(b.y + b.h, 2136.0, 1e-9);
}

fn seg(n: usize, wave: f64) -> Vec<Pt> {
    (0..n)
        .map(|i| pt(
            i as f64 * 10.0,
            ((i as f64 / (n - 1) as f64) * std::f64::consts::TAU).sin() * wave * 100.0,
        ))
        .collect()
}

fn spec(kind: RepeatCellKind, segment: Vec<Pt>, repeats: f64, w: f64, h: f64) -> RepeatCellSpec {
    RepeatCellSpec {
        kind,
        segment,
        repeats,
        sides: None,
        w,
        h,
        rot: None,
        edges: None,
    }
}

#[test]
fn unit_profile_normalizes_arc_length() {
    let p = unit_profile(&seg(9, 0.3));
    assert_eq!(p.len(), REPEAT_SAMPLES);
    approx(p[0].x, 0.0, 1e-12);
    approx(p[p.len() - 1].x, 1.0, 1e-12);
    for q in &p {
        assert!(q.x >= 0.0 && q.x <= 1.0);
        assert!(q.y.abs() <= 0.5001);
    }
}

#[test]
fn unit_profile_keeps_drawn_aspect() {
    // 200 wide x 20 deep — width-normalisation keeps deviation at ±0.05
    let wave: Vec<Pt> = (0..21)
        .map(|i| pt(i as f64 * 10.0, ((i as f64 / 20.0) * std::f64::consts::TAU).sin() * 10.0))
        .collect();
    for q in unit_profile(&wave) {
        assert!(q.y.abs() <= 0.06);
    }
}

#[test]
fn rect_edges_1_tiles_top_only_with_straight_return() {
    let mut s = spec(RepeatCellKind::Rect, seg(9, 0.3), 3.0, 300.0, 200.0);
    s.edges = Some(1);
    let s = build_repeat_cell(&s);
    assert_eq!(s.points.len(), 3 * REPEAT_SAMPLES + 2);
    let b = shape_bounds(&s);
    approx(b.w.round(), 300.0, 1e-9);
    let last = *s.points.last().unwrap();
    approx(last.y.round(), 200.0, 1e-9);
    approx(last.x.round(), 0.0, 1e-9);
    assert!(s.points.iter().any(|p| p.y < 0.0)); // top carries the wave
}

#[test]
fn straight_segment_gives_flat_profile() {
    let p = unit_profile(&[pt(0.0, 5.0), pt(100.0, 5.0), pt(200.0, 5.0)]);
    for q in p {
        assert_eq!(q.y, 0.0);
    }
}

#[test]
fn rect_tiles_profile_around_all_four_edges() {
    let s = build_repeat_cell(&spec(RepeatCellKind::Rect, seg(9, 0.3), 4.0, 400.0, 300.0));
    assert_eq!(s.kind, CellShapeKind::Freehand);
    assert_eq!(s.points.len(), 4 * 4 * REPEAT_SAMPLES);
    let b = shape_bounds(&s);
    assert!(b.w <= 400.0 + 300.0 / 4.0 + 1.0);
    assert!(b.h <= 300.0 + 400.0 / 4.0 + 1.0);
    assert!(s.points.iter().any(|p| p.x <= 0.0));
    assert!(s.points.iter().any(|p| p.x >= 400.0));
}

#[test]
fn rect_repeats_1_flat_segment_is_rect_ish() {
    let s = build_repeat_cell(&spec(
        RepeatCellKind::Rect,
        vec![pt(0.0, 0.0), pt(50.0, 0.0)],
        1.0,
        200.0,
        100.0,
    ));
    let b = shape_bounds(&s);
    approx(b.w.round(), 200.0, 1e-9);
    approx(b.h.round(), 100.0, 1e-9);
}

#[test]
fn ellipse_repeats_modulate_the_radius() {
    let flat = build_repeat_cell(&spec(
        RepeatCellKind::Ellipse,
        vec![pt(0.0, 0.0), pt(10.0, 0.0)],
        3.0,
        300.0,
        200.0,
    ));
    let b = shape_bounds(&flat);
    approx(b.w.round(), 300.0, 1e-9);
    approx(b.h.round(), 200.0, 1e-9);
    let wavy = build_repeat_cell(&spec(RepeatCellKind::Ellipse, seg(9, 0.3), 3.0, 300.0, 200.0));
    assert!(shape_bounds(&wavy).w > 300.0); // ±15% modulation pokes out
    assert_eq!(flat.points.len(), wavy.points.len());
}

#[test]
fn polygon_tiles_sides_by_repeats() {
    let mut s = spec(RepeatCellKind::Polygon, seg(9, 0.3), 2.0, 300.0, 300.0);
    s.sides = Some(6);
    let s = build_repeat_cell(&s);
    assert_eq!(s.points.len(), 6 * 2 * REPEAT_SAMPLES);
    assert!(shape_bounds(&s).w <= 300.0 * 1.5);
}

#[test]
fn out_of_range_inputs_clamp_and_garbage_degrades_flat() {
    let s = build_repeat_cell(&spec(RepeatCellKind::Rect, vec![], 99.0, -5.0, 0.0));
    assert_eq!(s.points.len(), 4 * 32 * REPEAT_SAMPLES);
    let mut p = spec(RepeatCellKind::Polygon, vec![pt(1.0, 1.0)], 0.0, 100.0, 100.0);
    p.sides = Some(1);
    let p = build_repeat_cell(&p);
    assert_eq!(p.points.len(), 3 * REPEAT_SAMPLES);
}

#[test]
fn verticals_carry_the_segment() {
    let s = build_repeat_cell(&spec(RepeatCellKind::Rect, seg(9, 0.3), 2.0, 200.0, 100.0));
    assert_eq!(s.points.len(), 4 * 2 * REPEAT_SAMPLES);
    let b = shape_bounds(&s);
    assert!(b.w <= 200.0 + 100.0 / 2.0 + 1.0);
    assert!(b.h <= 100.0 + 200.0 / 2.0 + 1.0);
    assert!(s.points.iter().any(|p| p.x >= 199.0));
    assert!(s.points.iter().any(|p| p.y >= 99.0));
}

#[test]
fn rot_spins_built_cell_and_swaps_bbox_at_90() {
    let a = build_repeat_cell(&spec(RepeatCellKind::Rect, seg(9, 0.3), 2.0, 200.0, 100.0));
    let mut s = spec(RepeatCellKind::Rect, seg(9, 0.3), 2.0, 200.0, 100.0);
    s.rot = Some(90.0);
    let b = build_repeat_cell(&s);
    let ba = shape_bounds(&a);
    let bb = shape_bounds(&b);
    approx(ba.w, bb.h, 1e-6);
    approx(ba.h, bb.w, 1e-6);
    assert_eq!(b.points.len(), a.points.len());
}

fn poly_bounds(poly: &[Pt]) -> (f64, f64, f64, f64) {
    let mut x0 = f64::INFINITY;
    let mut x1 = f64::NEG_INFINITY;
    let mut y0 = f64::INFINITY;
    let mut y1 = f64::NEG_INFINITY;
    for p in poly {
        x0 = x0.min(p.x);
        x1 = x1.max(p.x);
        y0 = y0.min(p.y);
        y1 = y1.max(p.y);
    }
    (x0, x1, y0, y1)
}

#[test]
fn offset_polygon_grows_rect_outward() {
    let sq = vec![pt(0.0, 0.0), pt(100.0, 0.0), pt(100.0, 50.0), pt(0.0, 50.0)];
    let (x0, x1, y0, y1) = poly_bounds(&offset_polygon(&sq, 10.0));
    approx(x0, -10.0, 1e-6);
    approx(x1, 110.0, 1e-6);
    approx(y0, -10.0, 1e-6);
    approx(y1, 60.0, 1e-6);
}

#[test]
fn offset_polygon_is_winding_independent() {
    // same outward offset either direction — compared as bounds (the TS
    // golden test compares bounds; traversal order differs by winding)
    let sq = vec![pt(0.0, 0.0), pt(100.0, 0.0), pt(100.0, 50.0), pt(0.0, 50.0)];
    let mut rev = sq.clone();
    rev.reverse();
    let a = poly_bounds(&offset_polygon(&sq, 7.0));
    let b = poly_bounds(&offset_polygon(&rev, 7.0));
    approx(a.0, b.0, 1e-9);
    approx(a.1, b.1, 1e-9);
    approx(a.2, b.2, 1e-9);
    approx(a.3, b.3, 1e-9);
}

#[test]
fn offset_polygon_zero_returns_copy() {
    let sq = vec![pt(0.0, 0.0), pt(100.0, 0.0), pt(100.0, 50.0), pt(0.0, 50.0)];
    assert_eq!(offset_polygon(&sq, 0.0), sq);
}

#[test]
fn offset_polygon_round_join_keeps_vertex_distance() {
    let sq = vec![pt(0.0, 0.0), pt(100.0, 0.0), pt(100.0, 50.0), pt(0.0, 50.0)];
    let o = offset_polygon(&sq, 12.0);
    for c in [pt(0.0, 0.0), pt(100.0, 0.0), pt(100.0, 50.0), pt(0.0, 50.0)] {
        let near: Vec<&Pt> = o
            .iter()
            .filter(|p| ((p.x - c.x).powi(2) + (p.y - c.y).powi(2)).sqrt() < 12.5)
            .collect();
        assert!(near.len() >= 3);
        for p in near {
            approx(((p.x - c.x).powi(2) + (p.y - c.y).powi(2)).sqrt(), 12.0, 1e-6);
        }
    }
}

#[test]
fn rotate_rect_becomes_four_rotated_corners() {
    let r = rotate_cell_shape(
        &rect(0.0, 0.0, 40.0, 20.0),
        std::f64::consts::FRAC_PI_2,
        pt(20.0, 10.0),
    );
    assert_eq!(r.kind, CellShapeKind::Freehand);
    assert_eq!(r.points.len(), 4);
    let b = shape_bounds(&r);
    approx(b.w.round(), 20.0, 1e-9);
    approx(b.h.round(), 40.0, 1e-9);
    let cx = r.points.iter().map(|p| p.x).sum::<f64>() / 4.0;
    let cy = r.points.iter().map(|p| p.y).sum::<f64>() / 4.0;
    approx(cx, 20.0, 1e-6);
    approx(cy, 10.0, 1e-6);
}

#[test]
fn rotate_polygon_rotates_about_pivot() {
    let tri = CellShape {
        kind: CellShapeKind::Polygon,
        points: vec![pt(0.0, 0.0), pt(10.0, 0.0), pt(0.0, 10.0)],
    };
    let r = rotate_cell_shape(&tri, std::f64::consts::PI, pt(0.0, 0.0));
    assert_eq!(r.kind, CellShapeKind::Polygon);
    // sin(π) is ~1e-16, not exactly 0 — compare numerically
    approx(r.points[1].x, -10.0, 1e-9);
    approx(r.points[1].y, 0.0, 1e-9);
    approx(r.points[2].x, 0.0, 1e-9);
    approx(r.points[2].y, -10.0, 1e-9);
}

#[test]
fn rotate_ellipse_samples_rotated_freehand_outline() {
    let e = CellShape { kind: CellShapeKind::Ellipse, points: vec![pt(0.0, 0.0), pt(40.0, 20.0)] };
    let r = rotate_cell_shape(&e, 0.5, pt(20.0, 10.0));
    assert_eq!(r.kind, CellShapeKind::Freehand);
    assert_eq!(r.points.len(), ELLIPSE_SEGMENTS);
    // tilting a wide ellipse grows its bbox height
    assert!(shape_bounds(&r).h > 20.0);
}

#[test]
fn scale_keeps_rect_kind_and_scales_about_pivot() {
    let s = scale_cell_shape(&rect(100.0, 100.0, 200.0, 200.0), 2.0, pt(150.0, 150.0));
    assert_eq!(s.kind, CellShapeKind::Rect);
    assert_eq!(s.points[0], pt(50.0, 50.0));
    assert_eq!(s.points[1], pt(250.0, 250.0));
    let c2 = scale_cell_shape(&rect(0.0, 0.0, 40.0, 20.0), 0.5, pt(20.0, 10.0));
    let b = shape_bounds(&c2);
    assert_eq!(b.w, 20.0);
    assert_eq!(b.h, 10.0);
}

#[test]
fn fit_shape_to_box_maps_bbox_onto_target() {
    let fitted = fit_shape_to_box(
        &rect(0.0, 0.0, 10.0, 5.0),
        Box { x: 100.0, y: 200.0, w: 40.0, h: 20.0 },
    );
    let b = shape_bounds(&fitted);
    assert_eq!(b.x, 100.0);
    assert_eq!(b.y, 200.0);
    assert_eq!(b.w, 40.0);
    assert_eq!(b.h, 20.0);
}

#[test]
fn textured_border_jitters_deterministically() {
    let shape = rect(0.0, 0.0, 100.0, 50.0);
    let mut b0 = default_border();
    b0.width = 6.0;
    let mut bt = b0.clone();
    bt.texture = true;
    let smooth = border_polylines(&shape, &b0, 1337);
    let tex1 = border_polylines(&shape, &bt, 1337);
    let tex2 = border_polylines(&shape, &bt, 1337);
    assert!(tex1[0].len() > smooth[0].len()); // resampled
    assert_eq!(tex1, tex2); // deterministic
    assert!(tex1[0].iter().enumerate().any(|(i, p)| i > 0
        || (p.x - smooth[0][0].x).abs() > 0.01
        || (p.y - smooth[0][0].y).abs() > 0.01));
}

// ---- clip rule (golden behavior shared with the TS compositor) ----

fn painted_buffer(w: usize, h: usize, dots: &[(usize, usize)]) -> Vec<u8> {
    let mut rgba = vec![0u8; w * h * 4];
    for &(x, y) in dots {
        rgba[(y * w + x) * 4 + 3] = 255;
    }
    rgba
}

fn cell_rect(x0: f64, y0: f64, x1: f64, y1: f64) -> Cell {
    Cell {
        id: "c1".to_string(),
        shape: rect(x0, y0, x1, y1),
        border: default_border(),
        transform: identity_transform(),
        clip_overlying: true,
        canvas_doc_id: "c1-canvas".to_string(),
    }
}

#[test]
fn clip_keeps_inside_pixels_and_clears_outside() {
    let mut out = painted_buffer(200, 200, &[(50, 50), (150, 150)]);
    clip_rect_to_cells(
        &mut out,
        200,
        200,
        Box { x: 0.0, y: 0.0, w: 200.0, h: 200.0 },
        &[cell_rect(20.0, 20.0, 90.0, 90.0)],
    );
    assert!(out[(50 * 200 + 50) * 4 + 3] > 200); // inside survives
    assert_eq!(out[(150 * 200 + 150) * 4 + 3], 0); // outside clipped
}

#[test]
fn clip_overlying_false_cells_do_not_clip() {
    let mut out = painted_buffer(200, 200, &[(150, 150)]);
    let mut cell = cell_rect(20.0, 20.0, 90.0, 90.0);
    cell.clip_overlying = false;
    clip_rect_to_cells(
        &mut out,
        200,
        200,
        Box { x: 0.0, y: 0.0, w: 200.0, h: 200.0 },
        &[cell],
    );
    assert!(out[(150 * 200 + 150) * 4 + 3] > 200);
}

#[test]
fn clip_union_of_overlapping_cells_keeps_both_interiors() {
    let mut out = painted_buffer(200, 200, &[(50, 50), (150, 150), (100, 100)]);
    clip_rect_to_cells(
        &mut out,
        200,
        200,
        Box { x: 0.0, y: 0.0, w: 200.0, h: 200.0 },
        &[cell_rect(30.0, 30.0, 70.0, 70.0), cell_rect(130.0, 130.0, 170.0, 170.0)],
    );
    assert!(out[(50 * 200 + 50) * 4 + 3] > 200);
    assert!(out[(150 * 200 + 150) * 4 + 3] > 200);
    assert_eq!(out[(100 * 200 + 100) * 4 + 3], 0); // between cells
}

#[test]
fn ellipse_cell_clips_corners_its_bbox_would_keep() {
    let ellipse = Cell {
        id: "e".to_string(),
        shape: CellShape {
            kind: CellShapeKind::Ellipse,
            points: vec![pt(0.0, 0.0), pt(100.0, 100.0)],
        },
        border: default_border(),
        transform: identity_transform(),
        clip_overlying: true,
        canvas_doc_id: "e-canvas".to_string(),
    };
    let mut out = painted_buffer(100, 100, &[(95, 95), (50, 50)]);
    clip_rect_to_cells(&mut out, 100, 100, shape_bounds(&ellipse.shape), &[ellipse]);
    assert!(out[(50 * 100 + 50) * 4 + 3] > 200);
    assert_eq!(out[(95 * 100 + 95) * 4 + 3], 0);
}

#[test]
fn rasterize_rect_mask_fills_interior_only() {
    let mut buf = vec![0u8; 60 * 40 * 4];
    rasterize_shape_to_buffer(&rect(10.0, 10.0, 50.0, 30.0), &mut buf, 60, 40, None, 0.5);
    let a = |x: usize, y: usize| buf[(y * 60 + x) * 4 + 3];
    assert_eq!(a(30, 20), 255);
    assert_eq!(a(5, 20), 0);
    assert_eq!(a(30, 35), 0);
}

#[test]
fn rasterize_ellipse_mask_keeps_center_clears_corners() {
    let mut buf = vec![0u8; 100 * 100 * 4];
    rasterize_shape_to_buffer(
        &CellShape {
            kind: CellShapeKind::Ellipse,
            points: vec![pt(0.0, 0.0), pt(100.0, 100.0)],
        },
        &mut buf,
        100,
        100,
        None,
        0.5,
    );
    assert_eq!(buf[(50 * 100 + 50) * 4 + 3], 255);
    assert_eq!(buf[(5 * 100 + 5) * 4 + 3], 0);
}

#[test]
fn flat_points_are_xy_pairs_of_the_polygon() {
    let flat = polygon_flat_points(&shape_polygon(&rect(0.0, 0.0, 4.0, 2.0)));
    assert_eq!(flat, vec![0.0, 0.0, 4.0, 0.0, 4.0, 2.0, 0.0, 2.0]);
}

#[test]
fn degenerate_shapes_do_not_panic() {
    // BUG-RUST-03c/d: <2-point boxes, empty rings, empty polys
    let one = CellShape { kind: CellShapeKind::Rect, points: vec![pt(1.0, 1.0)] };
    assert!(shape_polygon(&one).is_empty());
    assert!(!point_in_shape(pt(0.0, 0.0), &one));
    let empty = CellShape { kind: CellShapeKind::Freehand, points: vec![] };
    assert!(shape_polygon(&empty).is_empty());
    assert!(!point_in_polygon(pt(0.0, 0.0), &[]));
    assert!(nearest_point_on_polygon(pt(0.0, 0.0), &[]).is_none());
}

#[test]
fn subtract_polygon_reforms_corner_bite_into_l_shape_with_gutter() {
    let big = vec![pt(64.0, 88.0), pt(1536.0, 88.0), pt(1536.0, 2112.0), pt(64.0, 2112.0)];
    let inset = vec![pt(64.0, 88.0), pt(500.0, 88.0), pt(500.0, 500.0), pt(64.0, 500.0)];
    let obstacle = inflate_polygon_miter(&inset, 20.0);
    let reformed = subtract_polygon(&big, &obstacle).expect("must reform");
    assert_eq!(reformed.len(), 6, "L-shape has 6 crisp corners: {reformed:?}");
    // Point inside the corner inset (and its 20px gutter) must now be outside.
    assert!(!point_in_polygon(pt(200.0, 200.0), &reformed));
    assert!(!point_in_polygon(pt(510.0, 200.0), &reformed));
    // Point past the 20px gutter stays inside.
    assert!(point_in_polygon(pt(530.0, 200.0), &reformed));
    assert!(point_in_polygon(pt(200.0, 530.0), &reformed));
}

#[test]
fn subtract_polygon_handles_disjoint_swallowed_and_interior_island() {
    let a = vec![pt(100.0, 100.0), pt(500.0, 100.0), pt(500.0, 500.0), pt(100.0, 500.0)];
    let far = vec![pt(600.0, 100.0), pt(800.0, 100.0), pt(800.0, 500.0), pt(600.0, 500.0)];
    assert!(subtract_polygon(&a, &far).is_none());

    let huge = vec![pt(0.0, 0.0), pt(900.0, 0.0), pt(900.0, 900.0), pt(0.0, 900.0)];
    let swallowed = subtract_polygon(&a, &huge).expect("swallowed");
    assert!(swallowed.is_empty());

    // Island strictly inside `a`: reforms into a C-shape excluding the island center.
    let island = vec![pt(240.0, 240.0), pt(360.0, 240.0), pt(360.0, 360.0), pt(240.0, 360.0)];
    let wrapped = subtract_polygon(&a, &island).expect("wrapped");
    assert!(wrapped.len() >= 6);
    assert!(!point_in_polygon(pt(300.0, 300.0), &wrapped));
    assert!(point_in_polygon(pt(130.0, 130.0), &wrapped));
}

#[test]
fn shift_interior_edges_widens_and_narrows_grid_gutter() {
    let content = Box { x: 64.0, y: 88.0, w: 1472.0, h: 2024.0 };
    // Top-left cell of a 2x2 grid with gutter=20: right=790, bottom=1090
    let tl = vec![pt(64.0, 88.0), pt(790.0, 88.0), pt(790.0, 1090.0), pt(64.0, 1090.0)];
    // Increase gutter 20 -> 60 (delta = +20)
    let wider = shift_interior_edges(&tl, 20.0, content).expect("wider");
    let b = shape_bounds(&CellShape { kind: CellShapeKind::Polygon, points: wider.clone() });
    approx(b.x, 64.0, 1e-6);
    approx(b.y, 88.0, 1e-6);
    approx(b.x + b.w, 770.0, 1e-6);
    approx(b.y + b.h, 1070.0, 1e-6);
    // Decrease gutter 60 -> 10 (delta = -25)
    let narrower = shift_interior_edges(&wider, -25.0, content).expect("narrower");
    let b2 = shape_bounds(&CellShape { kind: CellShapeKind::Polygon, points: narrower });
    approx(b2.x + b2.w, 795.0, 1e-6);
    approx(b2.y + b2.h, 1095.0, 1e-6);
}

#[test]
fn inflate_and_subtract_kinked_polygon_reforms_both_adjacent_rects_smoothly() {
    // Reproduces the exact user screenshot: two rectangles separated by a
    // 20px vertical gap, crossed by an irregular polygon with a sharp left tip
    // and two closely-spaced kink vertices on its bottom-left side.
    let left_rect =
        vec![pt(64.0, 88.0), pt(790.0, 88.0), pt(790.0, 1090.0), pt(64.0, 1090.0)];
    let right_rect =
        vec![pt(810.0, 88.0), pt(1536.0, 88.0), pt(1536.0, 1090.0), pt(810.0, 1090.0)];
    let kinked = vec![
        pt(780.0, 420.0), // top-left near gap
        pt(910.0, 455.0), // top-right
        pt(1000.0, 560.0), // far right tip
        pt(860.0, 710.0), // bottom
        pt(600.0, 625.0), // sharp left tip inside left_rect
        pt(642.0, 596.0), // micro-kink vertex 1
        pt(647.0, 594.0), // micro-kink vertex 2 (5px away, reflex kink!)
    ];

    let obs = inflate_polygon_miter(&kinked, 20.0);
    assert!(obs.len() >= 5 && polygon_signed_area(&obs) > 10_000.0);

    // BOTH rectangles MUST reform cleanly!
    let left_out = subtract_polygon(&left_rect, &obs).expect("left rect must reform");
    let right_out = subtract_polygon(&right_rect, &obs).expect("right rect must reform");
    assert!(left_out.len() >= 6, "left rect reformed: {left_out:?}");
    assert!(right_out.len() >= 6, "right rect reformed: {right_out:?}");

    // Left rect must exclude the left tip of the polygon + gutter, while keeping its far left.
    assert!(!point_in_polygon(pt(610.0, 620.0), &left_out));
    assert!(!point_in_polygon(pt(740.0, 550.0), &left_out));
    assert!(point_in_polygon(pt(200.0, 550.0), &left_out));

    // Right rect must exclude the right half of the polygon + gutter, while keeping its far right.
    assert!(!point_in_polygon(pt(950.0, 560.0), &right_out));
    assert!(!point_in_polygon(pt(850.0, 550.0), &right_out));
    assert!(point_in_polygon(pt(1300.0, 550.0), &right_out));
}
