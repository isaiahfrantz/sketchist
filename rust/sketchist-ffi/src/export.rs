//! sketchist-ffi `export` — page export endpoints (M7c).
//!
//! Restores a page's tiles from the store, composes the full-page raster and
//! encodes it as PNG / SVG / PDF (see sketchist-export). Bytes cross to Dart,
//! which writes the temp file and hands it to the OS share sheet (mail).

use flutter_rust_bridge::frb;

use sketchist_core::cells::linestyles::border_polylines;
use sketchist_core::cells::types::{default_border, BorderStyle};
use sketchist_core::lettering::render::{OverlayBalloon, OverlayObject, OverlayText};
use sketchist_core::lettering::types::{Rgb, TextAlign};
use sketchist_core::raster::{PageSize, TileGrid};
use sketchist_export::{
    compose_composite_styled, compose_page, encode_pdf, encode_png, encode_svg, ExportBorder,
};
use sketchist_storage::{page_doc_id, persistence::PagePersistence, PageStore};

use crate::library::with_local_store;

/// Page raster size, matching the Dart editor's page constants.
pub const EXPORT_PAGE_W: u32 = 1600;
pub const EXPORT_PAGE_H: u32 = 2200;
/// Tile size, matching the Dart editor + persistence.
pub const EXPORT_TILE: u32 = 256;

/// One encoded export file.
#[frb]
#[derive(Clone, Debug, PartialEq)]
pub struct ExportFileDto {
    pub filename: String,
    pub mime: String,
    pub bytes: Vec<u8>,
}

fn ext_of(format: &str) -> Result<&'static str, String> {
    match format {
        "png" => Ok("png"),
        "svg" => Ok("svg"),
        "pdf" => Ok("pdf"),
        other => Err(format!("unknown export format: {other}")),
    }
}

/// Per-cell styled border polylines (respecting each cell's custom borderColor,
/// borderWidth, and onTop/gutterEnabled stacking order; falling back to page
/// setup defaults when unset).
fn styled_cell_borders(
    store: &mut dyn PageStore,
    book_id: &str,
    page_id: &str,
) -> Vec<ExportBorder> {
    let mut out = Vec::new();
    let Some(file) = sketchist_storage::LibraryStore::new(store).load_book(book_id) else {
        return out;
    };
    let Some(page) = file.pages.get(page_id) else {
        return out;
    };
    let page_w = if page.setup.border_width.is_finite() {
        page.setup.border_width.clamp(0.0, 24.0)
    } else {
        2.0
    };
    let page_rgb = crate::cells::hex_to_rgb(&page.setup.border_color);

    // Sort by stacking layer: onBottom (0) < normal (1) < onTop (2).
    let mut indexed: Vec<(u8, usize, &serde_json::Value)> = page
        .cells
        .iter()
        .enumerate()
        .map(|(idx, cell)| {
            let gutter_on = cell
                .get("gutterEnabled")
                .and_then(|v| v.as_bool())
                .unwrap_or(true);
            let on_top = cell.get("onTop").and_then(|v| v.as_bool()).unwrap_or(true);
            let layer = if gutter_on {
                1
            } else if on_top {
                2
            } else {
                0
            };
            (layer, idx, cell)
        })
        .collect();
    indexed.sort_by_key(|&(layer, idx, _)| (layer, idx));

    for (_, _, cell) in indexed {
        let Some(shape) = cell.get("shape") else { continue };
        let Some(shape_t) = crate::cells::parse_cell_shape(shape) else {
            continue;
        };
        let eff_w = cell
            .get("borderWidth")
            .and_then(|v| v.as_f64())
            .filter(|v| v.is_finite())
            .map(|v| v.clamp(0.0, 24.0))
            .unwrap_or(page_w);
        if eff_w <= 0.0 {
            continue;
        }
        let eff_rgb = cell
            .get("borderColor")
            .and_then(|v| v.as_str())
            .map(crate::cells::hex_to_rgb)
            .unwrap_or(page_rgb);
        // Line style + nib + texture (cells_set_style keys; absent = solid
        // default). The editor overlay reads the same keys, so screen and
        // export render the same border geometry.
        let mut border = default_border();
        border.width = eff_w;
        match cell.get("borderStyle").and_then(|v| v.as_str()) {
            Some("calligraphy") => border.style = BorderStyle::Calligraphy,
            Some("jagged") => border.style = BorderStyle::Jagged,
            Some("dashed") => border.style = BorderStyle::Dashed,
            Some("none") => border.style = BorderStyle::None,
            _ => {}
        }
        if let Some(nib) = cell.get("borderNibAngle").and_then(|v| v.as_f64()) {
            border.nib_angle = Some(nib);
        }
        if let Some(tex) = cell.get("borderTexture").and_then(|v| v.as_bool()) {
            border.texture = tex;
        }
        let dashed = border.style == BorderStyle::Dashed;
        let mut polylines = Vec::new();
        for pl in border_polylines(&shape_t, &border, 7) {
            let mut flat = Vec::with_capacity(pl.len() * 2);
            for p in pl {
                flat.push(p.x);
                flat.push(p.y);
            }
            polylines.push(flat);
        }
        if !polylines.is_empty() {
            out.push(ExportBorder {
                polylines,
                rgb: eff_rgb,
                width: eff_w,
                dashed,
            });
        }
    }
    out
}

