//! Cell geometry over FFI (M3b): shapes, borders, repeat builder, clip masks
//! as flat point buffers (ARCHITECTURE_PLAN §"sync FFI (point buffers)").
use flutter_rust_bridge::frb;

use sketchist_core::cells::geometry as cg;
use sketchist_core::cells::linestyles::border_polylines;
use sketchist_core::cells::repeat::{build_repeat_cell, RepeatCellKind, RepeatCellSpec};
use sketchist_core::cells::templates;
use sketchist_core::cells::types::{BorderStyle, CellBorder, CellShape, CellShapeKind, Pt, Rgb};

#[frb]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PtDto {
    pub x: f64,
    pub y: f64,
}

#[frb]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CellKindDto {
    Rect,
    Ellipse,
    Polygon,
    Freehand,
}

#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct CellShapeDto {
    pub kind: CellKindDto,
    pub points: Vec<PtDto>,
}

#[frb]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BorderStyleDto {
    Solid,
    Calligraphy,
    Jagged,
    Dashed,
    None,
}

#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct CellBorderDto {
    pub style: BorderStyleDto,
    pub width: f64,
    pub nib_angle: Option<f64>,
    pub texture: bool,
    /// Border color (CORR-NEW-06.2: the DTO used to hardcode #101014);
    /// None keeps the historical default.
    pub color_r: Option<u8>,
    pub color_g: Option<u8>,
    pub color_b: Option<u8>,
}

#[frb]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct CellBoxDto {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

#[frb]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum RepeatKindDto {
    Rect,
    Ellipse,
    Polygon,
}

#[frb]
#[derive(Clone, Debug)]
pub struct RepeatSpecDto {
    pub kind: RepeatKindDto,
    pub segment: Vec<PtDto>,
    pub repeats: f64,
    pub sides: Option<i32>,
    pub w: f64,
    pub h: f64,
    pub rot: Option<f64>,
    pub edges: Option<i32>,
}

#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct TemplateDto {
    pub id: String,
    pub name: String,
}

fn kind_of(k: CellKindDto) -> CellShapeKind {
    match k {
        CellKindDto::Rect => CellShapeKind::Rect,
        CellKindDto::Ellipse => CellShapeKind::Ellipse,
        CellKindDto::Polygon => CellShapeKind::Polygon,
        CellKindDto::Freehand => CellShapeKind::Freehand,
    }
}

fn shape_of(d: &CellShapeDto) -> CellShape {
    CellShape {
        kind: kind_of(d.kind),
        points: d.points.iter().map(|p| Pt { x: p.x, y: p.y }).collect(),
    }
}

fn style_of(s: BorderStyleDto) -> BorderStyle {
    match s {
        BorderStyleDto::Solid => BorderStyle::Solid,
        BorderStyleDto::Calligraphy => BorderStyle::Calligraphy,
        BorderStyleDto::Jagged => BorderStyle::Jagged,
        BorderStyleDto::Dashed => BorderStyle::Dashed,
        BorderStyleDto::None => BorderStyle::None,
    }
}

fn border_of(d: &CellBorderDto) -> CellBorder {
    CellBorder {
        style: style_of(d.style),
        width: d.width,
        color: Rgb {
            r: d.color_r.unwrap_or(16),
            g: d.color_g.unwrap_or(16),
            b: d.color_b.unwrap_or(20),
        },
        nib_angle: d.nib_angle,
        texture: d.texture,
    }
}

fn repeat_kind_of(k: RepeatKindDto) -> RepeatCellKind {
    match k {
        RepeatKindDto::Rect => RepeatCellKind::Rect,
        RepeatKindDto::Ellipse => RepeatCellKind::Ellipse,
        RepeatKindDto::Polygon => RepeatCellKind::Polygon,
    }
}

fn flat(points: &[Pt]) -> Vec<f64> {
    points.iter().flat_map(|p| [p.x, p.y]).collect()
}

/// Flattened closed polygon of a shape ([x0,y0,x1,y1,...]).
#[frb]
pub fn cell_shape_polygon(shape: CellShapeDto) -> Vec<f64> {
    flat(&cg::shape_polygon(&shape_of(&shape)))
}

/// Axis-aligned bounds of a shape.
#[frb]
pub fn cell_shape_bounds(shape: CellShapeDto) -> CellBoxDto {
    let b = cg::shape_bounds(&shape_of(&shape));
    CellBoxDto { x: b.x, y: b.y, w: b.w, h: b.h }
}

/// Border render polylines, flattened per stroke.
#[frb]
pub fn cell_border_polylines(
    shape: CellShapeDto,
    border: CellBorderDto,
    seed: i32,
) -> Vec<Vec<f64>> {
    border_polylines(&shape_of(&shape), &border_of(&border), seed)
        .iter()
        .map(|pl| flat(pl))
        .collect()
}

/// Round-join outward offset of a flat polygon ([x,y,...]) by `d`.
#[frb]
pub fn cell_offset_polygon(points: Vec<f64>, d: f64) -> Vec<f64> {
    // chunks_exact: an odd-length buffer drops the trailing coordinate instead
    // of indexing out of bounds (BUG-RUST-03c)
    let poly: Vec<Pt> = points.chunks_exact(2).map(|c| Pt { x: c[0], y: c[1] }).collect();
    flat(&cg::offset_polygon(&poly, d))
}

/// Segment-stamp repeat cell builder; returns the flat freehand polygon.
#[frb]
pub fn cell_build_repeat(spec: RepeatSpecDto) -> Vec<f64> {
    let shape = build_repeat_cell(&RepeatCellSpec {
        kind: repeat_kind_of(spec.kind),
        segment: spec.segment.iter().map(|p| Pt { x: p.x, y: p.y }).collect(),
        repeats: spec.repeats,
        sides: spec.sides,
        w: spec.w,
        h: spec.h,
        rot: spec.rot,
        edges: spec.edges,
    });
    flat(&shape.points)
}

/// Alpha clip mask (w*h bytes) for a shape, edge-faded within `edge_tol`.
#[frb]
pub fn cell_clip_mask(shape: CellShapeDto, w: u32, h: u32, edge_tol: f64) -> Vec<u8> {
    // NEW-01/BUG-18: bound dimensions before allocating (32-bit overflow / OOM)
    const MAX_DIM: usize = 8192;
    let (w, h) = (w as usize, h as usize);
    if w == 0 || h == 0 || w > MAX_DIM || h > MAX_DIM {
        return Vec::new();
    }
    let Some(total) = w.checked_mul(h).and_then(|px| px.checked_mul(4)) else {
        return Vec::new();
    };
    let mut rgba = vec![0u8; total];
    cg::rasterize_shape_to_buffer(&shape_of(&shape), &mut rgba, w, h, None, edge_tol);
    rgba.iter().skip(3).step_by(4).copied().collect() // alpha channel
}

/// Stock template ids + names.
#[frb]
pub fn cell_templates() -> Vec<TemplateDto> {
    templates::TEMPLATES
        .iter()
        .map(|t| TemplateDto { id: t.id.to_string(), name: t.name.to_string() })
        .collect()
}

