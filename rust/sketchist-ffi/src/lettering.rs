//! sketchist-ffi `lettering` — balloons, text & lettering (M5).
//!
//! Pure-function surface over `sketchist-core::lettering`: geometry (balloon
//! polygons, tail polylines, hit tests), style presets, text measurement via
//! the bundled font metrics (ARCHITECTURE_PLAN R2: one metric source for
//! every engine), and the font list (bundled comic faces + system fonts via
//! fontconfig). Object *persistence* lives in `library.rs` (opaque JSON in
//! `PageVector.objects`, same pattern as cells).

use flutter_rust_bridge::frb;

use sketchist_core::cells::types::{Pt, Rgb};
use sketchist_core::lettering::geometry::{
    balloon_polygon, fit_font_size, point_in_balloon, tail_polylines, wrap_text,
};
use sketchist_core::lettering::metrics::{all_fonts, measure_text};
use sketchist_core::lettering::presets::get_preset;
use sketchist_core::lettering::types::{
    BalloonObject, BalloonShape, BalloonTail, FillMode, LetteringStyle, TailStyle, TextObject,
    TextAlign,
};

/// One 2D point (frb-safe DTO; mirrors cells.rs PtDto).
#[frb]
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct LetterPt {
    pub x: f64,
    pub y: f64,
}

/// RGB color (frb-safe DTO).
#[frb]
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct LetterRgb {
    pub r: u8,
    pub g: u8,
    pub b: u8,
}

/// Balloon outline shape.
#[frb]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LetterBalloonShape {
    Ellipse,
    Rect,
}

/// Tail style (DESIGN §3.2: pointy, rounded, thought-puffs, shout-zigzag).
#[frb]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LetterTailStyle {
    Pointed,
    Rounded,
    Thought,
    Shout,
}

/// Fill mode: opaque or transparent (show-through).
#[frb]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LetterFillMode {
    Opaque,
    Transparent,
}

/// Text alignment inside the balloon.
#[frb]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LetterTextAlign {
    Left,
    Center,
    Right,
}

/// Tail geometry (anchor at the speaking character, page space).
#[frb]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct LetterTailDto {
    pub anchor: LetterPt,
    pub style: LetterTailStyle,
    /// -1..1: bends the tail sides.
    pub curvature: f64,
    /// width of the tail base on the balloon edge, px.
    pub width: f64,
}

/// Lettering style (font, size, color, outline, auto-fit).
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct LetterStyleDto {
    pub content: String,
    pub font_family: String,
    /// px (page space).
    pub font_size: f64,
    pub color: LetterRgb,
    pub bold: bool,
    pub all_caps: bool,
    pub small_caps: bool,
    pub align: LetterTextAlign,
    /// outline (stroke) color; None = none.
    pub outline: Option<LetterRgb>,
    pub outline_width: f64,
    /// shrink font to fit the balloon instead of overflowing.
    pub auto_fit: bool,
}

/// A balloon top-object (page-space bounding box + rotation).
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct LetterBalloonDto {
    pub id: String,
    pub shape: LetterBalloonShape,
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    /// radians about the box center.
    pub rotation: f64,
    pub fill_mode: LetterFillMode,
    pub fill_color: LetterRgb,
    pub border_color: LetterRgb,
    pub border_width: f64,
    pub tail: Option<LetterTailDto>,
    pub text: LetterStyleDto,
    /// clip to the cell containing the balloon center (default off).
    pub contain_in_cell: bool,
}

/// A text top-object (free page-level, or parented to a balloon).
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct LetterTextDto {
    pub id: String,
    pub x: f64,
    pub y: f64,
    /// measured block size (app updates on creation/edit).
    pub w: f64,
    pub h: f64,
    pub rotation: f64,
    pub text: LetterStyleDto,
    pub contain_in_cell: bool,
    /// parent balloon id (None = free page-level object).
    pub parent: Option<String>,
}

// -- conversions ------------------------------------------------------------

fn rgb_from(d: LetterRgb) -> Rgb {
    Rgb { r: d.r, g: d.g, b: d.b }
}

