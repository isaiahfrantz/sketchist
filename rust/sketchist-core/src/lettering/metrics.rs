//! Lettering text measurement (ARCHITECTURE_PLAN R2 mitigation: one metric
//! source for every engine — Rust computes layout from bundled font metrics,
//! Flutter renders that layout).
//!
//! Bundled fonts: the fifteen comic lettering faces vendored under
//! `flutter/assets/fonts/` are `include_bytes!`-ed so measurement works with
//! zero filesystem access (deterministic, test-safe, and identical inside the
//! podman build container). System fonts (fontconfig) are an *extension* for
//! the font picker only — they never change the bundled defaults.
//!
//! Widths use advance widths from `ab_glyph` (the same crate Flutter's
//! paragraph layout is built on), scaled to the requested font size.

use ab_glyph::{Font, FontRef, PxScale, ScaleFont};

use super::types::LetteringStyle;

/// The fifteen bundled comic lettering faces (OFL + Apache-2.0, license
/// texts vendored beside the TTFs in `flutter/assets/fonts/`). `family` is
/// the canonical name shown in the UI; `file` is the vendored TTF used for
/// measurement.
pub const BUNDLED_FONTS: [&BundledFont; 15] = [
    &BundledFont { family: "Comic Neue", file: include_bytes!("../../../../flutter/assets/fonts/ComicNeue-Regular.ttf"), style: "Regular" },
    &BundledFont { family: "Comic Neue", file: include_bytes!("../../../../flutter/assets/fonts/ComicNeue-Bold.ttf"), style: "Bold" },
    &BundledFont { family: "Bangers", file: include_bytes!("../../../../flutter/assets/fonts/Bangers-Regular.ttf"), style: "Regular" },
    &BundledFont { family: "Patrick Hand", file: include_bytes!("../../../../flutter/assets/fonts/PatrickHand-Regular.ttf"), style: "Regular" },
    &BundledFont { family: "Architects Daughter", file: include_bytes!("../../../../flutter/assets/fonts/ArchitectsDaughter-Regular.ttf"), style: "Regular" },
    &BundledFont { family: "Peralta", file: include_bytes!("../../../../flutter/assets/fonts/Peralta-Regular.ttf"), style: "Regular" },
    &BundledFont { family: "Gochi Hand", file: include_bytes!("../../../../flutter/assets/fonts/GochiHand-Regular.ttf"), style: "Regular" },
    &BundledFont { family: "Comic Relief", file: include_bytes!("../../../../flutter/assets/fonts/ComicRelief-Bold.ttf"), style: "Bold" },
    &BundledFont { family: "Croissant One", file: include_bytes!("../../../../flutter/assets/fonts/CroissantOne-Regular.ttf"), style: "Regular" },
    &BundledFont { family: "Kalam", file: include_bytes!("../../../../flutter/assets/fonts/Kalam-Bold.ttf"), style: "Bold" },
    &BundledFont { family: "Luckiest Guy", file: include_bytes!("../../../../flutter/assets/fonts/LuckiestGuy-Regular.ttf"), style: "Regular" },
    &BundledFont { family: "Titan One", file: include_bytes!("../../../../flutter/assets/fonts/TitanOne-Regular.ttf"), style: "Regular" },
    &BundledFont { family: "Rock Salt", file: include_bytes!("../../../../flutter/assets/fonts/RockSalt-Regular.ttf"), style: "Regular" },
    &BundledFont { family: "Special Elite", file: include_bytes!("../../../../flutter/assets/fonts/SpecialElite-Regular.ttf"), style: "Regular" },
    &BundledFont { family: "Creepster", file: include_bytes!("../../../../flutter/assets/fonts/Creepster-Regular.ttf"), style: "Regular" },
];

/// One vendored font face.
pub struct BundledFont {
    pub family: &'static str,
    pub file: &'static [u8],
    pub style: &'static str,
}

/// A font entry the UI can pick: bundled faces first, then system fonts.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FontEntry {
    /// Canonical family name (e.g. "Comic Neue").
    pub family: String,
    /// Style name (e.g. "Bold").
    pub style: String,
    /// True when the face ships with the app.
    pub bundled: bool,
}
/// Resolve a family name (case-insensitive, hyphen/space-insensitive) to the
/// bundled font bytes + style. When `bold` is true, prefers a bundled `"Bold"`
/// face for that family (e.g. Comic Neue Bold). Falls back to Comic Neue Regular.
pub fn bundled_font_for_weight(family: &str, bold: bool) -> (&'static [u8], &'static str) {
    let norm = |s: &str| -> String {
        s.chars()
            .filter(|c| c.is_ascii_alphanumeric())
            .collect::<String>()
            .to_ascii_lowercase()
    };
    let want = norm(family);
    let mut first_match: Option<(&'static [u8], &'static str)> = None;
    for f in BUNDLED_FONTS {
        if norm(f.family) == want {
            if bold && f.style == "Bold" {
                return (f.file, f.style);
            }
            if first_match.is_none() {
                first_match = Some((f.file, f.style));
            }
        }
    }
    first_match.unwrap_or((BUNDLED_FONTS[0].file, BUNDLED_FONTS[0].style))
}

