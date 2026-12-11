//! gpen-export — page export encoders (M7c).
//!
//! Composes a full-page RGBA raster from restored tiles and encodes it as
//! PNG, SVG (PNG data-URI) or a minimal PDF 1.4 (flate-compressed RGB image
//! flattened onto white, A4 MediaBox, aspect-fitted). Pure-Rust deps only so
//! the podman Linux build stays header-free.

use gpen_core::raster::{PageSize, TileGrid};

/// Compose the whole page from `grid` tiles into straight-alpha RGBA rows
/// (top-to-bottom). PERF-R3-02: `copy_tiles_into` skips unallocated tiles
/// and copies whole scanlines — the old per-tile `tile_bytes` loop burned
/// 16.5 MB of throwaway zero buffers per page.
pub fn compose_page(grid: &TileGrid, page: &PageSize) -> Vec<u8> {
    let w = page.width as usize;
    let mut out = vec![0u8; w * page.height as usize * 4];
    grid.copy_tiles_into(&mut out, w);
    out
}

/// Single-image PNG (RGBA8) of the composed page.
pub fn encode_png(rgba: &[u8], w: u32, h: u32) -> Result<Vec<u8>, String> {
    let mut buf = Vec::new();
    {
        let mut enc = png::Encoder::new(&mut buf, w, h);
        enc.set_color(png::ColorType::Rgba);
        enc.set_depth(png::BitDepth::Eight);
        let mut wtr = enc.write_header().map_err(|e| e.to_string())?;
        wtr.write_image_data(rgba).map_err(|e| e.to_string())?;
    }
    Ok(buf)
}

const B64: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

/// Standard base64 (used for the SVG data-URI; std has no encoder).
pub fn base64_encode(bytes: &[u8]) -> String {
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let b = [
            chunk[0],
            chunk.get(1).copied().unwrap_or(0),
            chunk.get(2).copied().unwrap_or(0),
        ];
        let n = ((b[0] as u32) << 16) | ((b[1] as u32) << 8) | b[2] as u32;
        out.push(B64[((n >> 18) & 63) as usize] as char);
        out.push(B64[((n >> 12) & 63) as usize] as char);
        out.push(if chunk.len() > 1 {
            B64[((n >> 6) & 63) as usize] as char
        } else {
            '='
        });
        out.push(if chunk.len() > 2 {
            B64[(n & 63) as usize] as char
        } else {
            '='
        });
    }
    out
}

/// SVG wrapper embedding the page PNG as a data URI (single self-contained
/// file; vector paths land with the vector raster milestone).
pub fn encode_svg(rgba: &[u8], w: u32, h: u32) -> Result<Vec<u8>, String> {
    let png = encode_png(rgba, w, h)?;
    let b64 = base64_encode(&png);
    let svg = format!(
        concat!(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n",
            "<svg xmlns=\"http://www.w3.org/2000/svg\" ",
            "xmlns:xlink=\"http://www.w3.org/1999/xlink\" ",
            "width=\"{w}\" height=\"{h}\" viewBox=\"0 0 {w} {h}\">\n",
            "  <image width=\"{w}\" height=\"{h}\" ",
            "xlink:href=\"data:image/png;base64,{b64}\"/>\n",
            "</svg>\n"
        ),
        w = w,
        h = h,
        b64 = b64
    );
    Ok(svg.into_bytes())
}

/// Single-page convenience wrapper around [`encode_pdf_multi`].
pub fn encode_pdf(rgba: &[u8], w: u32, h: u32, scale: f32) -> Result<Vec<u8>, String> {
    encode_pdf_multi(&[PdfPage {
        rgba: rgba.to_vec(),
        w,
        h,
        scale,
    }])
}

/// One composed page ready for the PDF writer.
pub struct PdfPage {
    pub rgba: Vec<u8>,
    pub w: u32,
    pub h: u32,
    pub scale: f32,
}