fn rgb_to(c: Rgb) -> LetterRgb {
    LetterRgb { r: c.r, g: c.g, b: c.b }
}

fn shape_from(d: LetterBalloonShape) -> BalloonShape {
    match d {
        LetterBalloonShape::Ellipse => BalloonShape::Ellipse,
        LetterBalloonShape::Rect => BalloonShape::Rect,
    }
}

fn shape_to(s: BalloonShape) -> LetterBalloonShape {
    match s {
        BalloonShape::Ellipse => LetterBalloonShape::Ellipse,
        BalloonShape::Rect => LetterBalloonShape::Rect,
    }
}

fn tail_style_from(d: LetterTailStyle) -> TailStyle {
    match d {
        LetterTailStyle::Pointed => TailStyle::Pointed,
        LetterTailStyle::Rounded => TailStyle::Rounded,
        LetterTailStyle::Thought => TailStyle::Thought,
        LetterTailStyle::Shout => TailStyle::Shout,
    }
}

fn tail_style_to(s: TailStyle) -> LetterTailStyle {
    match s {
        TailStyle::Pointed => LetterTailStyle::Pointed,
        TailStyle::Rounded => LetterTailStyle::Rounded,
        TailStyle::Thought => LetterTailStyle::Thought,
        TailStyle::Shout => LetterTailStyle::Shout,
    }
}

fn fill_mode_from(d: LetterFillMode) -> FillMode {
    match d {
        LetterFillMode::Opaque => FillMode::Opaque,
        LetterFillMode::Transparent => FillMode::Transparent,
    }
}

fn fill_mode_to(s: FillMode) -> LetterFillMode {
    match s {
        FillMode::Opaque => LetterFillMode::Opaque,
        FillMode::Transparent => LetterFillMode::Transparent,
    }
}

fn align_from(d: LetterTextAlign) -> TextAlign {
    match d {
        LetterTextAlign::Left => TextAlign::Left,
        LetterTextAlign::Center => TextAlign::Center,
        LetterTextAlign::Right => TextAlign::Right,
    }
}

fn align_to(s: TextAlign) -> LetterTextAlign {
    match s {
        TextAlign::Left => LetterTextAlign::Left,
        TextAlign::Center => LetterTextAlign::Center,
        TextAlign::Right => LetterTextAlign::Right,
    }
}

pub(crate) fn style_from(d: &LetterStyleDto) -> LetteringStyle {
    LetteringStyle {
        content: d.content.clone(),
        font_family: d.font_family.clone(),
        font_size: d.font_size,
        color: rgb_from(d.color),
        bold: d.bold,
        all_caps: d.all_caps,
        small_caps: d.small_caps,
        align: align_from(d.align),
        outline: d.outline.map(rgb_from),
        outline_width: d.outline_width,
        auto_fit: d.auto_fit,
    }
}

pub(crate) fn style_to(s: &LetteringStyle) -> LetterStyleDto {
    LetterStyleDto {
        content: s.content.clone(),
        font_family: s.font_family.clone(),
        font_size: s.font_size,
        color: rgb_to(s.color),
        bold: s.bold,
        all_caps: s.all_caps,
        small_caps: s.small_caps,
        align: align_to(s.align),
        outline: s.outline.map(rgb_to),
        outline_width: s.outline_width,
        auto_fit: s.auto_fit,
    }
}
/// A lettering style preset (Plain / Inked / SFX / Outline).
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct LetterPresetDto {
    pub id: String,
    pub name: String,
}

/// One pickable font (bundled comic faces first, then system fonts).
#[frb]
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LetterFontDto {
    pub family: String,
    pub style: String,
    pub bundled: bool,
}