/// Shapes a stock template lays out on a w×h page.
#[frb]
pub fn cell_template_shapes(id: String, w: f64, h: f64) -> Vec<CellShapeDto> {
    match templates::get_template(&id) {
        Some(t) => (t.make)(w, h)
            .iter()
            .map(|c| CellShapeDto {
                kind: match c.shape.kind {
                    CellShapeKind::Rect => CellKindDto::Rect,
                    CellShapeKind::Ellipse => CellKindDto::Ellipse,
                    CellShapeKind::Polygon => CellKindDto::Polygon,
                    CellShapeKind::Freehand => CellKindDto::Freehand,
                },
                points: c
                    .shape
                    .points
                    .iter()
                    .map(|p| PtDto { x: p.x, y: p.y })
                    .collect(),
            })
            .collect(),
        None => Vec::new(),
    }
}

/// Page raster size the editor lays cells out on (matches the export page).
pub const CELL_PAGE_W: f64 = 1600.0;
pub const CELL_PAGE_H: f64 = 2200.0;

/// Stored cell shape JSON: `{kind, points: [flat x,y,...]}` in page space.
/// Rect/ellipse keep 2 points (corners / bbox), polygon+freehand a vertex list.
fn shape_to_json(shape: &CellShape) -> serde_json::Value {
    let kind = match shape.kind {
        CellShapeKind::Rect => "rect",
        CellShapeKind::Ellipse => "ellipse",
        CellShapeKind::Polygon => "polygon",
        CellShapeKind::Freehand => "freehand",
    };
    let mut pts = Vec::with_capacity(shape.points.len() * 2);
    for p in &shape.points {
        pts.push(p.x);
        pts.push(p.y);
    }
    serde_json::json!({ "kind": kind, "points": pts })
}

fn shape_kind_of(name: &str) -> Option<CellShapeKind> {
    match name {
        "rect" => Some(CellShapeKind::Rect),
        "ellipse" => Some(CellShapeKind::Ellipse),
        "polygon" => Some(CellShapeKind::Polygon),
        "freehand" => Some(CellShapeKind::Freehand),
        _ => None,
    }
}

/// Gutter clip (slice I): clear ink inside the content box that falls
/// outside every cell shape on the page ("the gaps between cells clip the
/// art"); returns the changed tiles for upload.
#[frb]
pub fn cells_clip_page(
    book_id: String,
    page_id: String,
    surface: u32,
) -> Vec<crate::stroke::DirtyTile> {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return Vec::new();
    }
    let shapes: Vec<CellShape> = crate::library::library(|l| {
        let Some(file) = l.load_book(&book_id) else {
            return Vec::new();
        };
        let Some(page) = file.pages.get(&page_id) else {
            return Vec::new();
        };
        page.cells
            .iter()
            .filter_map(|c| c.get("shape").and_then(parse_cell_shape))
            .collect()
    });
    if shapes.is_empty() {
        return Vec::new();
    }
    let w = CELL_PAGE_W as usize;
    let h = CELL_PAGE_H as usize;
    // Union mask of all cell shapes (alpha accumulates; edge_tol 0 = solid).
    let mut rgba = vec![0u8; w * h * 4];
    for shape in &shapes {
        cg::rasterize_shape_to_buffer(shape, &mut rgba, w, h, None, 0.0);
    }
    let content = cg::page_content_bounds(CELL_PAGE_W, CELL_PAGE_H, 0.04);
    let bx = content.x.floor() as i32;
    let by = content.y.floor() as i32;
    let bw = content.w.ceil() as i32;
    let bh = content.h.ceil() as i32;
    // keep = everything outside the box; inside the box only where a cell is.
    let mut allow = vec![1u8; (bw as usize) * (bh as usize)];
    for y in 0..bh {
        for x in 0..bw {
            let px = (bx + x) as usize;
            let py = (by + y) as usize;
            if px >= w || py >= h {
                continue;
            }
            if rgba[(py * w + px) * 4 + 3] == 0 {
                allow[(y * bw + x) as usize] = 0;
            }
        }
    }
    crate::surface::with_grid(surface, |grid| {
        let _ = grid.clip_inside(&allow, bw as usize, (bx, by, bw, bh));
        crate::stroke::drain_dirty(grid)
    })
    .unwrap_or_default()
}

/// Parse a stored cell `shape` JSON value into a core `CellShape`.
/// Accepts the unified `{kind, points: [flat x,y,...]}` form and the legacy
/// `{kind: "rect", x, y, w, h}` form (two diagonal corners).
pub(crate) fn parse_cell_shape(v: &serde_json::Value) -> Option<CellShape> {
    let kind = match v.get("kind").and_then(|k| k.as_str()).unwrap_or("rect") {
        "ellipse" => CellShapeKind::Ellipse,
        "polygon" => CellShapeKind::Polygon,
        "freehand" => CellShapeKind::Freehand,
        _ => CellShapeKind::Rect,
    };
    const MAX_POINTS: usize = 4096;
    const MAX_COORD: f64 = 100_000.0;
    let pts: Vec<Pt> = if let Some(flat) = v.get("points").and_then(|p| p.as_array()) {
        if flat.len() % 2 != 0 || flat.len() / 2 > MAX_POINTS {
            return None;
        }
        let nums: Vec<f64> = flat.iter().map(|n| n.as_f64().unwrap_or(f64::NAN)).collect();
        if nums.iter().any(|n| !n.is_finite() || n.abs() > MAX_COORD) {
            return None;
        }
        nums.as_chunks::<2>().0.iter().map(|p| Pt { x: p[0], y: p[1] }).collect()
    } else if let (Some(x), Some(y), Some(w), Some(h)) = (
        v.get("x").and_then(|n| n.as_f64()),
        v.get("y").and_then(|n| n.as_f64()),
        v.get("w").and_then(|n| n.as_f64()),
        v.get("h").and_then(|n| n.as_f64()),
    ) {
        vec![Pt { x, y }, Pt { x: x + w, y: y + h }]
    } else {
        return None;
    };
    if pts.len() < 2
        || pts.len() > MAX_POINTS
        || pts.iter().any(|p| {
            !p.x.is_finite()
                || !p.y.is_finite()
                || p.x.abs() > MAX_COORD
                || p.y.abs() > MAX_COORD
        })
    {
        return None;
    }
    Some(CellShape { kind, points: pts })
}

/// Apply a stock panel template (grid layouts) to a page; returns the new
/// cell ids. Geometry comes from `sketchist-core::cells::templates` (DESIGN §6.13).
#[frb]
pub fn cells_apply_template(
    book_id: String,
    page_id: String,
    template_id: String,
) -> Option<Vec<String>> {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return None;
    }
    let tmpl = templates::get_template(&template_id)?;
    crate::library::library(|l| {
        let mut file = l.load_book(&book_id)?;
        let page = file.pages.get_mut(&page_id)?;
        let mut ids = Vec::new();
        for c in (tmpl.make)(CELL_PAGE_W, CELL_PAGE_H) {
            let id = crate::library::allocate_cell_id(l, &book_id, &page_id, &page.cells);
            ids.push(id.clone());
            let sj = shape_to_json(&c.shape);
            page.cells.push(serde_json::json!({
                "id": id,
                "shape": sj.clone(),
                "baseShape": sj,
            }));
        }
        l.save_book(&mut file).ok()?;
        Some(ids)
    })
}

/// Parse a CSS hex `#RRGGBB` string into `[r, g, b]`; falls back to black.
pub(crate) fn normalize_hex_color(raw: &str) -> String {
    let s = raw.trim();
    let hex = s.strip_prefix('#').unwrap_or(s);
    if hex.len() == 6 && hex.chars().all(|c| c.is_ascii_hexdigit()) {
        format!("#{}", hex.to_ascii_uppercase())
    } else {
        sketchist_storage::default_border_color()
    }
}

