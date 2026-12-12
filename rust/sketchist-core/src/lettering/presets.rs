//! Lettering style presets — port of `lettering/presets.ts` (DESIGN §3.2:
//! SFX styles are preset generators fed from the same style registry).
//! Pure generators: base style in, styled style out.
use super::types::{LetteringStyle, Rgb};

pub struct LetteringPreset {
    pub id: &'static str,
    pub name: &'static str,
    pub apply: fn(&LetteringStyle) -> LetteringStyle,
}

fn plain(b: &LetteringStyle) -> LetteringStyle {
    let mut out = b.clone();
    out.bold = false;
    out.outline = None;
    out.outline_width = 0.0;
    out
}

fn inked(b: &LetteringStyle) -> LetteringStyle {
    let mut out = b.clone();
    out.bold = true;
    out.all_caps = true;
    out.outline = Some(Rgb { r: 255, g: 255, b: 255 });
    out.outline_width = (2.0f64).max(b.font_size * 0.1);
    out
}

fn sfx(b: &LetteringStyle) -> LetteringStyle {
    let mut out = b.clone();
    out.bold = true;
    out.all_caps = true;
    out.font_size = (b.font_size * 1.35).round();
    out.outline = Some(Rgb { r: 255, g: 255, b: 255 });
    out.outline_width = (3.0f64).max(b.font_size * 0.2);
    out
}

fn outline_only(b: &LetteringStyle) -> LetteringStyle {
    let mut out = b.clone();
    out.bold = false;
    out.all_caps = true;
    out.color = Rgb { r: 255, g: 255, b: 255 };
    out.outline = Some(Rgb { r: 16, g: 16, b: 20 });
    out.outline_width = (2.0f64).max(b.font_size * 0.12);
    out
}

pub const LETTERING_PRESETS: [LetteringPreset; 4] = [
    LetteringPreset { id: "plain", name: "Plain", apply: plain },
    LetteringPreset { id: "inked", name: "Inked", apply: inked },
    LetteringPreset { id: "sfx", name: "SFX", apply: sfx },
    LetteringPreset { id: "outline-only", name: "Outline", apply: outline_only },
];

pub fn get_preset(id: &str) -> Option<&'static LetteringPreset> {
    LETTERING_PRESETS.iter().find(|p| p.id == id)
}