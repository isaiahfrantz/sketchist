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

/// Signed area in screen coordinates (+x right, +y down): positive = visually
/// clockwise, where inward normal of directed edge (u -> v) is (-dy, dx).
pub fn polygon_signed_area(poly: &[Pt]) -> f64 {
    let n = poly.len();
    if n < 3 {
        return 0.0;
    }
    let mut s = 0.0;
    for i in 0..n {
        let a = poly[i];
        let b = poly[(i + 1) % n];
        s += a.x * b.y - b.x * a.y;
    }
    s * 0.5
}

fn clean_ring(poly: &[Pt]) -> Vec<Pt> {
    let mut out: Vec<Pt> = Vec::with_capacity(poly.len());
    for &p in poly {
        if out
            .last()
            .is_none_or(|q| (p.x - q.x).hypot(p.y - q.y) > 1e-5)
        {
            out.push(p);
        }
    }
    while out.len() > 1
        && (out[0].x - out.last().unwrap().x).hypot(out[0].y - out.last().unwrap().y) <= 1e-5
    {
        out.pop();
    }
    out
}

fn ensure_cw(poly: &[Pt]) -> Vec<Pt> {
    let mut r = clean_ring(poly);
    if polygon_signed_area(&r) < 0.0 {
        r.reverse();
    }
    r
}

fn simplify_collinear(poly: &[Pt]) -> Vec<Pt> {
    let mut pts = clean_ring(poly);
    let mut changed = true;
    while changed && pts.len() > 3 {
        changed = false;
        let n = pts.len();
        let mut next = Vec::with_capacity(n);
        for i in 0..n {
            let a = pts[(i + n - 1) % n];
            let b = pts[i];
            let c = pts[(i + 1) % n];
            let abx = b.x - a.x;
            let aby = b.y - a.y;
            let bcx = c.x - b.x;
            let bcy = c.y - b.y;
            let la = abx.hypot(aby);
            let lb = bcx.hypot(bcy);
            if la < 1e-4 || lb < 1e-4 {
                changed = true;
                continue;
            }
            let cross = (abx * bcy - aby * bcx).abs() / (la * lb);
            let dot = (abx * bcx + aby * bcy) / (la * lb);
            if cross < 1e-3 && dot > 0.0 {
                changed = true;
                continue;
            }
            next.push(b);
        }
        pts = next;
    }
    pts
}

fn line_intersect(p1: Pt, p2: Pt, p3: Pt, p4: Pt) -> Option<Pt> {
    let dx1 = p2.x - p1.x;
    let dy1 = p2.y - p1.y;
    let dx2 = p4.x - p3.x;
    let dy2 = p4.y - p3.y;
    let det = dx1 * dy2 - dy1 * dx2;
    if det.abs() < 1e-9 {
        return None;
    }
    let t = ((p3.x - p1.x) * dy2 - (p3.y - p1.y) * dx2) / det;
    Some(Pt { x: p1.x + t * dx1, y: p1.y + t * dy1 })
}

fn clean_micro_edges(poly: &[Pt], min_len: f64) -> Vec<Pt> {
    if poly.len() < 3 {
        return poly.to_vec();
    }
    let mut out: Vec<Pt> = Vec::with_capacity(poly.len());
    for &p in poly {
        if let Some(&last) = out.last() {
            if (p.x - last.x).hypot(p.y - last.y) < min_len {
                continue;
            }
        }
        out.push(p);
    }
    while out.len() > 3 {
        let first = out[0];
        let last = *out.last().unwrap();
        if (first.x - last.x).hypot(first.y - last.y) < min_len {
            out.pop();
        } else {
            break;
        }
    }
    out
}

/// Exact non-zero winding number for a (possibly self-intersecting) closed
/// polygon in screen coordinates (+X right, +Y down). Positive inside a CW loop.
fn winding_number_cw(p: Pt, poly: &[Pt]) -> i32 {
    let n = poly.len();
    if n < 3 {
        return 0;
    }
    let mut wn = 0i32;
    for i in 0..n {
        let a = poly[i];
        let b = poly[(i + 1) % n];
        if a.y <= p.y {
            if b.y > p.y && ((b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)) > 0.0 {
                wn += 1;
            }
        } else if b.y <= p.y && ((b.x - a.x) * (p.y - a.y) - (p.x - a.x) * (b.y - a.y)) < 0.0 {
            wn -= 1;
        }
    }
    wn
}