pub(crate) fn hex_to_rgb(raw: &str) -> [u8; 3] {
    let norm = normalize_hex_color(raw);
    let h = &norm[1..];
    let r = u8::from_str_radix(&h[0..2], 16).unwrap_or(0x10);
    let g = u8::from_str_radix(&h[2..4], 16).unwrap_or(0x10);
    let b = u8::from_str_radix(&h[4..6], 16).unwrap_or(0x14);
    [r, g, b]
}

pub(crate) fn cell_gutter_enabled(cell: &serde_json::Value) -> bool {
    cell.get("gutterEnabled")
        .and_then(|v| v.as_bool())
        .unwrap_or(true)
}

fn cell_on_top(cell: &serde_json::Value) -> bool {
    cell.get("onTop").and_then(|v| v.as_bool()).unwrap_or(true)
}

fn cell_gutter_width(cell: &serde_json::Value, page_gutter: f64) -> f64 {
    cell.get("gutterWidth")
        .and_then(|v| v.as_f64())
        .filter(|v| v.is_finite())
        .map(|v| v.clamp(0.0, 200.0))
        .unwrap_or(page_gutter)
}

fn ensure_base_shapes(cells: &mut [serde_json::Value]) {
    for cell in cells.iter_mut() {
        if cell.get("baseShape").is_none() {
            if let Some(sh) = cell.get("shape").cloned() {
                cell["baseShape"] = sh;
            }
        }
    }
}

fn promote_cell_if_in_front(cells: &mut Vec<serde_json::Value>, cell_id: &str) {
    let Some(pos) = cells
        .iter()
        .position(|c| c.get("id").and_then(|v| v.as_str()) == Some(cell_id))
    else {
        return;
    };
    if cell_on_top(&cells[pos]) && pos + 1 < cells.len() {
        let item = cells.remove(pos);
        cells.push(item);
    }
}

/// Non-destructively recompute every cell's displayed `shape` from its clean
/// `baseShape` and the page's stacking order + `gutter`.
///
/// Rules:
/// - Cells with `gutterEnabled == false` keep their clean `baseShape` (free
///   overlap; they neither carve others nor get carved).
/// - Among `gutterEnabled == true` cells, priority is `(onTop ? 1 : 0, z_index)`
///   so any cell marked "In front" (`onTop == true`) sits in front of "Behind"
///   cells, and later/recently-edited cells sit in front of earlier ones.
/// - Every cell behind a higher-priority `gutterEnabled` cell is smoothly
///   reformed from its clean `baseShape` around the front cell's obstacle
///   (inflated by `gutter`). Moving, deleting, or toggling a front cell heals
///   behind cells cleanly with zero cumulative carving scars.
pub(crate) fn recompute_page_cells(cells: &mut [serde_json::Value], gutter: f64) {
    ensure_base_shapes(cells);
    let n = cells.len();
    if n == 0 {
        return;
    }
    let gutter = gutter.clamp(0.0, 200.0);

    // Precompute each cell's base polygon, obstacle polygon, gutter flag, and priority.
    let mut base_polys: Vec<Option<Vec<Pt>>> = Vec::with_capacity(n);
    let mut obstacles: Vec<Option<Vec<Pt>>> = Vec::with_capacity(n);
    let mut gutter_flags: Vec<bool> = Vec::with_capacity(n);
    let mut priorities: Vec<(u8, usize)> = Vec::with_capacity(n);

    for (idx, cell) in cells.iter().enumerate() {
        let g_on = cell_gutter_enabled(cell);
        gutter_flags.push(g_on);
        priorities.push((u8::from(cell_on_top(cell)), idx));
        let poly = cell
            .get("baseShape")
            .and_then(parse_cell_shape)
            .map(|s| cg::shape_polygon(&s))
            .filter(|p| p.len() >= 3);
        let obs = if g_on {
            let cell_g = cell_gutter_width(cell, gutter);
            poly.as_ref().map(|p| {
                if cell_g > 0.0 {
                    cg::inflate_polygon_miter(p, cell_g)
                } else {
                    p.clone()
                }
            })
        } else {
            None
        };
        base_polys.push(poly);
        obstacles.push(obs);
    }

    for i in 0..n {
        if !gutter_flags[i] {
            if let Some(base) = cells[i].get("baseShape").cloned() {
                cells[i]["shape"] = base;
            }
            continue;
        }
        let Some(mut cur_poly) = base_polys[i].clone() else {
            continue;
        };
        let mut modified = false;
        let my_prio = priorities[i];
        for j in 0..n {
            if i == j || !gutter_flags[j] || priorities[j] <= my_prio {
                continue;
            }
            let Some(ref obs) = obstacles[j] else {
                continue;
            };
            if let Some(reformed) = cg::subtract_polygon(&cur_poly, obs) {
                if reformed.len() >= 3 {
                    cur_poly = reformed;
                    modified = true;
                }
            }
        }
        if modified {
            cells[i]["shape"] = shape_to_json(&CellShape {
                kind: CellShapeKind::Polygon,
                points: cur_poly,
            });
        } else if let Some(base) = cells[i].get("baseShape").cloned() {
            cells[i]["shape"] = base;
        }
    }
}

/// Reflow existing `gutterEnabled` cells when the page-wide `gutter` setting
/// changes so the gutter slider has an immediate visible effect.
pub(crate) fn reflow_page_gutter(
    cells: &mut [serde_json::Value],
    old_gutter: f64,
    new_gutter: f64,
) {
    ensure_base_shapes(cells);
    if (new_gutter - old_gutter).abs() < 1e-6 {
        return;
    }
    let delta = (new_gutter - old_gutter) * 0.5;
    let content = cg::page_content_bounds(CELL_PAGE_W, CELL_PAGE_H, 0.04);
    for cell in cells.iter_mut() {
        if !cell_gutter_enabled(cell) {
            continue;
        }
        let Some(shape) = cell.get("baseShape").and_then(parse_cell_shape) else {
            continue;
        };
        let poly = cg::shape_polygon(&shape);
        if let Some(shifted) = cg::shift_interior_edges(&poly, delta, content) {
            let next_json = shape_to_json(&CellShape {
                kind: CellShapeKind::Polygon,
                points: shifted,
            });
            cell["baseShape"] = next_json.clone();
            cell["shape"] = next_json;
        }
    }
    recompute_page_cells(cells, new_gutter);
}

/// Place one cell from a kind + flat page-space points (polygon tool, import).
/// Existing `gutterEnabled` cells automatically reform around the new cell.
#[frb]
pub fn cells_add_shape(
    book_id: String,
    page_id: String,
    kind: String,
    points: Vec<f64>,
) -> Option<String> {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return None;
    }
    let shape_kind = shape_kind_of(&kind)?;
    if points.is_empty()
        || points.len() % 2 != 0
        || points.len() > 16_384
        || !points.iter().all(|v| v.is_finite() && v.abs() <= 100_000.0)
    {
        return None;
    }
    let shape = CellShape {
        kind: shape_kind,
        points: points
            .chunks_exact(2)
            .map(|p| Pt { x: p[0], y: p[1] })
            .collect(),
    };
    crate::library::library(|l| {
        let mut file = l.load_book(&book_id)?;
        let page = file.pages.get_mut(&page_id)?;
        let id = crate::library::allocate_cell_id(l, &book_id, &page_id, &page.cells);
        let sj = shape_to_json(&shape);
        page.cells.push(serde_json::json!({
            "id": id,
            "shape": sj.clone(),
            "baseShape": sj,
        }));
        let gutter = page.setup.gutter;
        recompute_page_cells(&mut page.cells, gutter);
        l.save_book(&mut file).ok()?;
        Some(id)
    })
}