/// Parse one persisted top object (the flat `BalloonSpec.toJsonMap` /
/// `TextFieldSpec.toJsonMap` dialect the app writes) into the core
/// renderer's overlay model. Objects in the older lettering-DTO shape or
/// unknown kinds are skipped (documented in `lettering::render`).
fn parse_overlay_object(v: &serde_json::Value) -> Option<OverlayObject> {
    let kind = v.get("kind").and_then(|k| k.as_str())?;
    let num = |key: &str, def: f64| -> f64 {
        v.get(key)
            .and_then(|x| x.as_f64())
            .filter(|n| n.is_finite())
            .unwrap_or(def)
    };
    let boolean = |key: &str, def: bool| -> bool {
        v.get(key).and_then(|x| x.as_bool()).unwrap_or(def)
    };
    let rgb_of = |key: &str, def: &str| -> Rgb {
        let c = crate::cells::hex_to_rgb(v.get(key).and_then(|x| x.as_str()).unwrap_or(def));
        Rgb {
            r: c[0],
            g: c[1],
            b: c[2],
        }
    };
    let (x, y, w, h) = (num("x", 0.0), num("y", 0.0), num("w", 0.0), num("h", 0.0));
    match kind {
        "balloon" => {
            // Tail: the app's flat tailX/tailY, else the lettering dialect's
            // tail.anchor [x, y], else below the balloon (BalloonSpec parity).
            let (tx, ty) = match (
                v.get("tailX").and_then(|t| t.as_f64()),
                v.get("tailY").and_then(|t| t.as_f64()),
            ) {
                (Some(a), Some(b)) => (a, b),
                _ => v
                    .get("tail")
                    .and_then(|t| t.get("anchor"))
                    .and_then(|a| a.as_array())
                    .filter(|a| a.len() >= 2)
                    .map(|a| (a[0].as_f64().unwrap_or(0.0), a[1].as_f64().unwrap_or(0.0)))
                    .unwrap_or((x + w * 0.3, y + h + 90.0)),
            };
            Some(OverlayObject::Balloon(OverlayBalloon {
                x,
                y,
                w,
                h,
                thought: v.get("balloonType").and_then(|t| t.as_str()) == Some("thought"),
                tail_x: tx,
                tail_y: ty,
                tail_width: num("tailWidth", 44.0),
                trail_count: v.get("trailCount").and_then(|t| t.as_i64()).unwrap_or(3) as i32,
                fill: rgb_of("fill", "#FFFFFF"),
                border: rgb_of("border", "#101014"),
                border_width: num("borderWidth", 4.0).clamp(0.0, 24.0),
                on_top: boolean("onTop", true),
            }))
        }
        "text" => {
            let align = match v.get("align").and_then(|a| a.as_str()) {
                Some("left") => TextAlign::Left,
                Some("right") => TextAlign::Right,
                _ => TextAlign::Center,
            };
            let gutter = boolean("gutterEnabled", false);
            Some(OverlayObject::Text(OverlayText {
                x,
                y,
                w,
                h,
                content: v.get("content").and_then(|c| c.as_str())
                    .unwrap_or("")
                    .to_string(),
                font_family: v
                    .get("font")
                    .and_then(|f| f.as_str())
                    .unwrap_or("Comic Neue")
                    .to_string(),
                font_size: num("fontSize", 32.0).clamp(1.0, 512.0),
                align,
                color: rgb_of("color", "#101014"),
                bold: boolean("bold", false),
                border_color: rgb_of("border", "#101014"),
                border_width: num("borderWidth", 2.0).clamp(0.0, 24.0),
                inset: if gutter {
                    num("gutterWidth", 0.0).clamp(0.0, 200.0)
                } else {
                    0.0
                },
                on_top: boolean("onTop", true),
            }))
        }
        _ => None,
    }
}

