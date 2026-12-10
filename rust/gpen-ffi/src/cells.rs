//! Cell geometry over FFI (M3b): shapes, borders, repeat builder, clip masks
//! as flat point buffers (ARCHITECTURE_PLAN §"sync FFI (point buffers)").
use flutter_rust_bridge::frb;

use gpen_core::cells::geometry as cg;
use gpen_core::cells::linestyles::border_polylines;
use gpen_core::cells::repeat::{build_repeat_cell, RepeatCellKind, RepeatCellSpec};
use gpen_core::cells::templates;
use gpen_core::cells::types::{BorderStyle, CellBorder, CellShape, CellShapeKind, Pt, Rgb};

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
}
