//! Cell geometry — port of `packages/engine/src/cells/geometry.ts` (M3a).
use super::types::{Cell, CellShape, CellShapeKind, CellTransform, Pt};

pub const ELLIPSE_SEGMENTS: usize = 48;

/// Flatten a shape to a closed polygon (page space). ellipse/rect generated.
pub fn shape_polygon(shape: &CellShape) -> Vec<Pt> {
    if matches!(shape.kind, CellShapeKind::Rect | CellShapeKind::Ellipse)
        && shape.points.len() < 2
    {
        return Vec::new(); // degenerate box: no outline
    }
    match shape.kind {
        CellShapeKind::Rect => {
            let a = shape.points[0];
            let b = shape.points[1];
            vec![
                Pt { x: a.x.min(b.x), y: a.y.min(b.y) },
                Pt { x: a.x.max(b.x), y: a.y.min(b.y) },
                Pt { x: a.x.max(b.x), y: a.y.max(b.y) },
                Pt { x: a.x.min(b.x), y: a.y.max(b.y) },
            ]
        }
        CellShapeKind::Ellipse => {
            let a = shape.points[0];
            let b = shape.points[1];
            let cx = (a.x + b.x) / 2.0;
            let cy = (a.y + b.y) / 2.0;
            let rx = (b.x - a.x).abs() / 2.0;
            let ry = (b.y - a.y).abs() / 2.0;
            (0..ELLIPSE_SEGMENTS)
                .map(|i| {
                    let t = (i as f64 / ELLIPSE_SEGMENTS as f64) * std::f64::consts::TAU;
                    Pt { x: cx + t.cos() * rx, y: cy + t.sin() * ry }
                })
                .collect()
        }
        _ => shape.points.iter().map(|p| Pt { x: p.x, y: p.y }).collect(),
    }
}

/// Ray-casting point in polygon.
pub fn point_in_polygon(p: Pt, poly: &[Pt]) -> bool {
    let mut inside = false;
    let n = poly.len();
    if n < 3 {
        return false; // empty/degenerate ring: nothing is inside
    }
    let mut j = n - 1;
    for i in 0..n {
        let a = poly[i];
        let b = poly[j];
        if (a.y > p.y) != (b.y > p.y) && p.x < ((b.x - a.x) * (p.y - a.y)) / (b.y - a.y) + a.x {
            inside = !inside;
        }
        j = i;
    }
    inside
}

pub fn point_in_shape(p: Pt, shape: &CellShape) -> bool {
    point_in_polygon(p, &shape_polygon(shape))
}

/// Axis-aligned bounds of a shape's flattened polygon.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Box {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

pub fn shape_bounds(shape: &CellShape) -> Box {
    let poly = shape_polygon(shape);
    let mut x0 = f64::INFINITY;
    let mut y0 = f64::INFINITY;
    let mut x1 = f64::NEG_INFINITY;
    let mut y1 = f64::NEG_INFINITY;
    for p in &poly {
        x0 = x0.min(p.x);
        y0 = y0.min(p.y);
        x1 = x1.max(p.x);
        y1 = y1.max(p.y);
    }
    Box { x: x0, y: y0, w: x1 - x0, h: y1 - y0 }
}

/// Map a point from the cell canvas space into page space through the cell's
/// viewport transform (pinch-zoom/rotate/pan deciding what the cell shows).
pub fn canvas_to_page(p: Pt, cell: &Cell) -> Pt {
    let t = &cell.transform;
    let cos = t.rotation.cos();
    let sin = t.rotation.sin();
    Pt {
        x: (p.x - t.x) * t.scale * cos - (p.y - t.y) * t.scale * sin,
        y: (p.x - t.x) * t.scale * sin + (p.y - t.y) * t.scale * cos,
    }
}

pub fn page_to_canvas(p: Pt, cell: &Cell) -> Pt {
    let t = &cell.transform;
    let sx = p.x / t.scale;
    let sy = p.y / t.scale;
    let cos = (-t.rotation).cos();
    let sin = (-t.rotation).sin();
    Pt {
        x: sx * cos - sy * sin + t.x,
        y: sx * sin + sy * cos + t.y,
    }
}