/// The page's top objects as two lettering overlays (under / over the cell
/// borders), page space. No objects → empty Vecs (zero allocation).
fn lettering_overlays_for(
    store: &mut dyn PageStore,
    book_id: &str,
    page_id: &str,
) -> (Vec<u8>, Vec<u8>) {
    let Some(file) = sketchist_storage::LibraryStore::new(store).load_book(book_id) else {
        return (Vec::new(), Vec::new());
    };
    let Some(page) = file.pages.get(page_id) else {
        return (Vec::new(), Vec::new());
    };
    let objs: Vec<OverlayObject> = page
        .objects
        .iter()
        .filter_map(parse_overlay_object)
        .collect();
    if objs.is_empty() {
        return (Vec::new(), Vec::new());
    }
    sketchist_core::lettering::render::render_overlays(&objs, EXPORT_PAGE_W, EXPORT_PAGE_H)
}

/// Full page composite for export: raster → under-cell lettering → styled
/// cell borders (paper/bleed) → over-cell lettering. Shared by the
/// single-page and whole-book pipelines, so every export format (PNG/SVG/
/// PDF/CBZ/webtoon) finally carries the page's top objects — the
/// lettering hole FLUTTER_REVIEW's Phase P left open.
fn compose_page_full(
    store: &mut dyn PageStore,
    book_id: &str,
    page_id: &str,
    paper: bool,
    bleed: bool,
) -> Vec<u8> {
    let page = PageSize {
        width: EXPORT_PAGE_W,
        height: EXPORT_PAGE_H,
    };
    let doc_id = page_doc_id(book_id, page_id);
    let mut grid = TileGrid::new(page, EXPORT_TILE);
    PagePersistence::load(&mut grid, store, &doc_id);
    let mut rgba = compose_page(&grid, &page);
    let (under, over) = lettering_overlays_for(store, book_id, page_id);
    if !under.is_empty() && under.iter().any(|&a| a != 0) {
        sketchist_core::lettering::render::blend_overlay(
            &mut rgba,
            page.width,
            page.height,
            &under,
            page.width,
            page.height,
            0,
            0,
        );
    }
    let borders = styled_cell_borders(store, book_id, page_id);
    let b = if bleed { sketchist_export::BLEED_PX } else { 0 };
    let mut out = if paper || bleed || !borders.is_empty() {
        compose_composite_styled(&rgba, page.width, page.height, &borders, paper, bleed)
    } else {
        rgba
    };
    if !over.is_empty() && over.iter().any(|&a| a != 0) {
        sketchist_core::lettering::render::blend_overlay(
            &mut out,
            page.width + 2 * b,
            page.height + 2 * b,
            &over,
            page.width,
            page.height,
            b as i64,
            b as i64,
        );
    }
    out
}

/// Encode `book/page` into (bytes, mime) for `format` / `quality`.
fn encode_page(
    book_id: &str,
    page_id: &str,
    format: &str,
    quality: i32,
    paper: bool,
    bleed: bool,
) -> Result<(Vec<u8>, String), String> {
    ext_of(format)?;
    let page = PageSize {
        width: EXPORT_PAGE_W,
        height: EXPORT_PAGE_H,
    };
    with_local_store(|store| {
        // Full composite incl. the page's lettering (under/over the cell
        // borders) — shared with the whole-book pipeline.
        let final_rgba = compose_page_full(store, book_id, page_id, paper, bleed);
        let b = if bleed { sketchist_export::BLEED_PX } else { 0 };
        let (ow, oh) = (page.width + 2 * b, page.height + 2 * b);
        match format {
            "png" => encode_png(&final_rgba, ow, oh).map(|b| (b, "image/png".to_string())),
            "svg" => encode_svg(&final_rgba, ow, oh)
                .map(|b| (b, "image/svg+xml".to_string())),
            _ => {
                let scale = (quality.clamp(10, 100) as f32) / 100.0;
                encode_pdf(&final_rgba, ow, oh, scale)
                    .map(|b| (b, "application/pdf".to_string()))
            }
        }
    })
}

/// Encode `book/page` as `format` ("png" | "svg" | "pdf"); `quality` (10..100)
/// scales the PDF/SVG raster (nearest neighbour), PNG is lossless.
#[frb]
pub fn export_page(
    book_id: String,
    page_id: String,
    format: String,
    quality: i32,
    paper: Option<bool>,
    bleed: Option<bool>,
) -> Result<ExportFileDto, String> {
    // SEC-R3-02: ids feed doc ids and the export filename; reject anything
    // that is not a plain safe component.
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return Err(format!("invalid ids: {book_id:?}/{page_id:?}"));
    }
    let (bytes, mime) = encode_page(
        &book_id,
        &page_id,
        &format,
        quality,
        paper.unwrap_or(false),
        bleed.unwrap_or(false),
    )?;
    Ok(ExportFileDto {
        filename: format!("{book_id}-{page_id}.{}", ext_of(&format)?),
        mime,
        bytes,
    })
}