pub(crate) fn balloon_from(d: &LetterBalloonDto) -> BalloonObject {
    BalloonObject {
        id: d.id.clone(),
        shape: shape_from(d.shape),
        x: d.x,
        y: d.y,
        w: d.w,
        h: d.h,
        rotation: d.rotation,
        fill_mode: fill_mode_from(d.fill_mode),
        fill_color: rgb_from(d.fill_color),
        border_color: rgb_from(d.border_color),
        border_width: d.border_width,
        tail: d.tail.as_ref().map(|t| BalloonTail {
            anchor: Pt { x: t.anchor.x, y: t.anchor.y },
            style: tail_style_from(t.style),
            curvature: t.curvature,
            width: t.width,
        }),
        text: style_from(&d.text),
        contain_in_cell: d.contain_in_cell,
    }
}

pub(crate) fn balloon_to(b: &BalloonObject) -> LetterBalloonDto {
    LetterBalloonDto {
        id: b.id.clone(),
        shape: shape_to(b.shape),
        x: b.x,
        y: b.y,
        w: b.w,
        h: b.h,
        rotation: b.rotation,
        fill_mode: fill_mode_to(b.fill_mode),
        fill_color: rgb_to(b.fill_color),
        border_color: rgb_to(b.border_color),
        border_width: b.border_width,
        tail: b.tail.as_ref().map(|t| LetterTailDto {
            anchor: LetterPt { x: t.anchor.x, y: t.anchor.y },
            style: tail_style_to(t.style),
            curvature: t.curvature,
            width: t.width,
        }),
        text: style_to(&b.text),
        contain_in_cell: b.contain_in_cell,
    }
}
pub(crate) fn text_from(d: &LetterTextDto) -> TextObject {
    TextObject {
        id: d.id.clone(),
        x: d.x,
        y: d.y,
        w: d.w,
        h: d.h,
        rotation: d.rotation,
        text: style_from(&d.text),
        contain_in_cell: d.contain_in_cell,
        parent: d.parent.clone().map(|id| sketchist_core::lettering::types::ParentLink {
            id,
            dx: 0.0,
            dy: 0.0,
        }),
    }
}

pub(crate) fn text_to(t: &TextObject) -> LetterTextDto {
    LetterTextDto {
        id: t.id.clone(),
        x: t.x,
        y: t.y,
        w: t.w,
        h: t.h,
        rotation: t.rotation,
        text: style_to(&t.text),
        contain_in_cell: t.contain_in_cell,
        parent: t.parent.as_ref().map(|p| p.id.clone()),
    }
}

// -- FFI endpoints ----------------------------------------------------------

/// The four lettering style presets (DESIGN §3.2 style registry).
#[frb]
pub fn lettering_presets() -> Vec<LetterPresetDto> {
    sketchist_core::lettering::presets::LETTERING_PRESETS
        .iter()
        .map(|p| LetterPresetDto {
            id: p.id.to_string(),
            name: p.name.to_string(),
        })
        .collect()
}

/// Apply a preset to a base style (pure generator). Unknown id = no-op.
#[frb]
pub fn lettering_apply_preset(preset_id: String, base: LetterStyleDto) -> LetterStyleDto {
    let mut out = style_from(&base);
    if let Some(p) = get_preset(&preset_id) {
        out = (p.apply)(&out);
    }
    style_to(&out)
}

/// Measure a string with the bundled font metrics (R2: one source for every
/// engine). `all_caps` transforms before measuring, matching wrap_text.
#[frb]
pub fn lettering_measure(
    font_family: String,
    font_size: f64,
    bold: bool,
    all_caps: bool,
    text: String,
) -> f64 {
    let t = if all_caps { text.to_uppercase() } else { text };
    measure_text(&font_family, font_size, bold, &t)
}

/// Word-wrap `content` to `max_width` using the bundled metrics.
#[frb]
pub fn lettering_wrap(
    content: String,
    max_width: f64,
    font_family: String,
    font_size: f64,
    bold: bool,
    all_caps: bool,
) -> Vec<String> {
    let measure = |w: &str| -> f64 { measure_text(&font_family, font_size, bold, w) };
    let transform: Option<&dyn Fn(&str) -> String> = if all_caps {
        Some(&|w: &str| -> String { w.to_uppercase() })
    } else {
        None
    };
    wrap_text(&content, max_width, &measure, transform)
}

