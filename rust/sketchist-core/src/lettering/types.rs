//! Top-object model (balloons, text) — port of `objects/types.ts` (DESIGN
//! §3.2). Pure data; serializes into PageVector.objects at M6.
use std::sync::atomic::{AtomicUsize, Ordering};

pub use crate::cells::types::{Pt, Rgb};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BalloonShape {
    Ellipse,
    Rect,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TailStyle {
    Pointed,
    Rounded,
    Thought,
    Shout,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FillMode {
    Opaque,
    /// transparent => stroke-only (show-through)
    Transparent,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TextAlign {
    Left,
    Center,
    Right,
}

/// Tail: anchor sits at the speaking character (page space, draggable).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct BalloonTail {
    pub anchor: Pt,
    pub style: TailStyle,
    /// -1..1: bends the tail sides (pointed/rounded)
    pub curvature: f64,
    /// width of the tail base on the balloon edge, px
    pub width: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct LetteringStyle {
    pub content: String,
    pub font_family: String,
    /// px (page space)
    pub font_size: f64,
    pub color: Rgb,
    pub bold: bool,
    pub all_caps: bool,
    pub small_caps: bool,
    pub align: TextAlign,
    /// outline (stroke) color; None = none
    pub outline: Option<Rgb>,
    pub outline_width: f64,
    /// shrink font to fit the balloon instead of overflowing (auto-fit)
    pub auto_fit: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct BalloonObject {
    pub id: String,
    pub shape: BalloonShape,
    /// page-space bounding box
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    /// radians about the box center
    pub rotation: f64,
    pub fill_mode: FillMode,
    pub fill_color: Rgb,
    pub border_color: Rgb,
    pub border_width: f64,
    pub tail: Option<BalloonTail>,
    pub text: LetteringStyle,
    /// clip to the cell containing the balloon center (default off per §3.2)
    pub contain_in_cell: bool,
}

/// §6.38i: text inside a bubble is a child — dx/dy are centre offsets in the
/// bubble's unrotated frame so every bubble transform carries the text.
#[derive(Clone, Debug, PartialEq)]
pub struct ParentLink {
    pub id: String,
    pub dx: f64,
    pub dy: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct TextObject {
    pub id: String,
    /// page-space top-left of the text block
    pub x: f64,
    pub y: f64,
    /// measured block size (app updates on creation/edit; hit-testing)
    pub w: f64,
    pub h: f64,
    pub rotation: f64,
    pub text: LetteringStyle,
    pub contain_in_cell: bool,
    /// None = free page-level object
    pub parent: Option<ParentLink>,
}

static OBJ_SEQ: AtomicUsize = AtomicUsize::new(0);

pub fn new_object_id(kind: &str) -> String {
    let ms = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);
    format!("{kind}-{ms}-{}", OBJ_SEQ.fetch_add(1, Ordering::Relaxed))
}

pub fn default_lettering(content: &str) -> LetteringStyle {
    LetteringStyle {
        content: content.to_string(),
        font_family: "sans-serif".to_string(),
        font_size: 42.0,
        color: Rgb { r: 16, g: 16, b: 20 },
        bold: false,
        all_caps: true,
        small_caps: false,
        align: TextAlign::Center,
        outline: None,
        outline_width: 0.0,
        auto_fit: true,
    }
}

pub fn make_balloon(x: f64, y: f64, w: f64, h: f64) -> BalloonObject {
    BalloonObject {
        id: new_object_id("balloon"),
        shape: BalloonShape::Ellipse,
        x,
        y,
        w,
        h,
        rotation: 0.0,
        fill_mode: FillMode::Opaque,
        fill_color: Rgb { r: 255, g: 255, b: 255 },
        border_color: Rgb { r: 16, g: 16, b: 20 },
        border_width: 4.0,
        tail: None,
        text: default_lettering(""),
        contain_in_cell: false,
    }
}

pub fn make_text(x: f64, y: f64) -> TextObject {
    TextObject {
        id: new_object_id("text"),
        x,
        y,
        w: 200.0,
        h: 60.0, // app measures and updates on edit
        rotation: 0.0,
        text: default_lettering(""),
        contain_in_cell: false,
        parent: None,
    }
}

/// Box center in page space (rotation pivot / move anchor).
pub fn object_center(x: f64, y: f64, w: f64, h: f64) -> Pt {
    Pt { x: x + w / 2.0, y: y + h / 2.0 }
}