/// Encode + store the export inside the library at `rel_path` (destination
/// for provider sync); returns the stored relative path.
#[frb]
pub fn export_save(
    book_id: String,
    page_id: String,
    format: String,
    quality: i32,
    rel_path: String,
    paper: Option<bool>,
    bleed: Option<bool>,
) -> Result<String, String> {
    ext_of(&format)?;
    if !sketchist_storage::valid_id(&book_id) || !sketchist_storage::valid_id(&page_id) {
        return Err(format!("invalid ids: {book_id:?}/{page_id:?}"));
    }
    let (bytes, _mime) = encode_page(
        &book_id,
        &page_id,
        &format,
        quality,
        paper.unwrap_or(false),
        bleed.unwrap_or(false),
    )?;
    with_local_store(|store| store.write(&rel_path, &bytes))?;
    Ok(rel_path)
}

/// Whole-book export bytes: one PDF page per book page (`quality` = raster
/// scale) or a **CBZ** — the comic-archive standard (DESIGN §5.2): page
/// PNGs named `page-NNN.png` in reading order, deterministic deflate zip
/// (TS-era `makeCbz` naming parity; `sketchist_export::zip`).
pub fn export_book_bytes(
    book_id: String,
    format: String,
    quality: i32,
    paper: bool,
    bleed: bool,
) -> Result<ExportFileDto, String> {
    if !sketchist_storage::valid_id(&book_id) {
        return Err(format!("invalid book id: {book_id:?}"));
    }
    if format != "pdf" && format != "cbz" && format != "webtoon" {
        return Err(format!("unknown book export format: {format}"));
    }
    let b = if bleed { sketchist_export::BLEED_PX } else { 0 };
    let (ow, oh) = (EXPORT_PAGE_W + 2 * b, EXPORT_PAGE_H + 2 * b);
    let order = with_local_store(|store| {
        sketchist_storage::LibraryStore::new(store)
            .load_book(&book_id)
            .map(|f| f.page_order)
            .ok_or_else(|| format!("no such book: {book_id}"))
    })?;
    if format == "cbz" {
        // Encode each page to PNG immediately so we never retain all
        // uncompressed RGBA pages in RAM or hold the store lock while encoding.
        let mut entries: Vec<(String, Vec<u8>)> = Vec::with_capacity(order.len());
        for (i, pid) in order.iter().enumerate() {
            let rgba = with_local_store(|store| {
                compose_page_full(store, &book_id, pid, paper, bleed)
            });
            let png = encode_png(&rgba, ow, oh)?;
            entries.push((format!("page-{:03}.png", i + 1), png));
        }
        let bytes = sketchist_export::zip::write_zip_deflate(&entries)?;
        return Ok(ExportFileDto {
            filename: format!("{book_id}-book.cbz"),
            mime: "application/vnd.comicbook+zip".into(),
            bytes,
        });
    }
    let mut pages = Vec::with_capacity(order.len());
    for pid in &order {
        pages.push(with_local_store(|store| {
            compose_page_full(store, &book_id, pid, paper, bleed)
        }));
    }
    if format == "webtoon" {
        // §6.15 vertical strip: pages composed exactly like the book PDF/CBZ
        // pipeline, area-scaled to 1080 px wide, stacked in reading order;
        // tall books are uniformly downscaled to fit the canvas cap.
        let strip = sketchist_export::compose_webtoon(
            &pages,
            ow,
            oh,
            sketchist_export::WEBTOON_TARGET_W,
            sketchist_export::WEBTOON_MAX_H,
        )?;
        let bytes = encode_png(&strip.rgba, strip.w, strip.h)?;
        return Ok(ExportFileDto {
            filename: format!("{book_id}-book.webtoon.png"),
            mime: "image/png".into(),
            bytes,
        });
    }
    let sections: Vec<sketchist_export::PdfPage> = pages
        .into_iter()
        .map(|rgba| sketchist_export::PdfPage {
            rgba,
            w: ow,
            h: oh,
            scale: (quality.clamp(10, 100) as f32) / 100.0,
        })
        .collect();
    let bytes = sketchist_export::encode_pdf_multi(&sections)?;
    Ok(ExportFileDto {
        filename: format!("{book_id}-book.pdf"),
        mime: "application/pdf".into(),
        bytes,
    })
}

/// Book-level `export_save`: compose the whole book (pdf|cbz) and write it
/// into the library at `rel_path`; returns the rel path.
pub fn export_book_save(
    book_id: String,
    format: String,
    quality: i32,
    rel_path: String,
    paper: bool,
    bleed: bool,
) -> Result<String, String> {
    let dto = export_book_bytes(book_id, format, quality, paper, bleed)?;
    with_local_store(|store| store.write(&rel_path, &dto.bytes))?;
    Ok(rel_path)
}