/// Auto-fit: shrink font size until the wrapped block fits (R2 metrics).
#[frb]
pub fn lettering_fit_font_size(
    style: LetterStyleDto,
    max_width: f64,
    max_height: f64,
    min_size: f64,
) -> f64 {
    let s = style_from(&style);
    let measure = |w: &str, size: f64| -> f64 {
        measure_text(&s.font_family, size, s.bold, w)
    };
    let transform: Option<&dyn Fn(&str) -> String> = if s.all_caps {
        Some(&|w: &str| -> String { w.to_uppercase() })
    } else {
        None
    };
    fit_font_size(&s, max_width, max_height, &measure, transform, min_size)
}

/// Balloon outline as a closed polygon (page space, rotation applied).
#[frb]
pub fn lettering_balloon_polygon(balloon: LetterBalloonDto) -> Vec<LetterPt> {
    let b = balloon_from(&balloon);
    balloon_polygon(&b)
        .into_iter()
        .map(|p| LetterPt { x: p.x, y: p.y })
        .collect()
}

/// Tail geometry: polyline(s) from the balloon edge to the anchor.
#[frb]
pub fn lettering_tail_polylines(balloon: LetterBalloonDto) -> Vec<Vec<LetterPt>> {
    let b = balloon_from(&balloon);
    let Some(t) = b.tail.as_ref() else {
        return Vec::new();
    };
    tail_polylines(&b, t)
        .into_iter()
        .map(|pl| pl.into_iter().map(|p| LetterPt { x: p.x, y: p.y }).collect())
        .collect()
}

/// Hit test: is the point inside the balloon (shape + rotation aware)?
#[frb]
pub fn lettering_hit_test(x: f64, y: f64, balloon: LetterBalloonDto) -> bool {
    let b = balloon_from(&balloon);
    point_in_balloon(Pt { x, y }, &b)
}

/// The pickable font list: fifteen bundled comic faces first, then system fonts
/// (fontconfig; empty inside a container without it).
#[frb]
pub fn lettering_fonts() -> Vec<LetterFontDto> {
    all_fonts()
        .into_iter()
        .map(|f| LetterFontDto {
            family: f.family,
            style: f.style,
            bundled: f.bundled,
        })
        .collect()
}
/// Serialize a balloon DTO to the persisted JSON shape (kind + fields).
#[frb]
pub fn lettering_object_json(balloon: LetterBalloonDto) -> String {
    let b = balloon_from(&balloon);
    serde_json::to_string(&serde_json::json!({
        "id": b.id,
        "kind": "balloon",
        "shape": match b.shape { BalloonShape::Ellipse => "ellipse", BalloonShape::Rect => "rect" },
        "x": b.x, "y": b.y, "w": b.w, "h": b.h,
        "rotation": b.rotation,
        "fillMode": match b.fill_mode { FillMode::Opaque => "opaque", FillMode::Transparent => "transparent" },
        "fillColor": [b.fill_color.r, b.fill_color.g, b.fill_color.b],
        "borderColor": [b.border_color.r, b.border_color.g, b.border_color.b],
        "borderWidth": b.border_width,
        "tail": b.tail.as_ref().map(|t| serde_json::json!({
            "anchor": [t.anchor.x, t.anchor.y],
            "style": match t.style {
                TailStyle::Pointed => "pointed",
                TailStyle::Rounded => "rounded",
                TailStyle::Thought => "thought",
                TailStyle::Shout => "shout",
            },
            "curvature": t.curvature,
            "width": t.width,
        })),
        "text": serde_json::json!({
            "content": b.text.content,
            "fontFamily": b.text.font_family,
            "fontSize": b.text.font_size,
            "color": [b.text.color.r, b.text.color.g, b.text.color.b],
            "bold": b.text.bold,
            "allCaps": b.text.all_caps,
            "smallCaps": b.text.small_caps,
            "align": match b.text.align {
                TextAlign::Left => "left",
                TextAlign::Center => "center",
                TextAlign::Right => "right",
            },
            "outline": b.text.outline.map(|o| [o.r, o.g, o.b]),
            "outlineWidth": b.text.outline_width,
            "autoFit": b.text.auto_fit,
        }),
        "containInCell": b.contain_in_cell,
    }))
    .unwrap_or_else(|_| "{}".to_string())
}