/// Uniform rows×cols panel grid inside the page content box (4% margin), with
/// a consistent gutter; returns the new cell ids row-major.
#[frb]
pub fn cells_add_grid(
    book_id: String,
    page_id: String,
    rows: i32,
    cols: i32,
    gutter: f64,
) -> Option<Vec<String>> {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return None;
    }
    let rows = rows.clamp(1, 12) as usize;
    let cols = cols.clamp(1, 12) as usize;
    let gutter = gutter.clamp(0.0, 200.0);
    let content = cg::page_content_bounds(CELL_PAGE_W, CELL_PAGE_H, 0.04);
    let cw = (content.w - (cols - 1) as f64 * gutter) / cols as f64;
    let ch = (content.h - (rows - 1) as f64 * gutter) / rows as f64;
    if cw <= 1.0 || ch <= 1.0 {
        return None;
    }
    let mut shapes = Vec::with_capacity(rows * cols);
    for r in 0..rows {
        for c in 0..cols {
            let x = content.x + c as f64 * (cw + gutter);
            let y = content.y + r as f64 * (ch + gutter);
            shapes.push(CellShape {
                kind: CellShapeKind::Rect,
                points: vec![Pt { x, y }, Pt { x: x + cw, y: y + ch }],
            });
        }
    }
    crate::library::library(|l| {
        let mut file = l.load_book(&book_id)?;
        let page = file.pages.get_mut(&page_id)?;
        let mut ids = Vec::new();
        for shape in &shapes {
            let id = crate::library::allocate_cell_id(l, &book_id, &page_id, &page.cells);
            ids.push(id.clone());
            let sj = shape_to_json(shape);
            page.cells.push(serde_json::json!({
                "id": id,
                "shape": sj.clone(),
                "baseShape": sj,
            }));
        }
        l.save_book(&mut file).ok()?;
        Some(ids)
    })
}

/// Move one vertex of a stored cell shape (drag-edit), clamped to the page.
/// Rect cells automatically promote to 4-vertex polygons so every corner is
/// independently editable. After the edit, overlapped `gutterEnabled` cells
/// reform around the edited cell (including the page gutter).
#[frb]
pub fn cells_move_vertex(
    book_id: String,
    page_id: String,
    cell_id: String,
    index: u32,
    x: f64,
    y: f64,
) -> bool {
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return false;
    }
    crate::library::library(|l| {
        let mut file = l.load_book(&book_id)?;
        let page = file.pages.get_mut(&page_id)?;
        let Some(cell) = page
            .cells
            .iter_mut()
            .find(|c| c["id"].as_str() == Some(cell_id.as_str()))
        else {
            return Some(false);
        };
        let Some(parsed) = cell.get("shape").and_then(parse_cell_shape) else {
            return Some(false);
        };
        // Freehand cells support only move/resize/rotate/flip — never
        // individual vertex pulling.
        if parsed.kind == CellShapeKind::Freehand {
            return Some(false);
        }
        // Promote 2-point rects to 4-corner polygons so all 4 corners can be
        // dragged independently into arbitrary quadrilaterals.
        let mut pts = if parsed.kind == CellShapeKind::Rect {
            cg::shape_polygon(&parsed)
        } else {
            parsed.points
        };
        if index as usize >= pts.len() {
            return Some(false);
        }
        let page_box = cg::Box {
            x: 0.0,
            y: 0.0,
            w: CELL_PAGE_W,
            h: CELL_PAGE_H,
        };
        if !x.is_finite() || !y.is_finite() {
            return None;
        }
        pts[index as usize] = cg::clamp_point_to_box(Pt { x, y }, page_box);
        let next_kind = if parsed.kind == CellShapeKind::Rect {
            CellShapeKind::Polygon
        } else {
            parsed.kind
        };
        let next_json = shape_to_json(&CellShape {
            kind: next_kind,
            points: pts,
        });
        cell["shape"] = next_json.clone();
        cell["baseShape"] = next_json;
        promote_cell_if_in_front(&mut page.cells, &cell_id);
        let gutter = page.setup.gutter;
        recompute_page_cells(&mut page.cells, gutter);
        l.save_book(&mut file).ok()?;
        Some(true)
    })
    .unwrap_or(false)
}

/// Replace a cell's full shape (move, resize/enlarge/shrink, rotate, flip, or
/// multi-point update), clamping into the page box and dynamically reforming
/// overlapped `gutterEnabled` cells around the new shape.
#[frb]
pub fn cells_update_shape(
    book_id: String,
    page_id: String,
    cell_id: String,
    kind: String,
    points: Vec<f64>,
) -> bool {
    if !sketchist_storage::valid_id(&book_id)
        || !sketchist_storage::valid_id(&page_id)
        || !sketchist_storage::valid_id(&cell_id)
    {
        return false;
    }
    let Some(shape_kind) = shape_kind_of(&kind) else {
        return false;
    };
    if points.len() < 4 || points.len() % 2 != 0 || points.iter().any(|v| !v.is_finite()) {
        return false;
    }
    let page_box = cg::Box {
        x: 0.0,
        y: 0.0,
        w: CELL_PAGE_W,
        h: CELL_PAGE_H,
    };
    let raw_shape = CellShape {
        kind: shape_kind,
        points: points
            .chunks_exact(2)
            .map(|p| Pt { x: p[0], y: p[1] })
            .collect(),
    };
    let shifted = cg::clamp_shape_to_box(&raw_shape, page_box);
    let clamped = CellShape {
        kind: shifted.kind,
        points: shifted
            .points
            .into_iter()
            .map(|p| cg::clamp_point_to_box(p, page_box))
            .collect(),
    };
    crate::library::library(|l| {
        let mut file = l.load_book(&book_id)?;
        let page = file.pages.get_mut(&page_id)?;
        let Some(cell) = page
            .cells
            .iter_mut()
            .find(|c| c["id"].as_str() == Some(cell_id.as_str()))
        else {
            return Some(false);
        };
        let next_json = shape_to_json(&clamped);
        cell["shape"] = next_json.clone();
        cell["baseShape"] = next_json;
        promote_cell_if_in_front(&mut page.cells, &cell_id);
        let gutter = page.setup.gutter;
        recompute_page_cells(&mut page.cells, gutter);
        l.save_book(&mut file).ok()?;
        Some(true)
    })
    .unwrap_or(false)
}