/// Rotate a cell's VIEW transform by `d_angle` about a page-space anchor: the
/// canvas point shown at the anchor stays pinned there. Scale unchanged.
/// Property: canvasToPage'(q) = anchor + R(d)·(canvasToPage(q) − anchor).
pub fn rotate_cell_view(cell: &Cell, d_angle: f64, anchor: Pt) -> CellTransform {
    let t = &cell.transform;
    let p0 = page_to_canvas(anchor, cell);
    let nr = t.rotation + d_angle;
    let cos = (-nr).cos();
    let sin = (-nr).sin();
    CellTransform {
        x: p0.x - (anchor.x * cos - anchor.y * sin) / t.scale,
        y: p0.y - (anchor.x * sin + anchor.y * cos) / t.scale,
        scale: t.scale,
        rotation: nr,
    }
}

/// Closest point on a polygon edge to p (balloon tail attachment etc.).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Nearest {
    pub point: Pt,
    pub dist: f64,
    pub edge: usize,
}

pub fn nearest_point_on_polygon(p: Pt, poly: &[Pt]) -> Option<Nearest> {
    if poly.is_empty() {
        return None;
    }
    let mut best = Nearest { point: poly[0], dist: f64::INFINITY, edge: 0 };
    for i in 0..poly.len() {
        let a = poly[i];
        let b = poly[(i + 1) % poly.len()];
        let abx = b.x - a.x;
        let aby = b.y - a.y;
        let mut len2 = abx * abx + aby * aby;
        if len2 == 0.0 {
            len2 = 1.0;
        }
        let mut t = ((p.x - a.x) * abx + (p.y - a.y) * aby) / len2;
        t = t.clamp(0.0, 1.0);
        let q = Pt { x: a.x + abx * t, y: a.y + aby * t };
        let d = ((p.x - q.x).powi(2) + (p.y - q.y).powi(2)).sqrt();
        if d < best.dist {
            best = Nearest { point: q, dist: d, edge: i };
        }
    }
    Some(best)
}

/// Move vertex i of a polygon/freehand shape (cell designer point editing).
pub fn with_moved_vertex(shape: &CellShape, i: usize, to: Pt) -> CellShape {
    let points = shape
        .points
        .iter()
        .enumerate()
        .map(|(k, p)| if k == i { to } else { *p })
        .collect();
    CellShape { kind: shape.kind, points }
}

/// Drag-edit helper for rect/ellipse stored as [cornerA, cornerB].
pub fn with_resized_box(shape: &CellShape, a: Pt, b: Pt) -> CellShape {
    CellShape { kind: shape.kind, points: vec![a, b] }
}

fn signed_area(poly: &[Pt]) -> f64 {
    let mut a = 0.0;
    let n = poly.len();
    for i in 0..n {
        let p = poly[i];
        let q = poly[(i + 1) % n];
        a += p.x * q.y - q.x * p.y;
    }
    a / 2.0
}

/// Outward unit normal of the edge with direction `e`, flipped for winding.
fn outward_normal(e: Pt, sgn: f64) -> Pt {
    let mut len = (e.x * e.x + e.y * e.y).sqrt();
    if len == 0.0 {
        len = 1.0;
    }
    Pt { x: (e.y / len) * sgn, y: (-e.x / len) * sgn }
}