/// BUG-R3-05 / DESIGN §5.3: whole-book PDF — one PDF page per book page in
/// `page_order`, composed the same way as single-page exports.
pub fn export_book_pdf(book_id: String, quality: i32) -> Result<ExportFileDto, String> {
    export_book_bytes(book_id, "pdf".into(), quality, true, false)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cells::{cells_add_shape, cells_set_style};
    use crate::library::{library_add_page, library_create_book};

    fn setup() -> (std::path::PathBuf, std::sync::MutexGuard<'static, ()>) {
        let _g = crate::library::TEST_LOCK.lock().unwrap_or_else(|e| e.into_inner());
        let root = std::env::temp_dir().join(format!(
            "sketchist-ffi-export-{}",
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir_all(&root).unwrap();
        crate::library::set_config_dir_for_test(root.join("cfg"));
        crate::library::library_configure_storage(root.to_string_lossy().into_owned());
        (root, _g)
    }

    #[test]
    fn exports_all_three_formats_for_an_empty_page() {
        let (root, _g) = setup();
        let png = export_page("b1".into(), "p1".into(), "png".into(), 92, None, None).unwrap();
        assert_eq!(&png.bytes[0..8], b"\x89PNG\r\n\x1a\n");
        assert_eq!(png.mime, "image/png");
        assert!(png.filename.ends_with(".png"));
        let svg = export_page("b1".into(), "p1".into(), "svg".into(), 92, None, None).unwrap();
        let svg_s = String::from_utf8(svg.bytes).unwrap();
        assert!(svg_s.contains("data:image/png;base64,"));
        assert_eq!(svg.mime, "image/svg+xml");
        let pdf = export_page("b1".into(), "p1".into(), "pdf".into(), 50, None, None).unwrap();
        let pdf_s = String::from_utf8_lossy(&pdf.bytes);
        assert!(pdf.bytes.starts_with(b"%PDF-1.4"));
        assert!(pdf_s.contains("/Subtype /Image"));
        assert!(pdf_s.contains("startxref"));
        assert!(pdf_s.contains("%%EOF"));
        assert_eq!(pdf.mime, "application/pdf");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn unknown_format_is_rejected() {
        let (root, _g) = setup();
        assert!(export_page("b1".into(), "p1".into(), "tiff".into(), 92, None, None).is_err());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn export_save_writes_into_the_library() {
        let (root, _g) = setup();
        let rel = export_save(
            "b1".into(),
            "p1".into(),
            "png".into(),
            92,
            "exports/b1-p1.png".into(),
            None,
            None,
        )
        .unwrap();
        assert_eq!(rel, "exports/b1-p1.png");
        assert!(root.join("exports/b1-p1.png").is_file());
        assert!(export_save("b1".into(), "p1".into(), "tiff".into(), 92, "x".into(), None, None).is_err());
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn export_bleed_grows_the_raster_by_the_margin() {
        let (root, _g) = setup();
        let book = crate::library::library_create_book("Bleed".to_string()).unwrap();
        let page = crate::library::library_add_page(book.id.clone()).unwrap();
        // a cell on the page also exercises the compositor border path
        crate::library::library_add_cell(book.id.clone(), page.id.clone()).unwrap();
        let plain =
            export_page(book.id.clone(), page.id.clone(), "png".into(), 92, None, None).unwrap();
        let bleed =
            export_page(book.id.clone(), page.id.clone(), "png".into(), 92, None, Some(true))
                .unwrap();
        // PNG IHDR width lives at bytes 16..20, big endian
        let width = |b: &Vec<u8>| u32::from_be_bytes([b[16], b[17], b[18], b[19]]);
        assert_eq!(
            width(&bleed.bytes),
            width(&plain.bytes) + 2 * sketchist_export::BLEED_PX
        );
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn invalid_ids_are_rejected_at_the_entry() {
        let (root, _g) = setup();
        assert!(export_page("../evil".into(), "p1".into(), "png".into(), 92, None, None).is_err());
        assert!(export_save("b1".into(), "../p".into(), "png".into(), 92, "exports/x.png".into(), None, None).is_err());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// BUG-R3-05: whole-book PDF carries one page per book page.
    #[test]
    fn book_pdf_has_one_page_per_book_page() {
        let (root, _g) = setup();
        let book = library_create_book("B".into()).unwrap();
        library_add_page(book.id.clone()).unwrap();
        library_add_page(book.id.clone()).unwrap();
        let dto = export_book_pdf(book.id.clone(), 92).unwrap();
        let s = String::from_utf8_lossy(&dto.bytes);
        assert!(dto.bytes.starts_with(b"%PDF-1.4"));
        assert!(s.contains("/Count 2"), "two book pages -> two PDF pages");
        assert_eq!(dto.mime, "application/pdf");
        assert!(dto.filename.ends_with("-book.pdf"));
        assert!(export_book_pdf("../evil".into(), 92).is_err());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Test-only zip reader (mirrors `sketchist_export::zip`'s writer):
    /// EOCD → central directory → local headers → inflate.
    fn zip_test_entries(bytes: &[u8]) -> Vec<(String, Vec<u8>)> {
        use flate2::read::DeflateDecoder;
        use std::io::Read;
        let eocd = bytes
            .windows(4)
            .rposition(|w| w == b"PK\x05\x06")
            .expect("EOCD record");
        let count = u16::from_le_bytes([bytes[eocd + 8], bytes[eocd + 9]]) as usize;
        let cd_off = u32::from_le_bytes([
            bytes[eocd + 16],
            bytes[eocd + 17],
            bytes[eocd + 18],
            bytes[eocd + 19],
        ]) as usize;
        let mut out = Vec::with_capacity(count);
        let mut i = cd_off;
        for _ in 0..count {
            assert_eq!(&bytes[i..i + 4], b"PK\x01\x02", "central record at {i}");
            let comp_len = u32::from_le_bytes([
                bytes[i + 20],
                bytes[i + 21],
                bytes[i + 22],
                bytes[i + 23],
            ]) as usize;
            let raw_len = u32::from_le_bytes([
                bytes[i + 24],
                bytes[i + 25],
                bytes[i + 26],
                bytes[i + 27],
            ]) as usize;
            let name_len = u16::from_le_bytes([bytes[i + 28], bytes[i + 29]]) as usize;
            let extra_len = u16::from_le_bytes([bytes[i + 30], bytes[i + 31]]) as usize;
            let comment_len = u16::from_le_bytes([bytes[i + 32], bytes[i + 33]]) as usize;
            let local_off = u32::from_le_bytes([
                bytes[i + 42],
                bytes[i + 43],
                bytes[i + 44],
                bytes[i + 45],
            ]) as usize;
            let name = String::from_utf8(bytes[i + 46..i + 46 + name_len].to_vec()).unwrap();
            assert_eq!(&bytes[local_off..local_off + 4], b"PK\x03\x04");
            let l_name_len =
                u16::from_le_bytes([bytes[local_off + 26], bytes[local_off + 27]]) as usize;
            let l_extra_len =
                u16::from_le_bytes([bytes[local_off + 28], bytes[local_off + 29]]) as usize;
            let start = local_off + 30 + l_name_len + l_extra_len;
            let mut back = Vec::new();
            DeflateDecoder::new(&bytes[start..start + comp_len])
                .read_to_end(&mut back)
                .unwrap();
            assert_eq!(back.len(), raw_len);
            out.push((name, back));
            i += 46 + name_len + extra_len + comment_len;
        }
        out
    }

    /// CBZ (DESIGN §5.2): one `page-NNN.png` per book page in reading order,
    /// real PNG payloads, deterministic bytes.
    #[test]
    fn book_cbz_has_one_png_entry_per_page_in_reading_order() {
        let (root, _g) = setup();
        let book = library_create_book("B".into()).unwrap();
        library_add_page(book.id.clone()).unwrap();
        library_add_page(book.id.clone()).unwrap();
        let dto = export_book_bytes(book.id.clone(), "cbz".into(), 92, true, false).unwrap();
        assert_eq!(dto.filename, format!("{}-book.cbz", book.id));
        assert_eq!(dto.mime, "application/vnd.comicbook+zip");
        let entries = zip_test_entries(&dto.bytes);
        assert_eq!(entries.len(), 2);
        assert_eq!(entries[0].0, "page-001.png");
        assert_eq!(entries[1].0, "page-002.png");
        for (_, png) in &entries {
            assert_eq!(&png[0..8], b"\x89PNG\r\n\x1a\n");
        }
        // Determinism: identical inputs → identical archive bytes.
        let again = export_book_bytes(book.id.clone(), "cbz".into(), 92, true, false).unwrap();
        assert_eq!(dto.bytes, again.bytes);
        assert!(export_book_bytes("../evil".into(), "cbz".into(), 92, true, false).is_err());
        assert!(export_book_bytes(book.id.clone(), "png".into(), 92, true, false).is_err());
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Webtoon strip (§6.15): a real PNG whose IHDR dimensions match the
    /// 1080px-wide stack (2 × round(2200·1080/1600) = 2970 tall here).
    #[test]
    fn book_webtoon_is_a_stacked_png_strip() {
        let (root, _g) = setup();
        let book = library_create_book("B".into()).unwrap();
        library_add_page(book.id.clone()).unwrap();
        library_add_page(book.id.clone()).unwrap();
        let dto =
            export_book_bytes(book.id.clone(), "webtoon".into(), 92, true, false).unwrap();
        assert_eq!(dto.filename, format!("{}-book.webtoon.png", book.id));
        assert_eq!(dto.mime, "image/png");
        assert_eq!(&dto.bytes[0..8], b"\x89PNG\r\n\x1a\n");
        let w = u32::from_be_bytes([
            dto.bytes[16],
            dto.bytes[17],
            dto.bytes[18],
            dto.bytes[19],
        ]);
        let h = u32::from_be_bytes([
            dto.bytes[20],
            dto.bytes[21],
            dto.bytes[22],
            dto.bytes[23],
        ]);
        assert_eq!(w, 1080);
        assert_eq!(h, 2970);
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn overlay_parser_bounds_untrusted_numeric_values() {
        let value = serde_json::json!({
            "kind": "balloon", "borderWidth": 1e300,
            "x": 0.0, "y": 0.0, "w": 100.0, "h": 100.0
        });
        let Some(OverlayObject::Balloon(balloon)) = parse_overlay_object(&value) else {
            panic!("balloon should parse");
        };
        assert_eq!(balloon.border_width, 24.0);

        let value = serde_json::json!({
            "kind": "text", "fontSize": 1e300, "borderWidth": 1e300,
            "x": 0.0, "y": 0.0, "w": 100.0, "h": 100.0
        });
        let Some(OverlayObject::Text(text)) = parse_overlay_object(&value) else {
            panic!("text should parse");
        };
        assert_eq!(text.font_size, 512.0);
        assert_eq!(text.border_width, 24.0);
    }

    /// Lettering reaches the exports (the FLUTTER_REVIEW Phase P hole): a
    /// flat-dialect speech balloon + text field composite into the page PNG —
    /// fill, border ring, and glyph pixels.
    #[test]
    fn export_page_composites_lettering_objects() {
        let (root, _g) = setup();
        let book = library_create_book("B".into()).unwrap();
        let pid = library_add_page(book.id.clone()).unwrap().id;
        assert!(crate::library::page_add_object(
            book.id.clone(),
            pid.clone(),
            serde_json::json!({
                "id": "b1", "kind": "balloon", "balloonType": "speech",
                "x": 400.0, "y": 300.0, "w": 400.0, "h": 240.0,
                "tailX": 500.0, "tailY": 700.0, "fill": "#FF0000",
                "border": "#00FF00", "borderWidth": 6.0, "tailWidth": 44.0,
                "trailCount": 3, "onTop": true,
            })
            .to_string()
        )
        .is_some());
        assert!(crate::library::page_add_object(
            book.id.clone(),
            pid.clone(),
            serde_json::json!({
                "id": "t1", "kind": "text", "x": 450.0, "y": 340.0, "w": 300.0, "h": 80.0,
                "content": "Hi", "font": "Comic Neue", "fontSize": 36.0,
                "align": "center", "color": "#101014", "bold": false,
                "border": "#101014", "borderWidth": 0.0, "onTop": true,
            })
            .to_string()
        )
        .is_some());
        let png = export_page(book.id.clone(), pid, "png".into(), 92, Some(true), None).unwrap();
        let (rgba, w, h) = sketchist_format::decode_tile_png(&png.bytes, 4096).unwrap();
        assert_eq!((w, h), (EXPORT_PAGE_W, EXPORT_PAGE_H));
        let at = |x: u32, y: u32| {
            let p = ((y * w + x) as usize) * 4;
            (rgba[p], rgba[p + 1], rgba[p + 2], rgba[p + 3])
        };
        // Balloon body below the text box: red fill.
        let (r, g, b, a) = at(600, 480);
        assert!(
            r > 200 && g < 80 && b < 80 && a == 255,
            "red balloon fill at (600,480): {r},{g},{b},{a}"
        );
        // Green border ring near the ellipse top.
        let green = (296..308u32)
            .map(|y| {
                (0..w)
                    .filter(|&x| {
                        let (r2, g2, b2, _) = at(x, y);
                        g2 > 150 && r2 < 100 && b2 < 100
                    })
                    .count()
            })
            .sum::<usize>();
        assert!(green > 30, "green border pixels: {green}");
        // Dark glyph pixels inside the text box.
        let dark = (330..430u32)
            .map(|y| {
                (450..750u32)
                    .filter(|&x| {
                        let (r3, g3, b3, _) = at(x, y);
                        r3 < 80 && g3 < 80 && b3 < 80
                    })
                    .count()
            })
            .sum::<usize>();
        assert!(dark > 30, "glyph pixels: {dark}");
        let _ = std::fs::remove_dir_all(&root);
    }

    /// `export_book_save` writes the whole book into the library (the
    /// dialog's save flow) for both book formats.
    #[test]
    fn book_save_writes_pdf_and_cbz_into_the_library() {
        let (root, _g) = setup();
        let book = library_create_book("B".into()).unwrap();
        library_add_page(book.id.clone()).unwrap();
        let rel_pdf = format!("exports/{}-book.pdf", book.id);
        let rel_cbz = format!("exports/{}-book.cbz", book.id);
        export_book_save(book.id.clone(), "pdf".into(), 92, rel_pdf.clone(), true, false)
            .unwrap();
        export_book_save(book.id.clone(), "cbz".into(), 92, rel_cbz.clone(), true, false)
            .unwrap();
        let pdf = std::fs::read(root.join(&rel_pdf)).unwrap();
        assert!(pdf.starts_with(b"%PDF-1.4"));
        let cbz = std::fs::read(root.join(&rel_cbz)).unwrap();
        assert_eq!(&cbz[0..4], b"PK\x03\x04");
        assert_eq!(zip_test_entries(&cbz).len(), 1);
        let _ = std::fs::remove_dir_all(&root);
    }

    /// Border line styles reach the export compositor (TS `drawCellBorder`
    /// parity): default solid, `dashed` sets the compositor flag,
    /// `calligraphy` produces the double offset stroke, `none` no border.
    #[test]
    fn styled_borders_respect_line_style_nib_texture() {
        let (root, _g) = setup();
        let book = library_create_book("B".into()).unwrap();
        let pid = library_add_page(book.id.clone()).unwrap().id;
        let cell = cells_add_shape(
            book.id.clone(),
            pid.clone(),
            "rect".into(),
            vec![100.0, 100.0, 500.0, 500.0],
        )
        .unwrap();

        let b = with_local_store(|s| styled_cell_borders(s, &book.id, &pid));
        assert_eq!(b.len(), 1);
        assert_eq!(b[0].polylines.len(), 1, "solid = one closed stroke");
        assert!(!b[0].dashed);

        cells_set_style(book.id.clone(), pid.clone(), cell.clone(),
            None, None, true, None, true,
            Some("dashed".into()), None, None);
        let b = with_local_store(|s| styled_cell_borders(s, &book.id, &pid));
        assert!(b[0].dashed, "dashed style reaches the compositor flag");

        cells_set_style(book.id.clone(), pid.clone(), cell.clone(),
            None, None, true, None, true,
            Some("calligraphy".into()), Some(std::f64::consts::FRAC_PI_4), Some(true));
        let b = with_local_store(|s| styled_cell_borders(s, &book.id, &pid));
        assert_eq!(b[0].polylines.len(), 2, "calligraphy = two offset strokes");
        assert!(!b[0].dashed);

        cells_set_style(book.id.clone(), pid.clone(), cell.clone(),
            None, None, true, None, true,
            Some("none".into()), None, None);
        let b = with_local_store(|s| styled_cell_borders(s, &book.id, &pid));
        assert!(b.is_empty(), "style none renders no border");
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn png_and_pdf_preserve_per_cell_border_colors() {
        let (root, _guard) = setup();
        let b = library_create_book("ColorExport".into()).unwrap();
        let p = library_add_page(b.id.clone()).unwrap();
        let cid = crate::cells::cells_add_shape(
            b.id.clone(),
            p.id.clone(),
            "rect".into(),
            vec![100.0, 100.0, 300.0, 300.0],
        )
        .unwrap();
        assert!(crate::cells::cells_set_style(
            b.id.clone(),
            p.id.clone(),
            cid,
            Some(6.0),
            Some("#388E3C".into()),
            true,
            None,
            true,
            None,
            None,
            None,
        ));
        let png = export_page(
            b.id.clone(),
            p.id.clone(),
            "png".into(),
            100,
            Some(true),
            Some(false),
        )
        .unwrap();
        let (rgba, w, _h) = sketchist_format::decode_tile_png(&png.bytes, 4096).unwrap();
        // Top border at (200, 100) must carry green RGB (0x38, 0x8E, 0x3C).
        let idx = (100 * w as usize + 200) * 4;
        assert_eq!((rgba[idx], rgba[idx + 1], rgba[idx + 2]), (0x38, 0x8E, 0x3C));

        let pdf = export_page(
            b.id.clone(),
            p.id.clone(),
            "pdf".into(),
            100,
            Some(true),
            Some(false),
        )
        .unwrap();
        assert!(pdf.bytes.starts_with(b"%PDF-1.4"));
        let _ = std::fs::remove_dir_all(&root);
    }

    #[test]
    fn book_export_with_bleed_succeeds_for_cbz_pdf_and_webtoon() {
        let (root, _guard) = setup();
        let b = library_create_book("BleedBook".into()).unwrap();
        let _p = library_add_page(b.id.clone()).unwrap();
        for fmt in ["cbz", "pdf", "webtoon"] {
            let res = export_book_bytes(b.id.clone(), fmt.into(), 100, true, true)
                .unwrap_or_else(|e| panic!("book export {fmt} with bleed failed: {e}"));
            assert!(!res.bytes.is_empty(), "empty bytes for {fmt}");
        }
        let _ = std::fs::remove_dir_all(&root);
    }
}