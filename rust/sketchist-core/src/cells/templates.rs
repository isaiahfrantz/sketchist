//! Stock page templates — port of `cells/templates.ts` (DESIGN §6.13):
//! grid comics, 4-koma, manga page.
use std::sync::atomic::{AtomicUsize, Ordering};

use super::types::{default_border, identity_transform, Cell, CellShape, CellShapeKind, Pt};
use super::geometry::shape_bounds;
use super::types::CellBorder;

pub struct Template {
    pub id: &'static str,
    pub name: &'static str,
    pub make: fn(w: f64, h: f64) -> Vec<Cell>,
}

static SEQ: AtomicUsize = AtomicUsize::new(0);

pub fn new_cell_id() -> String {
    let ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);
    format!("cell-{ms}-{}", SEQ.fetch_add(1, Ordering::Relaxed))
}

pub fn make_cell(id: String, shape: CellShape, over: Option<Cell>) -> Cell {
    let base = Cell {
        id: id.clone(),
        shape,
        border: default_border(),
        transform: identity_transform(),
        clip_overlying: true,
        canvas_doc_id: format!("{id}-canvas"),
    };
    match over {
        Some(Cell { id: _, shape: _, border, transform, clip_overlying, canvas_doc_id }) => Cell {
            id,
            shape: base.shape,
            border,
            transform,
            clip_overlying,
            canvas_doc_id,
        },
        None => base,
    }
}

fn rect(x: f64, y: f64, w: f64, h: f64) -> CellShape {
    CellShape {
        kind: CellShapeKind::Rect,
        points: vec![Pt { x, y }, Pt { x: x + w, y: y + h }],
    }
}

fn blank(_: f64, _: f64) -> Vec<Cell> {
    Vec::new()
}

fn single(w: f64, h: f64) -> Vec<Cell> {
    vec![make_cell(new_cell_id(), rect(w * 0.06, h * 0.06, w * 0.88, h * 0.88), None)]
}

fn grid_2(w: f64, h: f64) -> Vec<Cell> {
    let g = h * 0.03;
    let m = w * 0.06;
    vec![
        make_cell(new_cell_id(), rect(m, m, w - 2.0 * m, (h - 2.0 * m - g) / 2.0), None),
        make_cell(
            new_cell_id(),
            rect(m, m + (h - 2.0 * m - g) / 2.0 + g, w - 2.0 * m, (h - 2.0 * m - g) / 2.0),
            None,
        ),
    ]
}

fn grid_3x3(w: f64, h: f64) -> Vec<Cell> {
    let m = w * 0.05;
    let g = w.min(h) * 0.025;
    let mut out = Vec::new();
    for r in 0..3 {
        for c in 0..3 {
            out.push(make_cell(
                new_cell_id(),
                rect(
                    m + c as f64 * ((w - 2.0 * m - 2.0 * g) / 3.0 + g),
                    m + r as f64 * ((h - 2.0 * m - 2.0 * g) / 3.0 + g),
                    (w - 2.0 * m - 2.0 * g) / 3.0,
                    (h - 2.0 * m - 2.0 * g) / 3.0,
                ),
                None,
            ));
        }
    }
    out
}

fn koma_4(w: f64, h: f64) -> Vec<Cell> {
    let m = w * 0.04;
    let g = h * 0.02;
    let ph = (h - 2.0 * m - 3.0 * g) / 4.0;
    (0..4)
        .map(|i| make_cell(new_cell_id(), rect(m, m + i as f64 * (ph + g), w - 2.0 * m, ph), None))
        .collect()
}

fn manga_4(w: f64, h: f64) -> Vec<Cell> {
    vec![
        make_cell(new_cell_id(), rect(w * 0.05, h * 0.04, w * 0.9, h * 0.3), None),
        make_cell(new_cell_id(), rect(w * 0.05, h * 0.36, w * 0.42, h * 0.34), None),
        make_cell(new_cell_id(), rect(w * 0.49, h * 0.36, w * 0.46, h * 0.34), None),
        make_cell(new_cell_id(), rect(w * 0.05, h * 0.72, w * 0.9, h * 0.24), None),
    ]
}

pub const TEMPLATES: [Template; 6] = [
    Template { id: "blank", name: "Blank", make: blank },
    Template { id: "single", name: "Single panel", make: single },
    Template { id: "grid-2", name: "2 panels (stacked)", make: grid_2 },
    Template { id: "grid-3x3", name: "Nine panel grid", make: grid_3x3 },
    Template { id: "4koma", name: "4-koma (vertical)", make: koma_4 },
    Template { id: "manga-4", name: "Manga page (4 dynamic)", make: manga_4 },
];

pub fn get_template(id: &str) -> Option<&'static Template> {
    TEMPLATES.iter().find(|t| t.id == id)
}

// keep shape_bounds referenced for template-fit tests in this module's tests
#[allow(dead_code)]
fn _bounds_parity(shape: &CellShape) -> super::geometry::Box {
    shape_bounds(shape)
}

// silence unused-import churn when tests only use make_cell defaults
#[allow(dead_code)]
fn _border_parity(_: &CellBorder) {}