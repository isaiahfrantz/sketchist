//! sketchist-ffi `export` — page export endpoints (M7c).
//!
//! Restores a page's tiles from the store, composes the full-page raster and
//! encodes it as PNG / SVG / PDF (see sketchist-export). Bytes cross to Dart,
//! which writes the temp file and hands it to the OS share sheet (mail).

use flutter_rust_bridge::frb;

use sketchist_core::cells::linestyles::border_polylines;
use sketchist_core::cells::types::default_border;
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
    let page_w = page.setup.border_width;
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
        let mut border = default_border();
        border.width = eff_w;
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
            });
        }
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
    let doc_id = page_doc_id(book_id, page_id);
    with_local_store(|store| {
        let mut grid = TileGrid::new(page, EXPORT_TILE);
        PagePersistence::load(&mut grid, store, &doc_id);
        let rgba = compose_page(&grid, &page);
        // Export compositor: paper background, print bleed margin, page raster,
        // and per-cell styled borders (color + width + stacking).
        let borders = styled_cell_borders(store, book_id, page_id);
        let (final_rgba, ow, oh) = if paper || bleed || !borders.is_empty() {
            let b = if bleed { sketchist_export::BLEED_PX } else { 0 };
            (
                compose_composite_styled(
                    &rgba,
                    page.width,
                    page.height,
                    &borders,
                    paper,
                    bleed,
                ),
                page.width + 2 * b,
                page.height + 2 * b,
            )
        } else {
            (rgba, page.width, page.height)
        };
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

/// BUG-R3-05 / DESIGN §5.3: whole-book PDF — one PDF page per book page in
/// `page_order`, composed the same way as single-page exports.
pub fn export_book_pdf(book_id: String, quality: i32) -> Result<ExportFileDto, String> {
    if !sketchist_storage::valid_id(&book_id) {
        return Err(format!("invalid book id: {book_id:?}"));
    }
    let sections = with_local_store(|store| {
        let page_order: Vec<String> = {
            let mut lib = sketchist_storage::LibraryStore::new(store);
            let Some(file) = lib.load_book(&book_id) else {
                return Err(format!("no such book: {book_id}"));
            };
            file.page_order
        };
        let mut sections = Vec::new();
        for pid in &page_order {
            let doc_id = page_doc_id(&book_id, pid);
            let mut grid = TileGrid::new(
                sketchist_core::raster::PageSize {
                    width: EXPORT_PAGE_W,
                    height: EXPORT_PAGE_H,
                },
                EXPORT_TILE,
            );
            PagePersistence::load(&mut grid, store, &doc_id);
            let rgba = sketchist_export::compose_page(
                &grid,
                &sketchist_core::raster::PageSize {
                    width: EXPORT_PAGE_W,
                    height: EXPORT_PAGE_H,
                },
            );
            let borders = styled_cell_borders(store, &book_id, pid);
            let final_rgba = if !borders.is_empty() {
                compose_composite_styled(
                    &rgba,
                    EXPORT_PAGE_W,
                    EXPORT_PAGE_H,
                    &borders,
                    true,
                    false,
                )
            } else {
                rgba
            };
            sections.push(sketchist_export::PdfPage {
                rgba: final_rgba,
                w: EXPORT_PAGE_W,
                h: EXPORT_PAGE_H,
                scale: (quality.clamp(10, 100) as f32) / 100.0,
            });
        }
        Ok::<_, String>(sections)
    })?;
    let bytes = sketchist_export::encode_pdf_multi(&sections)?;
    Ok(ExportFileDto {
        filename: format!("{book_id}-book.pdf"),
        mime: "application/pdf".into(),
        bytes,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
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
}