/// Serialize a text DTO to the persisted JSON shape (kind + fields).
#[frb]
pub fn lettering_text_json(text: LetterTextDto) -> String {
    let t = text_from(&text);
    serde_json::to_string(&serde_json::json!({
        "id": t.id,
        "kind": "text",
        "x": t.x, "y": t.y, "w": t.w, "h": t.h,
        "rotation": t.rotation,
        "text": serde_json::json!({
            "content": t.text.content,
            "fontFamily": t.text.font_family,
            "fontSize": t.text.font_size,
            "color": [t.text.color.r, t.text.color.g, t.text.color.b],
            "bold": t.text.bold,
            "allCaps": t.text.all_caps,
            "smallCaps": t.text.small_caps,
            "align": match t.text.align {
                TextAlign::Left => "left",
                TextAlign::Center => "center",
                TextAlign::Right => "right",
            },
            "outline": t.text.outline.map(|o| [o.r, o.g, o.b]),
            "outlineWidth": t.text.outline_width,
            "autoFit": t.text.auto_fit,
        }),
        "containInCell": t.contain_in_cell,
        "parent": t.parent.as_ref().map(|p| p.id.clone()),
    }))
    .unwrap_or_else(|_| "{}".to_string())
}

/// Deserialize a persisted balloon JSON object back into a DTO. Returns None
/// when the JSON is not a balloon (missing fields / wrong kind).
#[frb]
pub fn lettering_balloon_from_json(json: String) -> Option<LetterBalloonDto> {
    let v: serde_json::Value = serde_json::from_str(&json).ok()?;
    if v.get("kind").and_then(|k| k.as_str()) != Some("balloon") {
        return None;
    }
    let rgb = |a: &serde_json::Value| -> Option<LetterRgb> {
        let arr = a.as_array()?;
        Some(LetterRgb {
            r: arr.first()?.as_u64()? as u8,
            g: arr.get(1)?.as_u64()? as u8,
            b: arr.get(2)?.as_u64()? as u8,
        })
    };
    let text = v.get("text")?;
    Some(LetterBalloonDto {
        id: v.get("id")?.as_str()?.to_string(),
        shape: match v.get("shape")?.as_str()? {
            "rect" => LetterBalloonShape::Rect,
            _ => LetterBalloonShape::Ellipse,
        },
        x: v.get("x")?.as_f64()?,
        y: v.get("y")?.as_f64()?,
        w: v.get("w")?.as_f64()?,
        h: v.get("h")?.as_f64()?,
        rotation: v.get("rotation").and_then(|r| r.as_f64()).unwrap_or(0.0),
        fill_mode: match v.get("fillMode").and_then(|f| f.as_str()).unwrap_or("opaque") {
            "transparent" => LetterFillMode::Transparent,
            _ => LetterFillMode::Opaque,
        },
        fill_color: rgb(v.get("fillColor")?)?,
        border_color: rgb(v.get("borderColor")?)?,
        border_width: v.get("borderWidth").and_then(|w| w.as_f64()).unwrap_or(4.0),
        tail: v.get("tail").and_then(|t| {
            Some(LetterTailDto {
                anchor: LetterPt {
                    x: t.get("anchor")?.as_array()?.first()?.as_f64()?,
                    y: t.get("anchor")?.as_array()?.get(1)?.as_f64()?,
                },
                style: match t.get("style")?.as_str()? {
                    "rounded" => LetterTailStyle::Rounded,
                    "thought" => LetterTailStyle::Thought,
                    "shout" => LetterTailStyle::Shout,
                    _ => LetterTailStyle::Pointed,
                },
                curvature: t.get("curvature").and_then(|c| c.as_f64()).unwrap_or(0.0),
                width: t.get("width").and_then(|w| w.as_f64()).unwrap_or(20.0),
            })
        }),
        text: LetterStyleDto {
            content: text.get("content")?.as_str()?.to_string(),
            font_family: text.get("fontFamily").and_then(|f| f.as_str()).unwrap_or("Comic Neue").to_string(),
            font_size: text.get("fontSize").and_then(|f| f.as_f64()).unwrap_or(42.0),
            color: rgb(text.get("color")?)?,
            bold: text.get("bold").and_then(|b| b.as_bool()).unwrap_or(false),
            all_caps: text.get("allCaps").and_then(|b| b.as_bool()).unwrap_or(true),
            small_caps: text.get("smallCaps").and_then(|b| b.as_bool()).unwrap_or(false),
            align: match text.get("align").and_then(|a| a.as_str()).unwrap_or("center") {
                "left" => LetterTextAlign::Left,
                "right" => LetterTextAlign::Right,
                _ => LetterTextAlign::Center,
            },
            outline: text.get("outline").and_then(|o| rgb(o)),
            outline_width: text.get("outlineWidth").and_then(|w| w.as_f64()).unwrap_or(0.0),
            auto_fit: text.get("autoFit").and_then(|b| b.as_bool()).unwrap_or(true),
        },
        contain_in_cell: v.get("containInCell").and_then(|b| b.as_bool()).unwrap_or(false),
    })
}