/// Pure in-memory preview of how all other `gutterEnabled` cells reform around
/// `active_id` during a live move/resize/rotate/vertex drag (runs against the
/// pre-drag snapshot so moving back restores neighbors without leaving trails).
#[frb]
pub fn cells_preview_reform(
    cells_json: Vec<String>,
    active_id: String,
    kind: String,
    points: Vec<f64>,
    gutter: f64,
) -> Vec<String> {
    let Some(shape_kind) = shape_kind_of(&kind) else {
        return cells_json;
    };
    if points.len() < 4 || points.len() % 2 != 0 || points.iter().any(|v| !v.is_finite()) {
        return cells_json;
    }
    let mut cells: Vec<serde_json::Value> = cells_json
        .iter()
        .filter_map(|s| serde_json::from_str(s).ok())
        .collect();
    if cells.len() != cells_json.len() {
        return cells_json;
    }
    let page_box = cg::Box {
        x: 0.0,
        y: 0.0,
        w: CELL_PAGE_W,
        h: CELL_PAGE_H,
    };
    let raw_shape = CellShape {
        kind: shape_kind,
        points: points
            .chunks_exact(2)
            .map(|p| Pt { x: p[0], y: p[1] })
            .collect(),
    };
    let shifted = cg::clamp_shape_to_box(&raw_shape, page_box);
    let clamped = CellShape {
        kind: shifted.kind,
        points: shifted
            .points
            .into_iter()
            .map(|p| cg::clamp_point_to_box(p, page_box))
            .collect(),
    };
    if let Some(cell) = cells
        .iter_mut()
        .find(|c| c["id"].as_str() == Some(active_id.as_str()))
    {
        let next_json = shape_to_json(&clamped);
        cell["shape"] = next_json.clone();
        cell["baseShape"] = next_json;
    }
    promote_cell_if_in_front(&mut cells, &active_id);
    recompute_page_cells(&mut cells, gutter.clamp(0.0, 200.0));
    cells.iter().map(|c| c.to_string()).collect()
}

