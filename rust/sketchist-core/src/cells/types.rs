//! Cell (panel) model — port of `packages/engine/src/cells/types.ts` (M3a).
//! Pure data; serializes into the page document at M6.

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Pt {
    pub x: f64,
    pub y: f64,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CellShapeKind {
    Rect,
    Ellipse,
    Polygon,
    Freehand,
}

/// page-space points; rect: [tl, br]; ellipse: bounding box corners;
/// polygon/freehand: closed vertex list (drag-editable).
#[derive(Clone, Debug, PartialEq)]
pub struct CellShape {
    pub kind: CellShapeKind,
    pub points: Vec<Pt>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BorderStyle {
    Solid,
    Calligraphy,
    Jagged,
    Dashed,
    None,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Rgb {
    pub r: u8,
    pub g: u8,
    pub b: u8,
}

#[derive(Clone, Debug, PartialEq)]
pub struct CellBorder {
    pub style: BorderStyle,
    /// px
    pub width: f64,
    pub color: Rgb,
    /// calligraphy nib angle, radians
    pub nib_angle: Option<f64>,
    /// rough "textured" stroke: deterministic perpendicular jitter (§6.38f)
    pub texture: bool,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct CellTransform {
    /// view offset inside the cell canvas (px)
    pub x: f64,
    pub y: f64,
    /// pinch-zoom into the cell canvas
    pub scale: f64,
    /// radians
    pub rotation: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Cell {
    pub id: String,
    pub shape: CellShape,
    pub border: CellBorder,
    pub transform: CellTransform,
    /// clip page paint layers to this cell (on by default per spec)
    pub clip_overlying: bool,
    /// id used for the cell's own canvas doc (persistence)
    pub canvas_doc_id: String,
}

pub fn default_border() -> CellBorder {
    CellBorder {
        style: BorderStyle::Solid,
        width: 4.0,
        color: Rgb {
            r: 16,
            g: 16,
            b: 20,
        },
        nib_angle: None,
        texture: false,
    }
}

/// User batch 2026-12-08: line-thickness presets offered as radio buttons in
/// the cell-outline popup and the preferences page.
pub const CELL_BORDER_PRESETS: [(&str, f64); 3] =
    [("small", 5.0), ("medium", 15.0), ("thick", 20.0)];

/// Product default for NEW cell borders: medium.
pub const DEFAULT_CELL_BORDER_WIDTH: f64 = 15.0;

/// Book-level override beats the user default beats the product default.
pub fn resolve_border_width(book: Option<f64>, user: Option<f64>) -> f64 {
    book.or(user).unwrap_or(DEFAULT_CELL_BORDER_WIDTH)
}

pub fn identity_transform() -> CellTransform {
    CellTransform {
        x: 0.0,
        y: 0.0,
        scale: 1.0,
        rotation: 0.0,
    }
}