/// Parse a persisted top-object JSON into a DTO (balloon or text).
#[frb]
pub fn lettering_object_from_json(json: String) -> Option<LetterBalloonDto> {
    lettering_balloon_from_json(json)
}

/// Round-trip a balloon DTO through its persisted JSON shape (used by the
/// editor to re-load objects; also keeps the converter fns live).
#[frb]
pub fn lettering_balloon_round_trip(balloon: LetterBalloonDto) -> Option<LetterBalloonDto> {
    let json = lettering_object_json(balloon.clone());
    lettering_balloon_from_json(json)
}

/// Round-trip a text DTO through its persisted JSON shape.
#[frb]
pub fn lettering_text_round_trip(text: LetterTextDto) -> Option<LetterTextDto> {
    let json = lettering_text_json(text.clone());
    lettering_text_from_json(json)
}

/// Convert a persisted balloon JSON to its DTO (alias kept for symmetry).
#[frb]
pub fn lettering_balloon_to_dto(balloon: LetterBalloonDto) -> LetterBalloonDto {
    balloon_to(&balloon_from(&balloon))
}

/// Convert a persisted text JSON to its DTO (alias kept for symmetry).
#[frb]
pub fn lettering_text_to_dto(text: LetterTextDto) -> LetterTextDto {
    text_to(&text_from(&text))
}

/// Parse a persisted text-object JSON into a DTO.
#[frb]
pub fn lettering_text_from_json(json: String) -> Option<LetterTextDto> {
    let v: serde_json::Value = serde_json::from_str(&json).ok()?;
    if v.get("kind").and_then(|k| k.as_str()) != Some("text") {
        return None;
    }
    let rgb = |a: &serde_json::Value| -> Option<LetterRgb> {
        let arr = a.as_array()?;
        Some(LetterRgb {
            r: arr.first()?.as_u64()? as u8,
            g: arr.get(1)?.as_u64()? as u8,
            b: arr.get(2)?.as_u64()? as u8,
        })
    };
    let text = v.get("text")?;
    Some(LetterTextDto {
        id: v.get("id")?.as_str()?.to_string(),
        x: v.get("x")?.as_f64()?,
        y: v.get("y")?.as_f64()?,
        w: v.get("w").and_then(|w| w.as_f64()).unwrap_or(200.0),
        h: v.get("h").and_then(|h| h.as_f64()).unwrap_or(60.0),
        rotation: v.get("rotation").and_then(|r| r.as_f64()).unwrap_or(0.0),
        text: LetterStyleDto {
            content: text.get("content")?.as_str()?.to_string(),
            font_family: text.get("fontFamily").and_then(|f| f.as_str()).unwrap_or("Comic Neue").to_string(),
            font_size: text.get("fontSize").and_then(|f| f.as_f64()).unwrap_or(42.0),
            color: rgb(text.get("color")?)?,
            bold: text.get("bold").and_then(|b| b.as_bool()).unwrap_or(false),
            all_caps: text.get("allCaps").and_then(|b| b.as_bool()).unwrap_or(true),
            small_caps: text.get("smallCaps").and_then(|b| b.as_bool()).unwrap_or(false),
            align: match text.get("align").and_then(|a| a.as_str()).unwrap_or("center") {
                "left" => LetterTextAlign::Left,
                "right" => LetterTextAlign::Right,
                _ => LetterTextAlign::Center,
            },
            outline: text.get("outline").and_then(|o| rgb(o)),
            outline_width: text.get("outlineWidth").and_then(|w| w.as_f64()).unwrap_or(0.0),
            auto_fit: text.get("autoFit").and_then(|b| b.as_bool()).unwrap_or(true),
        },
        contain_in_cell: v.get("containInCell").and_then(|b| b.as_bool()).unwrap_or(false),
        parent: v.get("parent").and_then(|p| p.as_str()).map(|s| s.to_string()),
    })
}
#[cfg(test)]
mod tests {
    use super::*;