/// Update per-cell border width/color overrides, gutter toggle, custom gutter
/// width override, overlap stacking (`on_top` / in-front vs behind), and the
/// border line style (`border_style`: solid|calligraphy|jagged|dashed|none,
/// with `border_nib_angle` radians for calligraphy and the `border_texture`
/// rough-stroke flag). Passing `None` for `border_width`, `border_color`, or
/// `gutter_width` clears that override to inherit the page-wide default;
/// `None` for the style/nib/texture keys **keeps** the existing value (the
/// inline bar and undo-restore call without them). Also updates cell z-order.
#[allow(clippy::too_many_arguments)]
#[frb]
pub fn cells_set_style(
    book_id: String,
    page_id: String,
    cell_id: String,
    border_width: Option<f64>,
    border_color: Option<String>,
    gutter_enabled: bool,
    gutter_width: Option<f64>,
    on_top: bool,
    border_style: Option<String>,
    border_nib_angle: Option<f64>,
    border_texture: Option<bool>,
) -> bool {
    if !sketchist_storage::valid_id(&book_id)
        || !sketchist_storage::valid_id(&page_id)
        || !sketchist_storage::valid_id(&cell_id)
    {
        return false;
    }
    crate::library::library(|l| {
        let mut file = l.load_book(&book_id)?;
        let page = file.pages.get_mut(&page_id)?;
        let Some(pos) = page
            .cells
            .iter()
            .position(|c| c["id"].as_str() == Some(cell_id.as_str()))
        else {
            return Some(false);
        };
        let Some(obj) = page.cells[pos].as_object_mut() else {
            return Some(false);
        };
        match border_width {
            Some(w) if w.is_finite() => {
                obj.insert(
                    "borderWidth".to_string(),
                    serde_json::json!(w.clamp(0.0, 24.0)),
                );
            }
            _ => {
                obj.remove("borderWidth");
            }
        }
        match border_color {
            Some(ref c) if !c.trim().is_empty() => {
                obj.insert(
                    "borderColor".to_string(),
                    serde_json::json!(normalize_hex_color(c)),
                );
            }
            _ => {
                obj.remove("borderColor");
            }
        }
        obj.insert("gutterEnabled".to_string(), serde_json::json!(gutter_enabled));
        match gutter_width {
            Some(gw) if gw.is_finite() => {
                obj.insert(
                    "gutterWidth".to_string(),
                    serde_json::json!(gw.clamp(0.0, 200.0)),
                );
            }
            _ => {
                obj.remove("gutterWidth");
            }
        }
        obj.insert("onTop".to_string(), serde_json::json!(on_top));
        // Border line style + calligraphy nib + texture flag (§6.38f; TS
        // linestyles parity). Unlike width/color/gutter, `None` means "keep
        // the existing value" — the inline bar and undo-restore call this
        // without style arguments and must not wipe a cell's style; the style
        // dialog always sends an explicit choice ("solid" is the default, so
        // writing it is equivalent to clearing).
        if let Some(ref s) = border_style {
            if matches!(
                s.as_str(),
                "solid" | "calligraphy" | "jagged" | "dashed" | "none"
            ) {
                obj.insert("borderStyle".to_string(), serde_json::json!(s));
            }
        }
        if let Some(nib) = border_nib_angle {
            if nib.is_finite() {
                obj.insert("borderNibAngle".to_string(), serde_json::json!(nib));
            }
        }
        if let Some(tex) = border_texture {
            obj.insert("borderTexture".to_string(), serde_json::json!(tex));
        }
        // Keep z-order aligned with In front (end of list) / Behind (start).
        let item = page.cells.remove(pos);
        if on_top {
            page.cells.push(item);
        } else {
            page.cells.insert(0, item);
        }
        let gutter = page.setup.gutter;
        recompute_page_cells(&mut page.cells, gutter);
        l.save_book(&mut file).ok()?;
        Some(true)
    })
    .unwrap_or(false)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn rect_dto() -> CellShapeDto {
        CellShapeDto {
            kind: CellKindDto::Rect,
            points: vec![PtDto { x: 0.0, y: 0.0 }, PtDto { x: 4.0, y: 2.0 }],
        }
    }

    #[test]
    fn polygon_and_bounds_cross_the_boundary() {
        assert_eq!(
            cell_shape_polygon(rect_dto()),
            vec![0.0, 0.0, 4.0, 0.0, 4.0, 2.0, 0.0, 2.0]
        );
        let b = cell_shape_bounds(rect_dto());
        assert_eq!((b.x, b.y, b.w, b.h), (0.0, 0.0, 4.0, 2.0));
    }

    #[test]
    fn border_polylines_and_offset_cross_the_boundary() {
        let border = CellBorderDto {
            style: BorderStyleDto::Solid,
            width: 4.0,
            nib_angle: None,
            texture: false,
            color_r: None,
            color_g: None,
            color_b: None,
        };
        let lines = cell_border_polylines(rect_dto(), border, 1337);
        assert_eq!(lines.len(), 1);
        assert_eq!(lines[0], vec![0.0, 0.0, 4.0, 0.0, 4.0, 2.0, 0.0, 2.0]);
        let off = cell_offset_polygon(vec![0.0, 0.0, 100.0, 0.0, 100.0, 50.0, 0.0, 50.0], 10.0);
        // outward growth: bounds -10..110 / -10..60
        let xs: Vec<f64> = off.iter().step_by(2).copied().collect();
        let ys: Vec<f64> = off.iter().skip(1).step_by(2).copied().collect();
        assert!((xs.iter().cloned().fold(f64::INFINITY, f64::min) + 10.0).abs() < 1e-9);
        assert!((ys.iter().cloned().fold(f64::INFINITY, f64::min) + 10.0).abs() < 1e-9);
    }

    #[test]
    fn repeat_and_templates_cross_the_boundary() {
        let spec = RepeatSpecDto {
            kind: RepeatKindDto::Rect,
            segment: vec![PtDto { x: 0.0, y: 0.0 }, PtDto { x: 10.0, y: 0.0 }],
            repeats: 2.0,
            sides: None,
            w: 200.0,
            h: 100.0,
            rot: None,
            edges: None,
        };
        let flat = cell_build_repeat(spec);
        assert_eq!(flat.len(), 4 * 2 * 48 * 2);
        let ids: Vec<String> = cell_templates().iter().map(|t| t.id.clone()).collect();
        assert!(ids.contains(&"grid-3x3".to_string()));
        let shapes = cell_template_shapes("single".to_string(), 1600.0, 2200.0);
        assert_eq!(shapes.len(), 1);
        assert_eq!(shapes[0].kind, CellKindDto::Rect);
        assert!(cell_template_shapes("nope".to_string(), 10.0, 10.0).is_empty());
    }

    #[test]
    fn clip_mask_is_one_byte_per_pixel() {
        let mask = cell_clip_mask(rect_dto(), 8, 4, 0.0);
        assert_eq!(mask.len(), 32);
        assert_eq!(mask[1], 255); // inside (1.5, 0.5)
        assert_eq!(mask[(3 * 8 + 7) as usize], 0); // outside
    }

    #[test]
    fn offset_polygon_odd_length_does_not_panic() {
        // BUG-RUST-03c: chunks_exact drops the trailing odd coordinate
        let out = cell_offset_polygon(vec![0.0, 0.0, 10.0], 2.0);
        assert_eq!(out, vec![0.0, 0.0]);
    }

    #[test]
    fn clip_mask_guards_degenerate_and_huge_dims() {
        // NEW-01/BUG-18: no overflow panic / OOM on bogus dims
        let shape = rect_dto();
        assert!(cell_clip_mask(shape.clone(), 0, 4, 0.0).is_empty());
        assert!(cell_clip_mask(shape, 1_000_000, 4, 0.0).is_empty());
    }

    // -- library-backed cell placement (template picker / grid / shapes) --

    use crate::library::{
        library_add_page, library_configure_storage, library_create_book, set_config_dir_for_test,
        TEST_LOCK,
    };

    fn setup(tag: &str) -> (String, String) {
        let root = std::env::temp_dir().join(format!("gpen-cells-{tag}-{}", std::process::id()));
        let conf =
            std::env::temp_dir().join(format!("gpen-cells-conf-{tag}-{}", std::process::id()));
        set_config_dir_for_test(conf);
        assert!(library_configure_storage(root.to_string_lossy().into_owned()));
        let book = library_create_book("Cells".to_string()).expect("book");
        let page = library_add_page(book.id.clone()).expect("page");
        (book.id, page.id)
    }

    /// Border line style + nib + texture keys: explicit values persist,
    /// `None` keeps existing values (the inline bar / undo-restore call
    /// sites), unknown style strings are ignored, "none" is valid.
    #[test]
    fn set_style_persists_border_style_nib_texture() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let (book, page) = setup("border-style");
        let cell = cells_add_shape(
            book.clone(),
            page.clone(),
            "rect".into(),
            vec![100.0, 100.0, 500.0, 500.0],
        )
        .unwrap();
        let style_of = |b: &str, page: &str, s: Option<&str>, nib: Option<f64>, t: Option<bool>| {
            cells_set_style(
                b.into(), page.into(), cell.clone(),
                None, None, true, None, true,
                s.map(|v| v.to_string()), nib, t,
            )
        };
        // Explicit style: dashed + nib + texture.
        assert!(style_of(&book, &page, Some("dashed"), Some(std::f64::consts::FRAC_PI_4), Some(true)));
        let cells = crate::library::library_cells(book.clone(), page.clone());
        let v: serde_json::Value = serde_json::from_str(&cells[0]).unwrap();
        assert_eq!(v["id"], cell);
        assert_eq!(v["borderStyle"], "dashed");
        assert_eq!(v["borderTexture"], true);
        assert!((v["borderNibAngle"].as_f64().unwrap() - std::f64::consts::FRAC_PI_4).abs() < 1e-9);
        // A width-only update (inline-bar path) must NOT wipe the style keys.
        assert!(cells_set_style(
            book.clone(), page.clone(), cell.clone(),
            Some(6.0), None, true, None, true,
            None, None, None
        ));
        let cells = crate::library::library_cells(book.clone(), page.clone());
        let v: serde_json::Value = serde_json::from_str(&cells[0]).unwrap();
        assert_eq!(v["borderWidth"], 6.0);
        assert_eq!(v["borderStyle"], "dashed", "None keeps the style");
        assert_eq!(v["borderTexture"], true, "None keeps the texture");
        // Unknown style strings are ignored; the texture toggle still applies.
        assert!(style_of(&book, &page, Some("sparkly"), None, Some(false)));
        let cells = crate::library::library_cells(book.clone(), page.clone());
        let v: serde_json::Value = serde_json::from_str(&cells[0]).unwrap();
        assert_eq!(v["borderStyle"], "dashed", "unknown style ignored");
        assert_eq!(v["borderTexture"], false, "texture toggle applies");
        // "none" is a valid style (renders no border).
        assert!(style_of(&book, &page, Some("none"), None, None));
        let cells = crate::library::library_cells(book, page);
        let v: serde_json::Value = serde_json::from_str(&cells[0]).unwrap();
        assert_eq!(v["borderStyle"], "none");
    }

    #[test]
    fn template_applies_nine_panel_grid() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let (book, page) = setup("tmpl");
        let ids = cells_apply_template(book.clone(), page.clone(), "grid-3x3".to_string())
            .expect("ids");
        assert_eq!(ids.len(), 9);
        let mut sorted = ids.clone();
        sorted.sort();
        sorted.dedup();
        assert_eq!(sorted.len(), 9, "cell ids must stay unique");
        let cells = crate::library::library_cells(book.clone(), page.clone());
        assert_eq!(cells.len(), 9);
        let first: serde_json::Value = serde_json::from_str(&cells[0]).unwrap();
        assert_eq!(first["shape"]["kind"], "rect");
        assert_eq!(
            first["shape"]["points"].as_array().map(|p| p.len()),
            Some(4),
            "rect shape stores 2 corners flat"
        );
        // unknown template ids are rejected, not silently empty
        assert!(cells_apply_template(book, page, "nope".to_string()).is_none());
    }

    #[test]
    fn grid_builder_respects_gutter_and_content_box() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let (book, page) = setup("grid");
        let ids = cells_add_grid(book.clone(), page.clone(), 2, 3, 20.0).expect("ids");
        assert_eq!(ids.len(), 6);
        let cells = crate::library::library_cells(book.clone(), page.clone());
        let vals: Vec<serde_json::Value> =
            cells.iter().map(|c| serde_json::from_str(c).unwrap()).collect();
        let x = |i: usize| vals[i]["shape"]["points"][0].as_f64().unwrap();
        let y = |i: usize| vals[i]["shape"]["points"][1].as_f64().unwrap();
        let w = |i: usize| vals[i]["shape"]["points"][2].as_f64().unwrap() - x(i);
        let h = |i: usize| vals[i]["shape"]["points"][3].as_f64().unwrap() - y(i);
        // consistent gutter between columns and rows
        assert!((x(1) - (x(0) + w(0)) - 20.0).abs() < 1e-6);
        assert!((x(2) - (x(1) + w(1)) - 20.0).abs() < 1e-6);
        assert!((y(3) - (y(0) + h(0)) - 20.0).abs() < 1e-6);
        // uniform cell size + inside the 4% content box
        assert!((w(0) - w(1)).abs() < 1e-6 && (w(1) - w(2)).abs() < 1e-6);
        let m = CELL_PAGE_W * 0.04;
        assert!(x(0) >= m - 1e-6);
        assert!(x(2) + w(2) <= CELL_PAGE_W - m + 1e-6);
        // degenerate grids are refused instead of producing zero-size cells
        assert!(cells_add_grid(book, page, 1, 12, 200.0).is_none());
    }

    #[test]
    fn add_shape_round_trips_polygon_points() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let (book, page) = setup("shape");
        let id = cells_add_shape(
            book.clone(),
            page.clone(),
            "polygon".to_string(),
            vec![10.0, 10.0, 80.0, 20.0, 40.0, 90.0],
        )
        .expect("id");
        let cells = crate::library::library_cells(book.clone(), page.clone());
        assert_eq!(cells.len(), 1);
        let v: serde_json::Value = serde_json::from_str(&cells[0]).unwrap();
        assert_eq!(v["id"], id);
        assert_eq!(v["shape"]["kind"], "polygon");
        assert_eq!(
            v["shape"]["points"],
            serde_json::json!([10.0, 10.0, 80.0, 20.0, 40.0, 90.0])
        );
        // bad kind / odd point count are refused
        assert!(cells_add_shape(book.clone(), page.clone(), "blob".to_string(), vec![1.0]).is_none());
        assert!(cells_add_shape(book, page, "rect".to_string(), vec![1.0, 2.0, 3.0]).is_none());
    }

    #[test]
    fn move_vertex_clamps_and_persists() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let (book, page) = setup("vert");
        let id = cells_add_shape(
            book.clone(),
            page.clone(),
            "polygon".to_string(),
            vec![10.0, 10.0, 80.0, 20.0, 40.0, 90.0],
        )
        .expect("id");
        assert!(cells_move_vertex(
            book.clone(),
            page.clone(),
            id.clone(),
            1,
            5000.0,
            -20.0
        ));
        let cells = crate::library::library_cells(book.clone(), page.clone());
        let v: serde_json::Value = serde_json::from_str(&cells[0]).unwrap();
        let pts = v["shape"]["points"].as_array().unwrap();
        assert_eq!(pts[2], serde_json::json!(CELL_PAGE_W)); // x clamped
        assert_eq!(pts[3], serde_json::json!(0.0)); // y clamped
        assert_eq!(pts[0], serde_json::json!(10.0)); // untouched vertex
        // out-of-range vertex index is refused
        assert!(!cells_move_vertex(book, page, id, 9, 1.0, 1.0));
    }

    #[test]
    fn gutter_clip_clears_only_the_gaps() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let (book, page) = setup("clip");
        cells_add_shape(
            book.clone(),
            page.clone(),
            "rect".to_string(),
            vec![100.0, 100.0, 300.0, 300.0],
        )
        .unwrap();
        let surf = crate::surface::surface_open(CELL_PAGE_W as u32, CELL_PAGE_H as u32);
        // ink inside the cell, in the gutter (content box, no cell), margin
        crate::selection::page_stamp(surf, 200, 200, 0, 0, 0);
        crate::selection::page_stamp(surf, 200, 500, 0, 0, 0);
        crate::selection::page_stamp(surf, 10, 10, 0, 0, 0);
        let dirty = cells_clip_page(book.clone(), page.clone(), surf);
        assert!(!dirty.is_empty(), "gutter ink must be clipped");
        assert!(
            crate::selection::page_pixel(surf, 200, 200).unwrap()[3] > 0,
            "cell ink stays"
        );
        assert_eq!(
            crate::selection::page_pixel(surf, 200, 500).unwrap()[3],
            0,
            "gutter ink is clipped"
        );
        assert!(
            crate::selection::page_pixel(surf, 10, 10).unwrap()[3] > 0,
            "margin outside the content box stays"
        );
        // no cells on the page -> no-op
        let (b2, p2) = setup("noclip");
        assert!(cells_clip_page(b2, p2, surf).is_empty());
        crate::surface::surface_close(surf);
    }

    #[test]
    fn vertex_drag_promotes_rect_and_reforms_neighbor_with_gutter() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let (book, page) = setup("reform-vertex");
        // Two side-by-side rect cells (2-point rects) separated by 20px gutter.
        let c1 = cells_add_shape(
            book.clone(),
            page.clone(),
            "rect".into(),
            vec![100.0, 100.0, 500.0, 500.0],
        )
        .unwrap();
        let c2 = cells_add_shape(
            book.clone(),
            page.clone(),
            "rect".into(),
            vec![520.0, 100.0, 900.0, 500.0],
        )
        .unwrap();
        // Pull c1's top-right corner (index 1 of promoted 4-corner rect) deep
        // into c2: c1 becomes a 4-point polygon and c2 reforms around c1 + 20px gutter.
        assert!(cells_move_vertex(
            book.clone(),
            page.clone(),
            c1.clone(),
            1,
            700.0,
            100.0
        ));
        let cells = crate::library::library_cells(book, page);
        let parsed: Vec<serde_json::Value> = cells
            .iter()
            .map(|s| serde_json::from_str(s).unwrap())
            .collect();
        let v1 = parsed.iter().find(|v| v["id"] == c1).unwrap();
        let v2 = parsed.iter().find(|v| v["id"] == c2).unwrap();
        assert_eq!(v1["shape"]["kind"], "polygon");
        assert_eq!(v1["shape"]["points"].as_array().unwrap().len(), 8);
        let s2 = parse_cell_shape(&v2["shape"]).unwrap();
        let p2 = cg::shape_polygon(&s2);
        // Point inside c1's new intrusion + 20px gutter must now lie outside c2.
        assert!(!cg::point_in_polygon(Pt { x: 650.0, y: 120.0 }, &p2));
        // Point far right inside c2 stays inside c2.
        assert!(cg::point_in_polygon(Pt { x: 850.0, y: 400.0 }, &p2));
    }

    #[test]
    fn new_cell_reforms_existing_cells_and_style_controls_gutter_overlap() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let (book, page) = setup("reform-new");
        let big = cells_add_shape(
            book.clone(),
            page.clone(),
            "rect".into(),
            vec![100.0, 100.0, 1000.0, 1000.0],
        )
        .unwrap();
        // Drawing a new cell overlapping big's top-left corner reforms big into an L-shape.
        let corner = cells_add_shape(
            book.clone(),
            page.clone(),
            "rect".into(),
            vec![100.0, 100.0, 400.0, 400.0],
        )
        .unwrap();
        let cells = crate::library::library_cells(book.clone(), page.clone());
        let v_big: serde_json::Value = serde_json::from_str(&cells[0]).unwrap();
        assert_eq!(v_big["id"], big);
        let p_big = cg::shape_polygon(&parse_cell_shape(&v_big["shape"]).unwrap());
        assert_eq!(p_big.len(), 6, "big cell wraps around corner cell in L-shape");
        assert!(!cg::point_in_polygon(Pt { x: 200.0, y: 200.0 }, &p_big));
        assert!(cg::point_in_polygon(Pt { x: 800.0, y: 800.0 }, &p_big));

        // Turn gutter OFF on corner cell, customize border width/color & onTop=false.
        assert!(cells_set_style(
            book.clone(),
            page.clone(),
            corner.clone(),
            Some(8.0),
            Some("#D32F2F".into()),
            false,
            None,
            false,
            None,
            None,
            None
        ));
        let cells = crate::library::library_cells(book.clone(), page.clone());
        // Setting on_top=false moves the cell behind (index 0).
        let v_corner: serde_json::Value = serde_json::from_str(&cells[0]).unwrap();
        assert_eq!(v_corner["id"], corner);
        assert_eq!(v_corner["borderWidth"], 8.0);
        assert_eq!(v_corner["borderColor"], "#D32F2F");
        assert_eq!(v_corner["gutterEnabled"], false);
        assert_eq!(v_corner["onTop"], false);

        // Re-enable gutter with a custom 60px gutterWidth -> big cell wraps 60px away.
        assert!(cells_set_style(
            book.clone(),
            page.clone(),
            corner.clone(),
            Some(8.0),
            Some("#D32F2F".into()),
            true,
            Some(60.0),
            true,
            None,
            None,
            None
        ));
        let cells_wide = crate::library::library_cells(book, page);
        let parsed_wide: Vec<serde_json::Value> = cells_wide
            .iter()
            .map(|s| serde_json::from_str(s).unwrap())
            .collect();
        let v_corner_w = parsed_wide.iter().find(|v| v["id"] == corner).unwrap();
        assert_eq!(v_corner_w["gutterWidth"], 60.0);
        let v_big_w = parsed_wide.iter().find(|v| v["id"] == big).unwrap();
        let p_big_w = cg::shape_polygon(&parse_cell_shape(&v_big_w["shape"]).unwrap());
        // Corner ends at x=400; with 60px custom gutter, x=445 must be outside big,
        // while x=475 stays inside big.
        assert!(!cg::point_in_polygon(Pt { x: 445.0, y: 200.0 }, &p_big_w));
        assert!(cg::point_in_polygon(Pt { x: 475.0, y: 200.0 }, &p_big_w));
    }

    #[test]
    fn update_shape_reforms_neighbors_and_freehand_rejects_vertex_edit() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let (book, page) = setup("update-shape");
        let a = cells_add_shape(
            book.clone(),
            page.clone(),
            "rect".into(),
            vec![100.0, 100.0, 400.0, 400.0],
        )
        .unwrap();
        let b = cells_add_shape(
            book.clone(),
            page.clone(),
            "rect".into(),
            vec![500.0, 100.0, 900.0, 500.0],
        )
        .unwrap();
        let free = cells_add_shape(
            book.clone(),
            page.clone(),
            "freehand".into(),
            vec![100.0, 700.0, 300.0, 700.0, 250.0, 900.0, 120.0, 880.0],
        )
        .unwrap();

        // Freehand cells reject individual vertex edits.
        assert!(!cells_move_vertex(
            book.clone(),
            page.clone(),
            free.clone(),
            0,
            150.0,
            720.0
        ));

        // Live preview reforms neighbor `b` in memory without modifying `snapshot`.
        let snapshot = crate::library::library_cells(book.clone(), page.clone());
        let preview = cells_preview_reform(
            snapshot.clone(),
            a.clone(),
            "rect".into(),
            vec![350.0, 100.0, 650.0, 400.0],
            20.0,
        );
        let vb_prev: serde_json::Value = preview
            .iter()
            .filter_map(|s| serde_json::from_str::<serde_json::Value>(s).ok())
            .find(|v| v["id"] == b)
            .unwrap();
        let pb_prev = cg::shape_polygon(&parse_cell_shape(&vb_prev["shape"]).unwrap());
        assert!(!cg::point_in_polygon(Pt { x: 550.0, y: 200.0 }, &pb_prev));
        assert!(cg::point_in_polygon(Pt { x: 850.0, y: 450.0 }, &pb_prev));

        // Committing the moved shape persists the reform on disk.
        assert!(cells_update_shape(
            book.clone(),
            page.clone(),
            a,
            "rect".into(),
            vec![350.0, 100.0, 650.0, 400.0]
        ));
        let persisted = crate::library::library_cells(book, page);
        let vb: serde_json::Value = persisted
            .iter()
            .filter_map(|s| serde_json::from_str::<serde_json::Value>(s).ok())
            .find(|v| v["id"] == b)
            .unwrap();
        let pb = cg::shape_polygon(&parse_cell_shape(&vb["shape"]).unwrap());
        assert!(!cg::point_in_polygon(Pt { x: 550.0, y: 200.0 }, &pb));
        assert!(cg::point_in_polygon(Pt { x: 850.0, y: 450.0 }, &pb));
    }

    #[test]
    fn in_front_random_polygon_reforms_both_rects_and_heals_without_carving_scars() {
        let _guard = TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let (book, page) = setup("dual-rect-smooth");
        let grid_ids = cells_add_grid(book.clone(), page.clone(), 1, 2, 20.0).unwrap();
        assert_eq!(grid_ids.len(), 2);
        let left_id = grid_ids[0].clone();
        let right_id = grid_ids[1].clone();

        // Irregular polygon with sharp left tip and close micro-kink vertices
        // crossing the center gap between the two grid rectangles.
        let front_id = cells_add_shape(
            book.clone(),
            page.clone(),
            "polygon".into(),
            vec![
                780.0, 420.0, 910.0, 455.0, 1000.0, 560.0, 860.0, 710.0, 600.0, 625.0, 642.0,
                596.0, 647.0, 594.0,
            ],
        )
        .unwrap();

        let poly_of = |cells: &[String], id: &str| -> Vec<Pt> {
            let v: serde_json::Value = cells
                .iter()
                .filter_map(|s| serde_json::from_str::<serde_json::Value>(s).ok())
                .find(|v| v["id"] == id)
                .unwrap();
            cg::shape_polygon(&parse_cell_shape(&v["shape"]).unwrap())
        };

        // 1. Both left AND right rectangles must redraw around the front cell.
        let cells1 = crate::library::library_cells(book.clone(), page.clone());
        let p_left1 = poly_of(&cells1, &left_id);
        let p_right1 = poly_of(&cells1, &right_id);
        assert!(p_left1.len() >= 6, "left rect must reform: {p_left1:?}");
        assert!(p_right1.len() >= 6, "right rect must reform: {p_right1:?}");
        assert!(!cg::point_in_polygon(Pt { x: 650.0, y: 610.0 }, &p_left1));
        assert!(!cg::point_in_polygon(Pt { x: 920.0, y: 560.0 }, &p_right1));

        // 2. Nudge the front cell 60px down & right, then move it completely away:
        //    non-destructive baseShape ensures ZERO cumulative carving scars and
        //    full healing back to crisp 4-corner rectangles.
        assert!(cells_update_shape(
            book.clone(),
            page.clone(),
            front_id.clone(),
            "polygon".into(),
            vec![
                840.0, 480.0, 970.0, 515.0, 1060.0, 620.0, 920.0, 770.0, 660.0, 685.0, 702.0,
                656.0, 707.0, 654.0,
            ],
        ));
        let cells2 = crate::library::library_cells(book.clone(), page.clone());
        let p_left2 = poly_of(&cells2, &left_id);
        let p_right2 = poly_of(&cells2, &right_id);
        // Old position (620, 620) must have healed back inside left_rect!
        assert!(cg::point_in_polygon(Pt { x: 620.0, y: 620.0 }, &p_left2));
        // New position must be excluded cleanly from both!
        assert!(!cg::point_in_polygon(Pt { x: 700.0, y: 675.0 }, &p_left2));
        assert!(!cg::point_in_polygon(Pt { x: 980.0, y: 620.0 }, &p_right2));

        // 3. Delete the front cell -> both rectangles heal back to clean 4-corner rects!
        assert!(crate::library::library_delete_cell(book.clone(), page.clone(), front_id));
        let cells3 = crate::library::library_cells(book, page);
        assert_eq!(poly_of(&cells3, &left_id).len(), 4);
        assert_eq!(poly_of(&cells3, &right_id).len(), 4);
    }
}