/// Subdivide a closed polygon against itself at all proper/touching crossings.
fn subdivide_self(poly: &[Pt]) -> Vec<(Pt, Pt)> {
    let n = poly.len();
    let mut segs = Vec::with_capacity(n);
    for i in 0..n {
        let a = poly[i];
        let b = poly[(i + 1) % n];
        let mut ts = vec![0.0_f64, 1.0_f64];
        for j in 0..n {
            if j == i || j == (i + 1) % n || (j + 1) % n == i {
                continue;
            }
            let c = poly[j];
            let d = poly[(j + 1) % n];
            for (t, _) in seg_intersect_params(a, b, c, d) {
                ts.push(t);
            }
        }
        ts.sort_by(|x, y| x.total_cmp(y));
        ts.dedup_by(|x, y| (*x - *y).abs() < 1e-6);
        for w in ts.windows(2) {
            let p0 = Pt { x: a.x + (b.x - a.x) * w[0], y: a.y + (b.y - a.y) * w[0] };
            let p1 = Pt { x: a.x + (b.x - a.x) * w[1], y: a.y + (b.y - a.y) * w[1] };
            if (p1.x - p0.x).hypot(p1.y - p0.y) > 1e-4 {
                segs.push((p0, p1));
            }
        }
    }
    segs
}

/// Trace the largest positive-area CW closed cycle from a set of directed
/// boundary segments.
fn trace_largest_cw_loop(kept: Vec<(Pt, Pt)>) -> Option<Vec<Pt>> {
    if kept.is_empty() {
        return None;
    }
    let mut verts: Vec<Pt> = Vec::new();
    let mut intern = |p: Pt| -> usize {
        for (i, v) in verts.iter().enumerate() {
            if (v.x - p.x).hypot(v.y - p.y) < 1e-2 {
                return i;
            }
        }
        let id = verts.len();
        verts.push(p);
        id
    };
    let mut edges: Vec<(usize, usize)> = Vec::new();
    for (u, v) in kept {
        let ui = intern(u);
        let vi = intern(v);
        if ui != vi && !edges.contains(&(ui, vi)) {
            edges.push((ui, vi));
        }
    }

    let mut used = vec![false; edges.len()];
    let mut best_loop: Vec<Pt> = Vec::new();
    let mut best_area = 0.0_f64;
    for start_idx in 0..edges.len() {
        if used[start_idx] {
            continue;
        }
        used[start_idx] = true;
        let (start_v, mut cur_v) = edges[start_idx];
        let mut prev_v = start_v;
        let mut ring = vec![verts[start_v], verts[cur_v]];
        let max_steps = edges.len() + 2;
        for _ in 0..max_steps {
            if cur_v == start_v {
                break;
            }
            let in_ang =
                (verts[prev_v].y - verts[cur_v].y).atan2(verts[prev_v].x - verts[cur_v].x);
            let mut next_edge: Option<(usize, f64)> = None;
            for (ei, &(eu, ev)) in edges.iter().enumerate() {
                if used[ei] || eu != cur_v {
                    continue;
                }
                let out_ang = (verts[ev].y - verts[eu].y).atan2(verts[ev].x - verts[eu].x);
                let mut turn = out_ang - in_ang;
                while turn <= 0.0 {
                    turn += std::f64::consts::TAU;
                }
                if next_edge.is_none_or(|(_, best_t)| turn < best_t) {
                    next_edge = Some((ei, turn));
                }
            }
            let Some((ei, _)) = next_edge else {
                break;
            };
            used[ei] = true;
            prev_v = cur_v;
            cur_v = edges[ei].1;
            if cur_v != start_v {
                ring.push(verts[cur_v]);
            }
        }
        if cur_v == start_v && ring.len() >= 3 {
            let area = polygon_signed_area(&ring);
            if area > best_area {
                best_area = area;
                best_loop = ring;
            }
        }
    }
    if best_area < 1.0 || best_loop.len() < 3 {
        return None;
    }
    Some(simplify_collinear(&clean_micro_edges(&best_loop, 0.5)))
}

