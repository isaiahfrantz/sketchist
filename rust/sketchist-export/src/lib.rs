//! sketchist-export — page export encoders (M7c).
//!
//! Composes a full-page RGBA raster from restored tiles and encodes it as
//! PNG, SVG (PNG data-URI) or a minimal PDF 1.4 (flate-compressed RGB image
//! flattened onto white, A4 MediaBox, aspect-fitted). Pure-Rust deps only so
//! the podman Linux build stays header-free.

use sketchist_core::raster::{PageSize, TileGrid};

pub mod zip;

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
        if pg.w == 0 || pg.h == 0 {
            return Err(format!("page {idx}: dimensions must be non-zero"));
        }
        if !pg.scale.is_finite() || pg.scale <= 0.0 {
            return Err(format!("page {idx}: scale must be a positive finite number"));
        }
        let expected = (pg.w as usize)
            .checked_mul(pg.h as usize)
            .and_then(|n| n.checked_mul(4))
            .ok_or_else(|| format!("page {idx}: dimensions overflow"))?;
        if pg.rgba.len() != expected {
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
    fn png_roundtrips_through_sketchist_format_decoder() {
        let rgba = sample();
        let png = encode_png(&rgba, W, H).unwrap();
        assert_eq!(&png[0..8], b"\x89PNG\r\n\x1a\n");
        let (back, w, h) =
            sketchist_format::decode_tile_png(&png, 4096).unwrap();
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
/// Bleed margin in px at ~300 DPI print = 3 mm (Wikipedia "Bleed (printing)":
/// standard bleed 1/8 in, metric range 2-5 mm).
pub const BLEED_PX: u32 = 36;

/// Paper tone for the background layer (comic paper white, not pure #FFF).
pub const PAPER_RGB: [u8; 3] = [250, 248, 242];

/// Straight-alpha over: `src` on top of `dst` (both straight-alpha RGBA).
fn blend_px(dst: &mut [u8], src: &[u8]) {
    let sa = src[3] as f64 / 255.0;
    if sa <= 0.0 {
        return;
    }
    if sa >= 1.0 {
        dst[..3].copy_from_slice(&src[..3]);
        dst[3] = 255;
        return;
    }
    let da = dst[3] as f64 / 255.0;
    let out_a = sa + da * (1.0 - sa);
    if out_a <= 0.0 {
        return;
    }
    for i in 0..3 {
        let c = (src[i] as f64 * sa + dst[i] as f64 * da * (1.0 - sa)) / out_a;
        dst[i] = c.round().clamp(0.0, 255.0) as u8;
    }
    dst[3] = (out_a * 255.0).round().clamp(0.0, 255.0) as u8;
}

/// One styled cell border entry for the export compositor.
#[derive(Clone, Debug, PartialEq)]
pub struct ExportBorder {
    pub polylines: Vec<Vec<f64>>,
    pub rgb: [u8; 3],
    pub width: f64,
    /// BorderStyle.dashed: stroke as dash runs (`dash_polyline`) instead of
    /// one closed stroke — TS `setLineDash([w*3, w*2.4])` parity.
    pub dashed: bool,
}

/// Split a closed polyline (flat `[x,y,...]`) into dash runs: dash = width*3,
/// gap = width*2.4 (TS compositor parity), phase carried across vertices along
/// the total arc length. Returns open sub-polylines (empty when the input has
/// fewer than 2 distinct vertices).
pub fn dash_polyline(pts: &[f64], width: f64) -> Vec<Vec<f64>> {
    const MAX_DASH_RUNS: usize = 32_768;
    let n = pts.len() / 2;
    if n < 2 || !width.is_finite() {
        return Vec::new();
    }
    let width = width.clamp(0.5, 64.0);
    let dash = (width * 3.0).max(1.0);
    let gap = (width * 2.4).max(1.0);
    let mut out: Vec<Vec<f64>> = Vec::new();
    let mut run: Vec<f64> = Vec::new();
    let mut drawing = true;
    let mut remain = dash;
    let mut i = 0;
    while i < n && out.len() < MAX_DASH_RUNS {
        let a = (pts[2 * i], pts[2 * i + 1]);
        let j = (i + 1) % n;
        let b = (pts[2 * j], pts[2 * j + 1]);
        if !a.0.is_finite() || !a.1.is_finite() || !b.0.is_finite() || !b.1.is_finite() {
            i += 1;
            continue;
        }
        let len = ((b.0 - a.0).powi(2) + (b.1 - a.1).powi(2)).sqrt();
        if !len.is_finite() || len <= 1e-9 || len > 65_536.0 {
            i += 1;
            continue;
        }
        let dir = ((b.0 - a.0) / len, (b.1 - a.1) / len);
        let mut t = 0.0;
        while t < len && out.len() < MAX_DASH_RUNS {
            let take = remain.min(len - t);
            if drawing {
                if run.is_empty() {
                    run.push(a.0 + dir.0 * t);
                    run.push(a.1 + dir.1 * t);
                }
                run.push(a.0 + dir.0 * (t + take));
                run.push(a.1 + dir.1 * (t + take));
            }
            t += take;
            remain -= take;
            if remain <= 1e-9 {
                drawing = !drawing;
                remain = if drawing { dash } else { gap };
                if !drawing && run.len() >= 4 {
                    out.push(std::mem::take(&mut run));
                }
            }
        }
        i += 1;
    }
    if run.len() >= 4 {
        out.push(run);
    }
    out
}

/// Stamp a closed or open polyline (flat [x,y,...], page space) offset by
/// `(off_x, off_y)` (for print bleed margin).
#[allow(clippy::too_many_arguments)]
fn stamp_polyline(
    out: &mut [u8],
    ow: u32,
    oh: u32,
    pts: &[f64],
    rgb: [u8; 3],
    closed: bool,
    half: i64,
    off_x: f64,
    off_y: f64,
) {
    let verts: Vec<(f64, f64)> = pts
        .as_chunks::<2>()
        .0
        .iter()
        .map(|p| (p[0] + off_x, p[1] + off_y))
        .collect();
    if verts.len() < 2 {
        return;
    }
    let half = half.clamp(0, 64);
    let segs = verts.len();
    let last = if closed { segs } else { segs - 1 };
    for s in 0..last {
        let a = verts[s];
        let b = verts[(s + 1) % segs];
        if !a.0.is_finite() || !a.1.is_finite() || !b.0.is_finite() || !b.1.is_finite() {
            continue;
        }
        let dx = b.0 - a.0;
        let dy = b.1 - a.1;
        let len = (dx * dx + dy * dy).sqrt();
        if !len.is_finite() || len > 65_536.0 {
            continue;
        }
        let steps = ((len * 2.0).ceil().max(1.0) as usize).min(65_536);
        for i in 0..=steps {
            let t = i as f64 / steps as f64;
            let x = (a.0 + dx * t).round() as i64;
            let y = (a.1 + dy * t).round() as i64;
            for ox in -half..half {
                for oy in -half..half {
                    let px = x + ox;
                    let py = y + oy;
                    if px < 0 || py < 0 || px >= ow as i64 || py >= oh as i64 {
                        continue;
                    }
                    let d = (((py as u32) * ow + (px as u32)) * 4) as usize;
                    out[d] = rgb[0];
                    out[d + 1] = rgb[1];
                    out[d + 2] = rgb[2];
                    out[d + 3] = 255;
                }
            }
        }
    }
}

/// Print-ready composite with per-cell border colors & widths: optional bleed
/// margin + paper background + page raster + styled cell borders.
pub fn compose_composite_styled(
    page: &[u8],
    w: u32,
    h: u32,
    borders: &[ExportBorder],
    paper: bool,
    bleed: bool,
) -> Vec<u8> {
    let b = if bleed { BLEED_PX } else { 0 };
    let ow = w + 2 * b;
    let oh = h + 2 * b;
    let mut out = vec![0u8; (ow as usize) * (oh as usize) * 4];
    if paper {
        for px in out.as_chunks_mut::<4>().0 {
            px[0] = PAPER_RGB[0];
            px[1] = PAPER_RGB[1];
            px[2] = PAPER_RGB[2];
            px[3] = 255;
        }
    }
    for y in 0..h {
        for x in 0..w {
            let s = ((y * w + x) * 4) as usize;
            let d = (((y + b) * ow + (x + b)) * 4) as usize;
            blend_px(&mut out[d..d + 4], &page[s..s + 4]);
        }
    }
    let off = b as f64;
    for cell in borders {
        if cell.width <= 0.0 {
            continue;
        }
        let half = ((cell.width / 2.0).ceil().max(1.0)) as i64;
        for pl in &cell.polylines {
            if cell.dashed {
                for seg in dash_polyline(pl, cell.width) {
                    stamp_polyline(&mut out, ow, oh, &seg, cell.rgb, false, half, off, off);
                }
            } else {
                stamp_polyline(&mut out, ow, oh, pl, cell.rgb, true, half, off, off);
            }
        }
    }
    out
}

/// Print-ready composite: optional bleed margin + paper background + page
/// raster + cell-border polylines (flat [x,y,...] per closed stroke).
/// Returns straight-alpha RGBA of `(w + 2b) x (h + 2b)`, `b = BLEED_PX` when
/// `bleed`. This is the export compositor v1 (cell-canvas rasters come later).
#[allow(clippy::too_many_arguments)]
pub fn compose_composite(
    page: &[u8],
    w: u32,
    h: u32,
    polylines: &[Vec<f64>],
    border_rgb: [u8; 3],
    border_w: f64,
    paper: bool,
    bleed: bool,
) -> Vec<u8> {
    let borders = if polylines.is_empty() {
        Vec::new()
    } else {
        vec![ExportBorder {
            polylines: polylines.to_vec(),
            rgb: border_rgb,
            width: border_w,
            dashed: false,
        }]
    };
    compose_composite_styled(page, w, h, &borders, paper, bleed)
}

/// Webtoon vertical strip (§6.15 / DESIGN §5.4): pages area-scaled to this
/// width and stacked top-to-bottom in reading order.
pub const WEBTOON_TARGET_W: u32 = 1080;
/// Tall-book canvas cap: a strip taller than this is downscaled uniformly
/// until it fits (the TS app's "canvas-cap auto-downscale for long books";
/// PNG viewers/encoders choke well beyond ~32k px).
pub const WEBTOON_MAX_H: u32 = 30_000;

/// One encoded webtoon strip: pixels + dimensions (the caller needs both to
/// encode a PNG).
#[derive(Clone, Debug, PartialEq)]
pub struct WebtoonStrip {
    pub rgba: Vec<u8>,
    pub w: u32,
    pub h: u32,
}

/// Area-average (box-filter) downscale of straight-alpha RGBA `w×h` →
/// `dw×dh`. Source and destination rectangles are computed by integer
/// floor-division so every source pixel contributes exactly once. Identity
/// sizes return a copy. (Naive per-channel averaging is exact for opaque
/// content — the paper-composited default — and acceptable at semi-
/// transparent edges.)
pub fn downsample_rgba(src: &[u8], w: u32, h: u32, dw: u32, dh: u32) -> Vec<u8> {
    let expected = (w as usize)
        .checked_mul(h as usize)
        .and_then(|n| n.checked_mul(4))
        .expect("downsample: dimensions overflow");
    assert_eq!(src.len(), expected, "downsample: buffer size");
    if dw == 0 || dh == 0 {
        return Vec::new();
    }
    if (dw, dh) == (w, h) {
        return src.to_vec();
    }
    let w = w as usize;
    let h = h as usize;
    let dw = dw as usize;
    let dh = dh as usize;
    let mut out = vec![0u8; dw * dh * 4];
    for dy in 0..dh {
        let y0 = dy * h / dh;
        let y1 = ((dy + 1) * h / dh).max(y0 + 1).min(h);
        for dx in 0..dw {
            let x0 = dx * w / dw;
            let x1 = ((dx + 1) * w / dw).max(x0 + 1).min(w);
            let (mut r, mut g, mut b, mut a, mut n) = (0u64, 0u64, 0u64, 0u64, 0u64);
            for y in y0..y1 {
                let row = y * w;
                for x in x0..x1 {
                    let p = (row + x) * 4;
                    r += src[p] as u64;
                    g += src[p + 1] as u64;
                    b += src[p + 2] as u64;
                    a += src[p + 3] as u64;
                    n += 1;
                }
            }
            if n == 0 {
                continue;
            }
            let q = (dy * dw + dx) * 4;
            out[q] = (r as f64 / n as f64).round() as u8;
            out[q + 1] = (g as f64 / n as f64).round() as u8;
            out[q + 2] = (b as f64 / n as f64).round() as u8;
            out[q + 3] = (a as f64 / n as f64).round() as u8;
        }
    }
    out
}

/// Stack uniform page rasters into one tall webtoon strip: each page is
/// area-scaled to `target_w` (box filter) and stacked in reading order. If
/// the stacked height would exceed `max_h`, one uniform scale keeps the whole
/// strip inside the cap (the width then shrinks below `target_w`).
pub fn compose_webtoon(
    pages: &[Vec<u8>],
    page_w: u32,
    page_h: u32,
    target_w: u32,
    max_h: u32,
) -> Result<WebtoonStrip, String> {
    if pages.is_empty() {
        return Err("webtoon: no pages".into());
    }
    if page_w == 0 || page_h == 0 || target_w == 0 || max_h == 0 {
        return Err("webtoon: dimensions must be non-zero".into());
    }
    let expected_page = (page_w as usize)
        .checked_mul(page_h as usize)
        .and_then(|n| n.checked_mul(4))
        .ok_or_else(|| "webtoon: page dimensions overflow".to_string())?;
    for (i, page) in pages.iter().enumerate() {
        if page.len() != expected_page {
            return Err(format!("webtoon: page {i} buffer length mismatch"));
        }
    }
    let n = pages.len() as f64;
    let s = (target_w as f64 / page_w as f64).min(max_h as f64 / (page_h as f64 * n));
    if !s.is_finite() || s <= 0.0 {
        return Err("webtoon: invalid scale".into());
    }
    let dw = ((page_w as f64) * s).round().max(1.0) as u32;
    let dh = ((page_h as f64) * s).round().max(1.0) as u32;
    let page_count = u32::try_from(pages.len()).map_err(|_| "webtoon: too many pages".to_string())?;
    let total_h = dh
        .checked_mul(page_count)
        .ok_or_else(|| "webtoon: strip height overflow".to_string())?;
    let total_bytes = (dw as usize)
        .checked_mul(total_h as usize)
        .and_then(|v| v.checked_mul(4))
        .ok_or_else(|| "webtoon: strip buffer overflow".to_string())?;
    let mut rgba = vec![0u8; total_bytes];
    for (i, page) in pages.iter().enumerate() {
        let small = downsample_rgba(page, page_w, page_h, dw, dh);
        let row_bytes = (dw * 4) as usize;
        let dst = i * (dh as usize) * row_bytes;
        for y in 0..dh as usize {
            let s0 = y * row_bytes;
            rgba[dst + s0..dst + s0 + row_bytes]
                .copy_from_slice(&small[s0..s0 + row_bytes]);
        }
    }
    Ok(WebtoonStrip {
        rgba,
        w: dw,
        h: total_h,
    })
}

#[cfg(test)]
mod composite_tests {
    use super::*;

    #[test]
    fn composite_bleed_grows_canvas_and_fills_margin() {
        let w = 64u32;
        let h = 32u32;
        let page = vec![0u8; (w * h * 4) as usize]; // fully transparent raster
        let out = compose_composite(&page, w, h, &[], [0, 0, 0], 2.0, true, true);
        assert_eq!(out.len() as u32, (w + 2 * BLEED_PX) * (h + 2 * BLEED_PX) * 4);
        // margin pixel is paper, opaque
        assert_eq!(&out[0..4], &[PAPER_RGB[0], PAPER_RGB[1], PAPER_RGB[2], 255]);
    }

    #[test]
    fn composite_without_bleed_keeps_page_size() {
        let w = 8u32;
        let h = 8u32;
        let page = vec![0u8; (w * h * 4) as usize];
        let out = compose_composite(&page, w, h, &[], [0, 0, 0], 2.0, false, false);
        assert_eq!(out.len(), (w * h * 4) as usize);
        assert!(out.as_chunks::<4>().0.iter().all(|p| p[3] == 0), "clear stays clear");
    }

    #[test]
    fn composite_blits_raster_and_stamps_borders() {
        let w = 16u32;
        let h = 16u32;
        let mut page = vec![0u8; (w * h * 4) as usize];
        // opaque red pixel at (4, 4)
        let s = ((4 * w + 4) * 4) as usize;
        page[s] = 255;
        page[s + 3] = 255;
        let border = vec![0.0, 0.0, 15.0, 0.0, 15.0, 15.0, 0.0, 15.0];
        let out = compose_composite(&page, w, h, &[border], [16, 16, 20], 2.0, false, false);
        let at = |x: u32, y: u32| {
            let d = ((y * w + x) * 4) as usize;
            (out[d], out[d + 1], out[d + 2], out[d + 3])
        };
        assert_eq!(at(4, 4), (255, 0, 0, 255), "raster blits through");
        assert_eq!(at(0, 0), (16, 16, 20, 255), "border corner stamped");
        assert_eq!(at(8, 0), (16, 16, 20, 255), "border edge stamped");
        assert_eq!(at(8, 8), (0, 0, 0, 0), "interior untouched");
    }

    #[test]
    fn dash_polyline_splits_a_closed_loop_into_runs() {
        // Two-vertex "loop" 0→20→0 on y=0, width 4 → dash 12, gap 9.6.
        // Single pass with phase carried across vertices (CORR-NEW-06.1
        // lesson): run [0,12], gap 9.6 (8 on the way out + 1.6 on the way
        // back), run [18.4 → 6.4]; the trailing partial gap is not drawn.
        let out = dash_polyline(&[0.0, 0.0, 20.0, 0.0], 4.0);
        assert_eq!(out.len(), 2, "two dash runs for a 40px loop");
        for run in &out {
            assert_eq!(run.len(), 4);
        }
        assert!((out[0][0] - 0.0).abs() < 1e-9 && (out[0][2] - 12.0).abs() < 1e-9);
        assert!((out[1][0] - 18.4).abs() < 1e-6);
        assert!((out[1][2] - 6.4).abs() < 1e-6);
        // Degenerate input yields nothing rather than panicking.
        assert!(dash_polyline(&[1.0, 2.0], 4.0).is_empty());
    }

    #[test]
    fn dashed_border_paints_fewer_pixels_than_solid() {
        let w = 40u32;
        let h = 40u32;
        let page = vec![0u8; (w * h * 4) as usize];
        let pl = vec![vec![5.0, 5.0, 35.0, 5.0, 35.0, 35.0, 5.0, 35.0]];
        let border = |dashed: bool| ExportBorder {
            polylines: pl.clone(),
            rgb: [16, 16, 20],
            width: 4.0,
            dashed,
        };
        let solid = compose_composite_styled(&page, w, h, &[border(false)], true, false);
        let dashed = compose_composite_styled(&page, w, h, &[border(true)], true, false);
        let ink = |buf: &[u8]| {
            buf.as_chunks::<4>()
                .0
                .iter()
                .filter(|p| p[3] > 0 && p[0] < 100 && p[1] < 100 && p[2] < 100)
                .count()
        };
        assert!(ink(&dashed) > 0, "dashed border still paints");
        assert!(
            ink(&dashed) < ink(&solid),
            "dashed covers less area than solid ({} vs {})",
            ink(&dashed),
            ink(&solid)
        );
    }

    #[test]
    fn downsample_and_webtoon_stack_and_cap() {
        // 2×2 → 1×1: per-channel area average (127.5 rounds to 128).
        let src = vec![
            255, 0, 0, 255, 0, 255, 0, 255,
            0, 0, 255, 255, 255, 255, 255, 0,
        ];
        assert_eq!(downsample_rgba(&src, 2, 2, 1, 1), vec![128, 128, 128, 191]);
        // Identity sizes copy through.
        assert_eq!(downsample_rgba(&src, 2, 2, 2, 2), src);

        // Two 2×2 pages, target width 4 → scale 2 → 4×4 per page, stacked.
        let p1 = vec![10u8; 2 * 2 * 4];
        let p2 = vec![20u8; 2 * 2 * 4];
        let strip = compose_webtoon(&[p1, p2], 2, 2, 4, 30_000).unwrap();
        assert_eq!((strip.w, strip.h), (4, 8));
        assert_eq!(strip.rgba[0], 10, "first page on top");
        assert_eq!(strip.rgba[(4 * 4 * 4) as usize], 20, "second below");

        // Cap: a stack that would exceed max_h is uniformly downscaled.
        let page = vec![7u8; 100 * 100 * 4];
        let pages = vec![page.clone(); 40];
        let capped = compose_webtoon(&pages, 100, 100, 1080, 5000).unwrap();
        // s = min(10.8, 5000/4000=1.25) → 125×125 per page, 5000 total.
        assert_eq!((capped.w, capped.h), (125, 5000));
        assert_eq!(capped.rgba[0], 7);

        assert!(compose_webtoon(&[], 2, 2, 4, 100).is_err());
    }
}