    fn sample_balloon() -> LetterBalloonDto {
        LetterBalloonDto {
            id: "balloon-1".to_string(),
            shape: LetterBalloonShape::Ellipse,
            x: 100.0,
            y: 100.0,
            w: 200.0,
            h: 120.0,
            rotation: 0.0,
            fill_mode: LetterFillMode::Opaque,
            fill_color: LetterRgb { r: 255, g: 255, b: 255 },
            border_color: LetterRgb { r: 16, g: 16, b: 20 },
            border_width: 4.0,
            tail: Some(LetterTailDto {
                anchor: LetterPt { x: 60.0, y: 260.0 },
                style: LetterTailStyle::Pointed,
                curvature: 0.2,
                width: 24.0,
            }),
            text: LetterStyleDto {
                content: "hello world".to_string(),
                font_family: "Comic Neue".to_string(),
                font_size: 42.0,
                color: LetterRgb { r: 16, g: 16, b: 20 },
                bold: false,
                all_caps: true,
                small_caps: false,
                align: LetterTextAlign::Center,
                outline: None,
                outline_width: 0.0,
                auto_fit: true,
            },
            contain_in_cell: false,
        }
    }

    #[test]
    fn presets_cross_the_boundary() {
        let presets = lettering_presets();
        assert_eq!(presets.len(), 4);
        assert!(presets.iter().any(|p| p.id == "sfx"));
        let base = sample_balloon().text;
        let sfx = lettering_apply_preset("sfx".to_string(), base.clone());
        assert!(sfx.bold, "SFX preset is bold");
        assert!(sfx.outline.is_some(), "SFX preset has an outline");
        // unknown preset = no-op
        let plain = lettering_apply_preset("nope".to_string(), base);
        assert_eq!(plain.content, "hello world");
    }

    #[test]
    fn measure_wrap_fit_use_bundled_metrics() {
        // Comic Neue: a space is wider than an 'i'; bigger size is wider.
        let w_i = lettering_measure("Comic Neue".into(), 40.0, false, false, "i".into());
        let w_space = lettering_measure("Comic Neue".into(), 40.0, false, false, " ".into());
        assert!(w_space > w_i);
        let w_big = lettering_measure("Comic Neue".into(), 80.0, false, false, "i".into());
        assert!(w_big > w_i);

        // wrap: long content breaks into lines
        let lines = lettering_wrap(
            "the quick brown fox jumps".into(),
            120.0,
            "Comic Neue".into(),
            40.0,
            false,
            true,
        );
        assert!(lines.len() >= 2, "wrapped into multiple lines: {lines:?}");

        // fit: a too-big font shrinks to fit a small box
        let style = sample_balloon().text;
        let fitted = lettering_fit_font_size(style, 80.0, 40.0, 8.0);
        assert!(fitted < 42.0, "auto-fit shrank the font: {fitted}");
        assert!(fitted >= 8.0);
    }