/// Multi-page PDF 1.4 writer: one A4 page per section with a flate-compressed
/// DeviceRGB image XObject flattened onto white. BUG-R3-05: validates inputs
/// (finite scale, exact buffer length) and uses box-filter (area-average)
/// downsampling so thin line art survives quality < 1.
pub fn encode_pdf_multi(pages: &[PdfPage]) -> Result<Vec<u8>, String> {
    use std::io::Write;
    if pages.is_empty() {
        return Err("pdf needs at least one page".into());
    }
    // A4 portrait in points; images centred and aspect-fitted inside.
    const PW: f32 = 595.0;
    const PH: f32 = 842.0;

    let mut pdf: Vec<u8> = Vec::new();
    let mut offsets: Vec<usize> = Vec::new();
    pdf.extend_from_slice(b"%PDF-1.4\n");
    // object 1: catalog
    offsets.push(pdf.len());
    pdf.extend_from_slice(b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");
    // object 2: pages (page object numbers are 3 + i*3)
    let mut kids = String::new();
    for i in 0..pages.len() {
        if i > 0 {
            kids.push(' ');
        }
        kids.push_str(&format!("{} 0 R", 3 + i * 3));
    }
    offsets.push(pdf.len());
    pdf.extend_from_slice(
        format!(
            "2 0 obj\n<< /Type /Pages /Kids [{kids}] /Count {} >>\nendobj\n",
            pages.len()
        )
        .as_bytes(),
    );    for (idx, pg) in pages.iter().enumerate() {
        if !pg.scale.is_finite() || pg.scale <= 0.0 {
            return Err(format!("page {idx}: scale must be a positive finite number"));
        }
        if pg.rgba.len() != pg.w as usize * pg.h as usize * 4 {
            return Err(format!(
                "page {idx}: rgba buffer length {} != {}*{}*4",
                pg.rgba.len(),
                pg.w,
                pg.h
            ));
        }
        let scale = pg.scale.clamp(0.1, 1.0);
        let sw = (((pg.w as f32) * scale) as u32).max(1);
        let sh = (((pg.h as f32) * scale) as u32).max(1);
        // box-filter (area average) downsample + flatten onto white paper
        let mut rgb = vec![255u8; (sw as usize) * (sh as usize) * 3];
        for y in 0..sh {
            let sy0 = ((y as u64) * (pg.h as u64) / (sh as u64)) as u32;
            let sy1 = (((y + 1) as u64) * (pg.h as u64) / (sh as u64))
                .max((sy0 + 1) as u64)
                .min(pg.h as u64) as u32;
            for x in 0..sw {
                let sx0 = ((x as u64) * (pg.w as u64) / (sw as u64)) as u32;
                let sx1 = (((x + 1) as u64) * (pg.w as u64) / (sw as u64))
                    .max((sx0 + 1) as u64)
                    .min(pg.w as u64) as u32;
                let mut acc = [0u32; 3];
                let mut cnt = 0u32;
                for sy in sy0..sy1 {
                    for sx in sx0..sx1 {
                        let si = ((sy * pg.w + sx) as usize) * 4;
                        let a = pg.rgba[si + 3] as u32;
                        for c in 0..3 {
                            acc[c] += (pg.rgba[si + c] as u32 * a + 255 * (255 - a)) / 255;
                        }
                        cnt += 1;
                    }
                }
                let di = ((y * sw + x) as usize) * 3;
                for c in 0..3 {
                    rgb[di + c] = (acc[c] / cnt) as u8;
                }
            }
        }
        let mut z =
            flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::default());
        z.write_all(&rgb).map_err(|e| e.to_string())?;
        let stream = z.finish().map_err(|e| e.to_string())?;
        let s = (PW / sw as f32).min(PH / sh as f32);
        let dw = sw as f32 * s;
        let dh = sh as f32 * s;
        let dx = (PW - dw) / 2.0;
        let dy = (PH - dh) / 2.0;
        let content = format!("q {dw:.2} 0 0 {dh:.2} {dx:.2} {dy:.2} cm /Im0 Do Q\n");
        // page object
        offsets.push(pdf.len());
        pdf.extend_from_slice(
            format!(
                "{} 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] \
                 /Resources << /XObject << /Im0 {} 0 R >> >> /Contents {} 0 R >>\nendobj\n",
                3 + idx * 3,
                4 + idx * 3,
                5 + idx * 3
            )
            .as_bytes(),
        );
        // image xobject with binary stream
        offsets.push(pdf.len());
        pdf.extend_from_slice(
            format!(
                "{} 0 obj\n<< /Type /XObject /Subtype /Image /Width {sw} /Height {sh} \
                 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /Length {} >>\nstream\n",
                4 + idx * 3,
                stream.len()
            )
            .as_bytes(),
        );
        pdf.extend_from_slice(&stream);
        pdf.extend_from_slice(b"\nendstream\nendobj\n");
        // content stream
        offsets.push(pdf.len());
        pdf.extend_from_slice(
            format!(
                "{} 0 obj\n<< /Length {} >>\nstream\n{content}endstream\nendobj\n",
                5 + idx * 3,
                content.len()
            )
            .as_bytes(),
        );
    }
    let xref = pdf.len();
    let n_obj = 2 + pages.len() * 3;
    pdf.extend_from_slice(format!("xref\n0 {}\n0000000000 65535 f \n", n_obj + 1).as_bytes());
    for off in &offsets {
        pdf.extend_from_slice(format!("{off:010} 00000 n \n").as_bytes());
    }
    pdf.extend_from_slice(
        format!(
            "trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n",
            n_obj + 1
        )
        .as_bytes(),
    );
    Ok(pdf)
}
#[cfg(test)]
mod tests {
    use super::*;

    const W: u32 = 64;
    const H: u32 = 48;

    fn sample() -> Vec<u8> {
        // opaque red square on transparent background
        let mut v = vec![0u8; (W * H) as usize * 4];
        for y in 8..24 {
            for x in 8..24 {
                let i = (y * W as usize + x) * 4;
                v[i] = 200;
                v[i + 3] = 255;
            }
        }
        v
    }

    #[test]
    fn compose_page_sizes_and_clips() {
        let page = PageSize { width: 300, height: 300 };
        let grid = TileGrid::new(page, 256);
        let rgba = compose_page(&grid, &page);
        assert_eq!(rgba.len(), 300 * 300 * 4);
        assert!(rgba.iter().all(|&b| b == 0), "empty grid is transparent");
    }

