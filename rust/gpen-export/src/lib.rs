//! gpen-export — page export encoders (M7c).
//!
//! Composes a full-page RGBA raster from restored tiles and encodes it as
//! PNG, SVG (PNG data-URI) or a minimal PDF 1.4 (flate-compressed RGB image
//! flattened onto white, A4 MediaBox, aspect-fitted). Pure-Rust deps only so
//! the podman Linux build stays header-free.

use gpen_core::raster::{PageSize, TileGrid};

/// Compose the whole page from `grid` tiles into straight-alpha RGBA rows
/// (top-to-bottom), clipping tiles at the page edges.
pub fn compose_page(grid: &TileGrid, page: &PageSize) -> Vec<u8> {
    let w = page.width as usize;
    let h = page.height as usize;
    let mut out = vec![0u8; w * h * 4];
    let n = grid.tile_size as usize;
    for ty in 0..grid.rows {
        for tx in 0..grid.cols {
            let t = grid.tile_bytes(tx, ty);
            for row in 0..n {
                let py = ty * n + row;
                if py >= h {
                    break;
                }
                for col in 0..n {
                    let px = tx * n + col;
                    if px >= w {
                        break;
                    }
                    let si = (row * n + col) * 4;
                    let di = (py * w + px) * 4;
                    if si + 4 <= t.len() {
                        out[di..di + 4].copy_from_slice(&t[si..si + 4]);
                    }
                }
            }
        }
    }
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

/// Minimal PDF 1.4: one A4 page, one flate-compressed RGB image XObject
/// flattened onto white. `scale` (0..1] downsamples for quality presets
/// (nearest neighbour), mirroring the TS exporter's quality presets.
pub fn encode_pdf(rgba: &[u8], w: u32, h: u32, scale: f32) -> Result<Vec<u8>, String> {
    use std::io::Write;
    let scale = scale.clamp(0.1, 1.0);
    let sw = (((w as f32) * scale) as u32).max(1);
    let sh = (((h as f32) * scale) as u32).max(1);
    // nearest-neighbour downsample + flatten alpha onto white paper
    let mut rgb = vec![255u8; (sw as usize) * (sh as usize) * 3];
    for y in 0..sh {
        let sy = ((y as f32) * (h as f32) / (sh as f32)) as u32;
        for x in 0..sw {
            let sx = ((x as f32) * (w as f32) / (sw as f32)) as u32;
            let si = ((sy * w + sx) as usize) * 4;
            let di = ((y * sw + x) as usize) * 3;
            let a = rgba[si + 3] as u32;
            for c in 0..3 {
                rgb[di + c] = ((rgba[si + c] as u32 * a + 255 * (255 - a)) / 255) as u8;
            }
        }
    }
    let mut z =
        flate2::write::ZlibEncoder::new(Vec::new(), flate2::Compression::default());
    z.write_all(&rgb).map_err(|e| e.to_string())?;
    let stream = z.finish().map_err(|e| e.to_string())?;

    // A4 portrait in points; image centred and aspect-fitted inside.
    const PW: f32 = 595.0;
    const PH: f32 = 842.0;
    let s = (PW / sw as f32).min(PH / sh as f32);
    let dw = sw as f32 * s;
    let dh = sh as f32 * s;
    let dx = (PW - dw) / 2.0;
    let dy = (PH - dh) / 2.0;
    let content = format!("q {dw:.2} 0 0 {dh:.2} {dx:.2} {dy:.2} cm /Im0 Do Q
");

    let mut pdf: Vec<u8> = Vec::new();
    let mut offsets: Vec<usize> = Vec::new();
    pdf.extend_from_slice(b"%PDF-1.4
");
    // object 1: catalog
    offsets.push(pdf.len());
    pdf.extend_from_slice(b"1 0 obj
<< /Type /Catalog /Pages 2 0 R >>
endobj
");
    // object 2: pages
    offsets.push(pdf.len());
    pdf.extend_from_slice(b"2 0 obj
<< /Type /Pages /Kids [3 0 R] /Count 1 >>
endobj
");
    // object 3: page
    offsets.push(pdf.len());
    pdf.extend_from_slice(
        "3 0 obj
<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] \
             /Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>
endobj
"
        .as_bytes(),
    );
    // object 4: image xobject with binary stream
    offsets.push(pdf.len());
    pdf.extend_from_slice(
        format!(
            "4 0 obj
<< /Type /XObject /Subtype /Image /Width {sw} /Height {sh} \
             /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode  /Length {} >>
stream
",
            stream.len()
        )
        .as_bytes(),
    );
    pdf.extend_from_slice(&stream);
    pdf.extend_from_slice(b"
endstream
endobj
");
    // object 5: content stream
    offsets.push(pdf.len());
    pdf.extend_from_slice(
        format!(
            "5 0 obj
<< /Length {} >>
stream
{content}endstream
endobj
",
            content.len()
        )
        .as_bytes(),
    );
    let xref = pdf.len();
    pdf.extend_from_slice(b"xref
0 6
0000000000 65535 f 
");
    for off in &offsets {
        pdf.extend_from_slice(format!("{off:010} 00000 n 
").as_bytes());
    }
    pdf.extend_from_slice(
        format!(
            "trailer
<< /Size 6 /Root 1 0 R >>
startxref
{xref}
%%EOF
"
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
}