/// Round-join outward offset of a simple polygon by `d` (page units): every
/// edge moves out by d and consecutive offsets join by a short arc about the
/// vertex (radius d). Winding-independent. Deep reflex notches can still
/// self-intersect at large d — acceptable for the cell-gap use.
pub fn offset_polygon(poly: &[Pt], d: f64) -> Vec<Pt> {
    let n = poly.len();
    if n < 3 || d == 0.0 {
        return poly.iter().map(|p| Pt { x: p.x, y: p.y }).collect();
    }
    let sgn = if signed_area(poly) >= 0.0 { 1.0 } else { -1.0 };
    let mut out: Vec<Pt> = Vec::new();
    for i in 0..n {
        let p0 = poly[(i + n - 1) % n];
        let p1 = poly[i];
        let p2 = poly[(i + 1) % n];
        let n1 = outward_normal(Pt { x: p1.x - p0.x, y: p1.y - p0.y }, sgn);
        let n2 = outward_normal(Pt { x: p2.x - p1.x, y: p2.y - p1.y }, sgn);
        let a1 = n1.y.atan2(n1.x);
        let a2 = n2.y.atan2(n2.x);
        let mut da = a2 - a1;
        while da > std::f64::consts::PI {
            da -= std::f64::consts::TAU;
        }
        while da < -std::f64::consts::PI {
            da += std::f64::consts::TAU;
        }
        // round join: sweep the short way from n1 to n2 about the vertex
        let steps = ((da.abs() / std::f64::consts::FRAC_PI_8).ceil() as usize).max(2);
        for s in 0..=steps {
            let a = a1 + (da * s as f64) / steps as f64;
            out.push(Pt { x: p1.x + a.cos() * d, y: p1.y + a.sin() * d });
        }
    }
    out
}

// ---------- page binding (cells stay inside the page margins) ----------

/// Content margin as a fraction of min(pageW, pageH). 4% (64px on the stock
/// 1600×2200 page) — the tightest margin any stock template uses.
pub const PAGE_MARGIN_FRAC: f64 = 0.04;

/// JS Math.round semantics (floor(x + 0.5)) for margin pixel math.
fn js_round(v: f64) -> f64 {
    (v + 0.5).floor()
}

/// The area cells may occupy: the page inset by PAGE_MARGIN_FRAC per side.
pub fn page_content_bounds(page_w: f64, page_h: f64, margin_frac: f64) -> Box {
    let m = js_round(margin_frac * page_w.min(page_h));
    Box { x: m, y: m, w: page_w - 2.0 * m, h: page_h - 2.0 * m }
}

/// Clamp a point into a box (vertex drags, resize handles, freehand points).
pub fn clamp_point_to_box(p: Pt, b: Box) -> Pt {
    Pt { x: p.x.clamp(b.x, b.x + b.w), y: p.y.clamp(b.y, b.y + b.h) }
}

/// Keep a cell shape page-bound: translate so its bbox lies fully inside
/// `box`. A shape larger than the box is pinned to the box origin.
pub fn clamp_shape_to_box(shape: &CellShape, b: Box) -> CellShape {
    let s = shape_bounds(shape);
    let mut dx = 0.0;
    let mut dy = 0.0;
    if s.w > b.w || s.x < b.x {
        dx = b.x - s.x;
    } else if s.x + s.w > b.x + b.w {
        dx = b.x + b.w - (s.x + s.w);
    }
    if s.h > b.h || s.y < b.y {
        dy = b.y - s.y;
    } else if s.y + s.h > b.y + b.h {
        dy = b.y + b.h - (s.y + s.h);
    }
    if dx == 0.0 && dy == 0.0 {
        return shape.clone();
    }
    CellShape {
        kind: shape.kind,
        points: shape.points.iter().map(|p| Pt { x: p.x + dx, y: p.y + dy }).collect(),
    }
}

/// Fill the pixels covered by `shape` into an RGBA buffer (row-major, w*h*4).
/// Edge pixels (center within `edge_tol` px of the outline) get partial alpha.
/// Used to turn any cell shape into a canvas clip mask.
pub fn rasterize_shape_to_buffer(
    shape: &CellShape,
    rgba: &mut [u8],
    w: usize,
    h: usize,
    bounds: Option<Box>,
    edge_tol: f64,
) {
    let poly = shape_polygon(shape);
    let b = bounds.unwrap_or_else(|| shape_bounds(shape));
    let x0 = b.x.max(0.0).floor() as usize;
    let y0 = b.y.max(0.0).floor() as usize;
    let x1 = (b.x + b.w).ceil().min(w as f64) as usize;
    let y1 = (b.y + b.h).ceil().min(h as f64) as usize;
    for y in y0..y1 {
        for x in x0..x1 {
            let p = Pt { x: x as f64 + 0.5, y: y as f64 + 0.5 };
            let mut a = if point_in_polygon(p, &poly) { 1.0 } else { 0.0 };
            if a == 1.0 && edge_tol > 0.0 {
                if let Some(n) = nearest_point_on_polygon(p, &poly) {
                    if n.dist < edge_tol {
                        a = 0.5 + 0.5 * (n.dist / edge_tol); // near edge -> fade out
                    }
                }
            }
            if a > 0.0 {
                let idx = (y * w + x) * 4 + 3;
                if idx < rgba.len() {
                    rgba[idx] = js_round(a * 255.0) as u8;
                }
            }
        }
    }
}