/// Resolve a family name (case-insensitive, hyphen/space-insensitive) to the
/// bundled font bytes + style. Falls back to Comic Neue Regular so measurement
/// never fails.
pub fn bundled_font_for(family: &str) -> (&'static [u8], &'static str) {
    bundled_font_for_weight(family, false)
}

/// Measure a string at a font size using the bundled font for `family`.
/// Bold styles get a slightly wider advance (synthetic bold) since the
/// bundled regular face has no bold variant; Comic Neue ships a real Bold.
pub fn measure_text(family: &str, size: f64, bold: bool, text: &str) -> f64 {
    let (bytes, style) = bundled_font_for_weight(family, bold);
    let scale = PxScale::from(size.max(1.0) as f32);
    let Ok(font) = FontRef::try_from_slice(bytes) else {
        // Extremely defensive: never panic on a measurement path.
        return text.chars().count() as f64 * size * 0.5;
    };
    let synthetic_bold = bold && style != "Bold";
    let mut total = 0.0f64;
    for ch in text.chars() {
        let gid = font.glyph_id(ch);
        let adv = font.as_scaled(scale).h_advance(gid);
        total += adv as f64 + if synthetic_bold { size * 0.04 } else { 0.0 };
    }
    total
}

/// Measure with the lettering style's own family/size/bold.
pub fn measure_style(style: &LetteringStyle, text: &str) -> f64 {
    let t = if style.all_caps {
        text.to_uppercase()
    } else {
        text.to_string()
    };
    measure_text(&style.font_family, style.font_size, style.bold, &t)
}
/// System font enumeration via fontconfig (`fc-list`). Returns one entry per
/// family+style; empty when fontconfig is unavailable (e.g. a bare container
/// without it). Never panics.
pub fn system_fonts() -> Vec<FontEntry> {
    // iOS apps cannot spawn external binaries like fc-list; rely on bundled fonts.
    if cfg!(target_os = "ios") {
        return Vec::new();
    }
    let Ok(out) = std::process::Command::new("fc-list")
        .arg(":")
        .arg("family")
        .arg("style")
        .arg("file")
        .output()
    else {
        return Vec::new();
    };
    if !out.status.success() {
        return Vec::new();
    }
    let text = String::from_utf8_lossy(&out.stdout);
    let mut seen = std::collections::HashSet::new();
    let mut out_vec = Vec::new();
    for line in text.lines() {
        // fc-list ":family:style:file" prints `family,family2:style:/path`
        let Some((rest, _file)) = line.rsplit_once(':') else {
            continue;
        };
        let Some((families, style)) = rest.rsplit_once(':') else {
            continue;
        };
        let family = families.split(',').next().unwrap_or("").trim();
        if family.is_empty() || !seen.insert(family.to_ascii_lowercase()) {
            continue;
        }
        out_vec.push(FontEntry {
            family: family.to_string(),
            style: style.trim().to_string(),
            bundled: false,
        });
    }
    out_vec.sort_by_key(|e| e.family.to_lowercase());
    out_vec
}

/// All pickable fonts: bundled first, then system fonts (deduped by family).
pub fn all_fonts() -> Vec<FontEntry> {
    let mut out: Vec<FontEntry> = BUNDLED_FONTS
        .iter()
        .map(|f| FontEntry {
            family: f.family.to_string(),
            style: f.style.to_string(),
            bundled: true,
        })
        .collect();
    let sys = system_fonts();
    for s in sys {
        if !out.iter().any(|e| e.family.eq_ignore_ascii_case(&s.family)) {
            out.push(s);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bundled_fonts_resolve_and_measure() {
        // Comic Neue resolves to itself; unknown families fall back.
        let (bytes, style) = bundled_font_for("Comic Neue");
        assert!(!bytes.is_empty());
        assert_eq!(style, "Regular");
        assert_eq!(bundled_font_for("NOPE FONT").1, "Regular");

        // A space is wider than an 'i', and both scale with size.
        let w_space = measure_text("Comic Neue", 40.0, false, " ");
        let w_i = measure_text("Comic Neue", 40.0, false, "i");
        assert!(w_space > w_i, "space wider than i: {w_space} vs {w_i}");
        let w_big = measure_text("Comic Neue", 80.0, false, "i");
        assert!(w_big > w_i, "bigger size wider: {w_big} vs {w_i}");
    }

    #[test]
    fn fifteen_bundled_faces_are_present() {
        assert_eq!(BUNDLED_FONTS.len(), 15);
        let families: std::collections::HashSet<_> =
            BUNDLED_FONTS.iter().map(|f| f.family).collect();
        assert!(families.contains("Comic Neue"));
        assert!(families.contains("Bangers"));
        assert!(families.contains("Kalam"));
        // 2026-12-18 pack expansion.
        assert!(families.contains("Luckiest Guy"));
        assert!(families.contains("Titan One"));
        assert!(families.contains("Rock Salt"));
        assert!(families.contains("Special Elite"));
        assert!(families.contains("Creepster"));
    }

    #[test]
    fn all_fonts_lists_bundled_first() {
        let all = all_fonts();
        assert!(all.iter().any(|e| e.bundled));
        // Bundled entries come before any system entry.
        let first_non_bundled = all.iter().position(|e| !e.bundled);
        if let Some(idx) = first_non_bundled {
            assert!(all[..idx].iter().all(|e| e.bundled));
        }
    }
}