/// Outward offset of a polygon by `d` using crisp mitered/beveled corners and
/// exact self-intersection resolution so concave notches, sharp tips, and
/// short/freehand edges always produce a clean, simple, smooth CW polygon.
pub fn inflate_polygon_miter(poly: &[Pt], d: f64) -> Vec<Pt> {
    let cleaned = simplify_collinear(&clean_micro_edges(poly, 1.5));
    let r = ensure_cw(&cleaned);
    let n = r.len();
    if n < 3 || d.abs() < 1e-9 {
        return r;
    }
    // For CW ring (signed_area > 0), outward normal of (a -> b) is (dy/l, -dx/l).
    let mut shifted: Vec<(Pt, Pt, Pt, Pt)> = Vec::with_capacity(n);
    for i in 0..n {
        let a = r[i];
        let b = r[(i + 1) % n];
        let dx = b.x - a.x;
        let dy = b.y - a.y;
        let l = dx.hypot(dy);
        if l < 1e-6 {
            continue;
        }
        let ux = dx / l;
        let uy = dy / l;
        let nx = uy * d;
        let ny = -ux * d;
        shifted.push((
            Pt { x: a.x + nx, y: a.y + ny },
            Pt { x: b.x + nx, y: b.y + ny },
            Pt { x: ux, y: uy },
            a,
        ));
    }
    let m = shifted.len();
    if m < 3 {
        return r;
    }
    let miter_limit = d.abs() * 1.85 + 1.0;
    let mut raw = Vec::with_capacity(m * 2);
    for i in 0..m {
        let (a1, a2, u_prev, _) = shifted[(i + m - 1) % m];
        let (b1, b2, u_curr, orig) = shifted[i];
        // In screen coords (+Y down), CW convex corner has cross(u_prev, u_curr) > 0.
        let cross = u_prev.x * u_curr.y - u_prev.y * u_curr.x;
        if cross > 1e-6 {
            if let Some(ix) = line_intersect(a1, a2, b1, b2) {
                if (ix.x - orig.x).hypot(ix.y - orig.y) <= miter_limit {
                    raw.push(ix);
                    continue;
                }
            }
            // Sharp acute convex corner: cap perpendicular to the outward
            // bisector at exact distance `d` from `orig` so the gutter never
            // spikes or pinches inward.
            let n1x = u_prev.y;
            let n1y = -u_prev.x;
            let n2x = u_curr.y;
            let n2y = -u_curr.x;
            let bx = n1x + n2x;
            let by = n1y + n2y;
            let bl = bx.hypot(by);
            if bl > 1e-6 {
                let ux = bx / bl;
                let uy = by / bl;
                let cap_pt = Pt { x: orig.x + ux * d, y: orig.y + uy * d };
                let cap_pt2 = Pt { x: cap_pt.x - uy, y: cap_pt.y + ux };
                if let (Some(c1), Some(c2)) = (
                    line_intersect(a1, a2, cap_pt, cap_pt2),
                    line_intersect(b1, b2, cap_pt, cap_pt2),
                ) {
                    raw.push(c1);
                    raw.push(c2);
                    continue;
                }
            }
            raw.push(a2);
            raw.push(b1);
        } else {
            // Reflex (concave) or near-straight corner: connect shifted edges
            // directly and let the self-intersection resolver trim cleanly.
            raw.push(a2);
            raw.push(b1);
        }
    }
    let raw = simplify_collinear(&clean_micro_edges(&raw, 0.25));
    if raw.len() < 3 {
        return r;
    }

    // Resolve any self-intersections (from reflex notches or short edges) by
    // subdividing `raw` against itself and keeping only the true outer boundary.
    let segs = subdivide_self(&raw);
    let d_thresh = (d - 0.5).max(0.0);
    let in_offset = |pt: Pt| -> bool {
        point_in_polygon(pt, &r)
            || winding_number_cw(pt, &raw) > 0
            || (d_thresh > 0.0
                && nearest_point_on_polygon(pt, &r).is_some_and(|nr| nr.dist < d_thresh))
    };
    let mut kept = Vec::with_capacity(segs.len());
    for (u, v) in segs {
        let dx = v.x - u.x;
        let dy = v.y - u.y;
        let l = dx.hypot(dy);
        if l < 1e-4 {
            continue;
        }
        let eps = (l * 0.05).clamp(1e-3, 0.25);
        // CW inward normal is (-dy/l, dx/l).
        let nx = (-dy / l) * eps;
        let ny = (dx / l) * eps;
        let mid = Pt { x: (u.x + v.x) * 0.5, y: (u.y + v.y) * 0.5 };
        if in_offset(Pt { x: mid.x + nx, y: mid.y + ny })
            && !in_offset(Pt { x: mid.x - nx, y: mid.y - ny })
        {
            kept.push((u, v));
        }
    }
    trace_largest_cw_loop(kept).unwrap_or(raw)
}