    #[test]
    fn geometry_and_hit_test_cross_the_boundary() {
        let b = sample_balloon();
        let poly = lettering_balloon_polygon(b.clone());
        assert_eq!(poly.len(), 48, "ellipse flattens to 48 segments");
        // center is inside; far corner is outside
        assert!(lettering_hit_test(200.0, 160.0, b.clone()));
        assert!(!lettering_hit_test(0.0, 0.0, b.clone()));
        let tails = lettering_tail_polylines(b.clone());
        assert_eq!(tails.len(), 1, "pointed tail is one polyline");
        // no tail = no polylines
        let mut no_tail = b.clone();
        no_tail.tail = None;
        assert!(lettering_tail_polylines(no_tail).is_empty());
    }

    #[test]
    fn fonts_list_bundled_first() {
        let fonts = lettering_fonts();
        assert!(fonts.iter().any(|f| f.bundled && f.family == "Comic Neue"));
        assert!(fonts.iter().any(|f| f.bundled && f.family == "Bangers"));
        // bundled entries precede system entries
        if let Some(idx) = fonts.iter().position(|f| !f.bundled) {
            assert!(fonts[..idx].iter().all(|f| f.bundled));
        }
    }

    #[test]
    fn balloon_json_round_trips() {
        let b = sample_balloon();
        let json = lettering_object_json(b.clone());
        assert!(json.contains("\"kind\":\"balloon\""));
        let back = lettering_balloon_from_json(json).expect("round trip");
        assert_eq!(back.id, b.id);
        assert_eq!(back.w, b.w);
        assert_eq!(back.tail.as_ref().unwrap().style, LetterTailStyle::Pointed);
        assert_eq!(back.text.content, "hello world");
        // text object parses as text, not balloon
        let t = lettering_text_json(LetterTextDto {
            id: "text-1".to_string(),
            x: 10.0,
            y: 20.0,
            w: 100.0,
            h: 40.0,
            rotation: 0.0,
            text: b.text.clone(),
            contain_in_cell: false,
            parent: None,
        });
        assert!(t.contains("\"kind\":\"text\""));
        assert!(lettering_balloon_from_json(t).is_none());
    }

    #[test]
    fn object_persistence_round_trip() {
        let _guard = crate::library::TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let conf = std::env::temp_dir().join(format!(
            "gpen-objects-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let root = std::env::temp_dir().join(format!("gpen-objects-root-{}", std::process::id()));
        crate::library::set_config_dir_for_test(conf.clone());
        assert!(crate::library::library_configure_storage(
            root.to_string_lossy().into_owned()
        ));
        let book = crate::library::library_create_book("Objects".to_string()).unwrap();
        let page = crate::library::library_add_page(book.id.clone()).unwrap();

        // empty at first
        assert!(crate::library::library_objects(book.id.clone(), page.id.clone()).is_empty());

        // add a balloon
        let b = sample_balloon();
        let json = lettering_object_json(b.clone());
        let id = crate::library::page_add_object(
            book.id.clone(),
            page.id.clone(),
            json.clone(),
        )
        .expect("add object");
        assert_eq!(id, b.id);
        let objs = crate::library::library_objects(book.id.clone(), page.id.clone());
        assert_eq!(objs.len(), 1);

        // update it
        let mut moved = b.clone();
        moved.x = 300.0;
        let json2 = lettering_object_json(moved.clone());
        assert!(crate::library::page_update_object(
            book.id.clone(),
            page.id.clone(),
            json2
        ));
        let objs = crate::library::library_objects(book.id.clone(), page.id.clone());
        let back = lettering_balloon_from_json(objs[0].clone()).unwrap();
        assert_eq!(back.x, 300.0);

        // delete it
        assert!(crate::library::page_delete_object(
            book.id.clone(),
            page.id.clone(),
            id
        ));
        assert!(crate::library::library_objects(book.id.clone(), page.id.clone()).is_empty());

        let _ = std::fs::remove_dir_all(&conf);
        let _ = std::fs::remove_dir_all(&root);
    }
}