/// Shape outline as a flat [x0,y0,x1,y1,...] array (batch drawing input).
pub fn polygon_flat_points(poly: &[Pt]) -> Vec<f64> {
    poly.iter().flat_map(|p| [p.x, p.y]).collect()
}

/// Rotate a cell's shape about a pivot (§6.38e — shape-rotate handle).
/// rect/ellipse convert to freehand polygons; polygon/freehand rotate as-is.
pub fn rotate_cell_shape(shape: &CellShape, angle: f64, cp: Pt) -> CellShape {
    // a pure radial knob drag arrives with d ≈ 0 — keep the shape's kind
    if angle.abs() < 1e-9 {
        return shape.clone();
    }
    let c = angle.cos();
    let s = angle.sin();
    let rot = |p: Pt| -> Pt {
        let dx = p.x - cp.x;
        let dy = p.y - cp.y;
        Pt { x: cp.x + dx * c - dy * s, y: cp.y + dx * s + dy * c }
    };
    match shape.kind {
        CellShapeKind::Rect | CellShapeKind::Ellipse => {
            let b = shape_bounds(shape);
            let cx = b.x + b.w / 2.0;
            let cy = b.y + b.h / 2.0;
            if shape.kind == CellShapeKind::Rect {
                let corners = [
                    Pt { x: b.x, y: b.y },
                    Pt { x: b.x + b.w, y: b.y },
                    Pt { x: b.x + b.w, y: b.y + b.h },
                    Pt { x: b.x, y: b.y + b.h },
                ];
                CellShape {
                    kind: CellShapeKind::Freehand,
                    points: corners.iter().map(|p| rot(*p)).collect(),
                }
            } else {
                let pts = (0..ELLIPSE_SEGMENTS)
                    .map(|i| {
                        let th =
                            (2.0 * std::f64::consts::PI * i as f64) / ELLIPSE_SEGMENTS as f64;
                        rot(Pt {
                            x: cx + (b.w / 2.0) * th.cos(),
                            y: cy + (b.h / 2.0) * th.sin(),
                        })
                    })
                    .collect();
                CellShape { kind: CellShapeKind::Freehand, points: pts }
            }
        }
        _ => CellShape {
            kind: shape.kind,
            points: shape.points.iter().map(|p| rot(*p)).collect(),
        },
    }
}

/// Scale a cell's shape about a pivot (§6.38f — multi-use knob radial part).
/// Uniform scale keeps rect/ellipse axis-aligned, so the kind survives.
pub fn scale_cell_shape(shape: &CellShape, f: f64, cp: Pt) -> CellShape {
    if f <= 0.0 {
        return shape.clone();
    }
    CellShape {
        kind: shape.kind,
        points: shape
            .points
            .iter()
            .map(|p| Pt { x: cp.x + (p.x - cp.x) * f, y: cp.y + (p.y - cp.y) * f })
            .collect(),
    }
}

/// Scale + translate a shape so its bbox fills `box` (§6.38f — applying a
/// saved segment template replaces a cell's outline in place).
pub fn fit_shape_to_box(shape: &CellShape, b: Box) -> CellShape {
    let s = shape_bounds(shape);
    let fx = if s.w > 1e-9 { b.w / s.w } else { 1.0 };
    let fy = if s.h > 1e-9 { b.h / s.h } else { 1.0 };
    CellShape {
        kind: shape.kind,
        points: shape
            .points
            .iter()
            .map(|p| Pt { x: b.x + (p.x - s.x) * fx, y: b.y + (p.y - s.y) * fy })
            .collect(),
    }
}