/// Shift non-margin (interior) edges of `poly` inward by `delta` (outward when
/// negative), keeping edges that sit on the outer border of `content_box`
/// pinned. Used when the user changes Page Setup `gutter` so existing cells
/// visibly widen or narrow their gutters in real time.
pub fn shift_interior_edges(poly: &[Pt], delta: f64, content_box: Box) -> Option<Vec<Pt>> {
    if delta.abs() < 1e-6 {
        return None;
    }
    let r = ensure_cw(poly);
    let n = r.len();
    if n < 3 {
        return None;
    }
    const TOL: f64 = 3.0;
    let left = content_box.x;
    let right = content_box.x + content_box.w;
    let top = content_box.y;
    let bottom = content_box.y + content_box.h;
    let on_margin = |a: Pt, b: Pt| -> bool {
        ((a.x - left).abs() <= TOL && (b.x - left).abs() <= TOL)
            || ((a.x - right).abs() <= TOL && (b.x - right).abs() <= TOL)
            || ((a.y - top).abs() <= TOL && (b.y - top).abs() <= TOL)
            || ((a.y - bottom).abs() <= TOL && (b.y - bottom).abs() <= TOL)
    };
    // CW ring inward normal is (-dy/l, dx/l).
    let mut shifted: Vec<(Pt, Pt)> = Vec::with_capacity(n);
    let mut any_shifted = false;
    for i in 0..n {
        let a = r[i];
        let b = r[(i + 1) % n];
        let dx = b.x - a.x;
        let dy = b.y - a.y;
        let l = dx.hypot(dy);
        if l < 1e-9 {
            continue;
        }
        let d = if on_margin(a, b) { 0.0 } else { any_shifted = true; delta };
        let nx = (-dy / l) * d;
        let ny = (dx / l) * d;
        shifted.push((Pt { x: a.x + nx, y: a.y + ny }, Pt { x: b.x + nx, y: b.y + ny }));
    }
    if !any_shifted || shifted.len() < 3 {
        return None;
    }
    let m = shifted.len();
    let mut out = Vec::with_capacity(m);
    for i in 0..m {
        let (a1, a2) = shifted[(i + m - 1) % m];
        let (b1, b2) = shifted[i];
        let pt = line_intersect(a1, a2, b1, b2).unwrap_or(a2);
        out.push(clamp_point_to_box(pt, content_box));
    }
    let clean = simplify_collinear(&out);
    if clean.len() < 3 || polygon_signed_area(&clean) < 400.0 {
        return None;
    }
    Some(clean)
}

fn poly_bbox(poly: &[Pt]) -> Option<(f64, f64, f64, f64)> {
    if poly.is_empty() {
        return None;
    }
    let mut x0 = f64::INFINITY;
    let mut y0 = f64::INFINITY;
    let mut x1 = f64::NEG_INFINITY;
    let mut y1 = f64::NEG_INFINITY;
    for p in poly {
        x0 = x0.min(p.x);
        y0 = y0.min(p.y);
        x1 = x1.max(p.x);
        y1 = y1.max(p.y);
    }
    Some((x0, y0, x1, y1))
}