    #[test]
    fn png_roundtrips_through_gpen_format_decoder() {
        let rgba = sample();
        let png = encode_png(&rgba, W, H).unwrap();
        assert_eq!(&png[0..8], b"\x89PNG\r\n\x1a\n");
        let (back, w, h) =
            gpen_format::decode_tile_png(&png, 4096).unwrap();
        assert_eq!((w, h), (W, H));
        assert_eq!(back, rgba);
    }

    #[test]
    fn svg_embeds_decodable_png_data_uri() {
        let svg = encode_svg(&sample(), W, H).unwrap();
        let text = String::from_utf8(svg).unwrap();
        assert!(text.starts_with("<?xml"));
        assert!(text.contains("data:image/png;base64,"));
        let start = text.find("base64,").unwrap() + 7;
        let end = start + text[start..].find('"').unwrap();
        let mut acc = 0u8;
        let mut bits = 0u32;
        let mut out = Vec::new();
        for ch in text[start..end].chars() {
            if ch == '=' {
                break;
            }
            let v = B64.iter().position(|&b| b as char == ch).unwrap() as u32;
            bits = (bits << 6) | v;
            acc += 6;
            if acc >= 8 {
                acc -= 8;
                out.push((bits >> acc) as u8);
            }
        }
        assert_eq!(&out[0..8], b"\x89PNG\r\n\x1a\n");
    }

    #[test]
    fn pdf_has_structure_and_quality_scales_size() {
        let rgba = sample();
        let hi = encode_pdf(&rgba, W, H, 1.0).unwrap();
        let lo = encode_pdf(&rgba, W, H, 0.5).unwrap();
        let hi_s = String::from_utf8_lossy(&hi);
        assert!(hi_s.starts_with("%PDF-1.4"));
        assert!(hi_s.contains("/Subtype /Image"));
        assert!(hi_s.contains("startxref"));
        assert!(hi_s.contains("%%EOF"));
        assert!(
            lo.len() < hi.len(),
            "lower quality must shrink the stream: {} vs {}",
            lo.len(),
            hi.len()
        );
    }

    #[test]
    fn base64_matches_known_vectors() {
        assert_eq!(base64_encode(b""), "");
        assert_eq!(base64_encode(b"foobar"), "Zm9vYmFy");
        assert_eq!(base64_encode(b"f"), "Zg==");
        assert_eq!(base64_encode(b"fo"), "Zm8=");
    }

    #[test]
    fn pdf_multi_page_counts_pages_and_validates_inputs() {
        let rgba = vec![0u8; 4 * 4 * 4];
        let one = encode_pdf_multi(&[PdfPage { rgba: rgba.clone(), w: 4, h: 4, scale: 1.0 }]).unwrap();
        let two = encode_pdf_multi(&[
            PdfPage { rgba: rgba.clone(), w: 4, h: 4, scale: 1.0 },
            PdfPage { rgba: rgba.clone(), w: 4, h: 4, scale: 1.0 },
        ])
        .unwrap();
        let s1 = String::from_utf8_lossy(&one);
        let s2 = String::from_utf8_lossy(&two);
        assert!(s1.contains("/Count 1"));
        assert!(s2.contains("/Count 2"), "two sections -> two pages");
        assert!(encode_pdf_multi(&[]).is_err());
        assert!(
            encode_pdf_multi(&[PdfPage { rgba: rgba.clone(), w: 4, h: 4, scale: f32::NAN }]).is_err(),
            "NaN scale must be rejected, not silently zeroed"
        );
        assert!(encode_pdf_multi(&[PdfPage { rgba: vec![0; 3], w: 4, h: 4, scale: 1.0 }]).is_err());
    }

    /// BUG-R3-05: box filtering keeps a 1px line visible at low quality
    /// (nearest neighbour can drop it entirely).
    #[test]
    fn box_filter_keeps_thin_lines_at_low_quality() {
        use std::io::Read;
        let (w, h) = (64u32, 64u32);
        let mut rgba = vec![255u8; (w * h) as usize * 4];
        for y in 0..h {
            let i = ((y * w + 32) as usize) * 4;
            rgba[i] = 0;
            rgba[i + 1] = 0;
            rgba[i + 2] = 0;
            rgba[i + 3] = 255;
        }
        let pdf = encode_pdf(&rgba, w, h, 0.5).unwrap();
        let s_idx = pdf.windows(7).position(|x| x == b"stream\n").unwrap() + 7;
        let e_idx = s_idx
            + pdf[s_idx..].windows(10).position(|x| x == b"\nendstream").unwrap();
        let mut dec = flate2::read::ZlibDecoder::new(&pdf[s_idx..e_idx]);
        let mut rgb = Vec::new();
        dec.read_to_end(&mut rgb).unwrap();
        assert_eq!(rgb.len(), 32 * 32 * 3);
        let min = rgb.iter().copied().min().unwrap();
        assert!(min < 128, "thin line must survive box filtering, min={min}");
    }
}