fn seg_intersect_params(a: Pt, b: Pt, c: Pt, d: Pt) -> Vec<(f64, f64)> {
    let r_x = b.x - a.x;
    let r_y = b.y - a.y;
    let s_x = d.x - c.x;
    let s_y = d.y - c.y;
    let denom = r_x * s_y - r_y * s_x;
    let mut out = Vec::new();
    const EPS: f64 = 1e-7;
    if denom.abs() > 1e-9 {
        let qp_x = c.x - a.x;
        let qp_y = c.y - a.y;
        let t = (qp_x * s_y - qp_y * s_x) / denom;
        let u = (qp_x * r_y - qp_y * r_x) / denom;
        if (-EPS..=1.0 + EPS).contains(&t) && (-EPS..=1.0 + EPS).contains(&u) {
            out.push((t.clamp(0.0, 1.0), u.clamp(0.0, 1.0)));
        }
    } else {
        // Collinear overlap: project endpoints onto the other segment.
        let r2 = r_x * r_x + r_y * r_y;
        let s2 = s_x * s_x + s_y * s_y;
        if r2 < 1e-12 || s2 < 1e-12 {
            return out;
        }
        let cross = (c.x - a.x) * r_y - (c.y - a.y) * r_x;
        if cross.abs() / r2.sqrt() > 1e-5 {
            return out;
        }
        for (pt, u_val) in [(c, 0.0), (d, 1.0)] {
            let t = ((pt.x - a.x) * r_x + (pt.y - a.y) * r_y) / r2;
            if (-EPS..=1.0 + EPS).contains(&t) {
                out.push((t.clamp(0.0, 1.0), u_val));
            }
        }
        for (pt, t_val) in [(a, 0.0), (b, 1.0)] {
            let u = ((pt.x - c.x) * s_x + (pt.y - c.y) * s_y) / s2;
            if (-EPS..=1.0 + EPS).contains(&u) {
                out.push((t_val, u.clamp(0.0, 1.0)));
            }
        }
    }
    out
}

fn subdivide_edges(poly: &[Pt], other: &[Pt]) -> Vec<(Pt, Pt)> {
    let n = poly.len();
    let m = other.len();
    let mut segs = Vec::new();
    for i in 0..n {
        let a = poly[i];
        let b = poly[(i + 1) % n];
        let mut ts = vec![0.0_f64, 1.0_f64];
        for j in 0..m {
            let c = other[j];
            let d = other[(j + 1) % m];
            for (t, _) in seg_intersect_params(a, b, c, d) {
                ts.push(t);
            }
        }
        ts.sort_by(|x, y| x.total_cmp(y));
        ts.dedup_by(|x, y| (*x - *y).abs() < 1e-6);
        for w in ts.windows(2) {
            let p0 = Pt { x: a.x + (b.x - a.x) * w[0], y: a.y + (b.y - a.y) * w[0] };
            let p1 = Pt { x: a.x + (b.x - a.x) * w[1], y: a.y + (b.y - a.y) * w[1] };
            if (p1.x - p0.x).hypot(p1.y - p0.y) > 1e-4 {
                segs.push((p0, p1));
            }
        }
    }
    segs
}

/// Exact 2D polygon boolean difference `subject \ clip`.
/// - Returns `None` when `subject` and `clip` do not overlap (cell untouched).
/// - Returns `Some(vec![])` when `subject` is completely swallowed by `clip`.
/// - Returns `Some(poly)` with the reformed simple polygon wrapping around `clip`.
pub fn subtract_polygon(subject: &[Pt], clip: &[Pt]) -> Option<Vec<Pt>> {
    let a = ensure_cw(subject);
    let o = ensure_cw(clip);
    if a.len() < 3 || o.len() < 3 {
        return None;
    }
    let (ax0, ay0, ax1, ay1) = poly_bbox(&a)?;
    let (ox0, oy0, ox1, oy1) = poly_bbox(&o)?;
    if ax1 <= ox0 + 1e-5 || ox1 <= ax0 + 1e-5 || ay1 <= oy0 + 1e-5 || oy1 <= ay0 + 1e-5 {
        return None;
    }

    // Reversed clip (CCW): its "inward" (-dy, dx) normal points OUTSIDE clip,
    // which is INTO `subject \ clip`.
    let mut o_rev = o.clone();
    o_rev.reverse();

    let a_segs = subdivide_edges(&a, &o);
    let o_segs = subdivide_edges(&o_rev, &a);

    let in_diff = |p: Pt| -> bool { point_in_polygon(p, &a) && !point_in_polygon(p, &o) };
    let mut kept: Vec<(Pt, Pt)> = Vec::new();
    let mut a_dropped_any = false;
    for &(u, v) in &a_segs {
        let dx = v.x - u.x;
        let dy = v.y - u.y;
        let l = dx.hypot(dy);
        if l < 1e-4 {
            continue;
        }
        let eps = (l * 0.05).clamp(1e-3, 0.25);
        let nx = (-dy / l) * eps;
        let ny = (dx / l) * eps;
        let m = Pt { x: (u.x + v.x) * 0.5, y: (u.y + v.y) * 0.5 };
        if in_diff(Pt { x: m.x + nx, y: m.y + ny }) && !in_diff(Pt { x: m.x - nx, y: m.y - ny }) {
            kept.push((u, v));
        } else {
            a_dropped_any = true;
        }
    }
    let mut o_kept_any = false;
    for &(u, v) in &o_segs {
        let dx = v.x - u.x;
        let dy = v.y - u.y;
        let l = dx.hypot(dy);
        if l < 1e-4 {
            continue;
        }
        let eps = (l * 0.05).clamp(1e-3, 0.25);
        let nx = (-dy / l) * eps;
        let ny = (dx / l) * eps;
        let m = Pt { x: (u.x + v.x) * 0.5, y: (u.y + v.y) * 0.5 };
        if in_diff(Pt { x: m.x + nx, y: m.y + ny }) && !in_diff(Pt { x: m.x - nx, y: m.y - ny }) {
            o_kept_any = true;
            kept.push((u, v));
        }
    }

    if !a_dropped_any && !o_kept_any {
        return None; // truly disjoint (non-overlapping concave bboxes)
    }

    // Special case: clip sits strictly inside subject (creating an isolated
    // interior hole with no shared boundary). Connect clip to subject's nearest
    // edge with a thin channel so the reformed cell wraps cleanly as a C-shape.
    if !a_dropped_any && o_kept_any {
        let ocx = (ox0 + ox1) * 0.5;
        let ocy = (oy0 + oy1) * 0.5;
        let center = Pt { x: ocx, y: ocy };
        if let Some(near) = nearest_point_on_polygon(center, &a) {
            let dx = near.point.x - center.x;
            let dy = near.point.y - center.y;
            let l = dx.hypot(dy).max(1.0);
            let ux = dx / l;
            let uy = dy / l;
            let px = -uy * 4.0;
            let py = ux * 4.0;
            // Extend slightly past subject's boundary so it cuts cleanly open.
            let tip = Pt { x: near.point.x + ux * 4.0, y: near.point.y + uy * 4.0 };
            let slot = vec![
                Pt { x: center.x + px, y: center.y + py },
                Pt { x: tip.x + px, y: tip.y + py },
                Pt { x: tip.x - px, y: tip.y - py },
                Pt { x: center.x - px, y: center.y - py },
            ];
            if let Some(opened) = subtract_polygon(&a, &slot) {
                if opened.len() >= 3 {
                    return subtract_polygon(&opened, &o).or(Some(opened));
                }
            }
        }
    }

    if kept.is_empty() {
        return Some(Vec::new()); // completely swallowed
    }

    let Some(best_loop) = trace_largest_cw_loop(kept) else {
        return Some(Vec::new());
    };
    if polygon_signed_area(&best_loop) < 100.0 || best_loop.len() < 3 {
        return Some(Vec::new());
    }
    Some(best_loop)
}