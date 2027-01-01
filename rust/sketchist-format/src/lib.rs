//! sketchist-format — page/book file formats and tile pixel encoding.
//!
//! M2c: straight-alpha RGBA tile encoding to PNG for disk persistence.
//! Review BUG-STORAGE-01: encode is fallible (no panics) and decode exists
//! with NEW-01/BUG-18 bomb bounds (IHDR validated before any allocation).

/// Failure modes for tile encoding/decoding.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum FormatError {
    /// Buffer length does not match `size * size * 4`.
    SizeMismatch,
    /// Zero or absurd dimensions (32-bit overflow / OOM guard).
    DimTooLarge { dim: u32 },
    /// Not a PNG we can decode (bad signature, non-Rgba, truncated).
    BadPng(String),
}

impl std::fmt::Display for FormatError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            FormatError::SizeMismatch => write!(f, "pixel buffer length mismatch"),
            FormatError::DimTooLarge { dim } => write!(f, "dimension {dim} exceeds limit"),
            FormatError::BadPng(msg) => write!(f, "bad png: {msg}"),
        }
    }
}

impl std::error::Error for FormatError {}

pub type FormatResult<T> = std::result::Result<T, FormatError>;

/// Hard ceiling for decode dimensions (tiles are 256px; stamps ≤ 4k).
pub const MAX_DIM: u32 = 4096;

/// Hard ceiling for encoded input length (SEC-NEW-03.1).
pub const MAX_INPUT_BYTES: usize = 16 * 1024 * 1024;

/// Straight-alpha RGBA buffer (`width × height`) → PNG bytes.
pub fn encode_rgba_png(rgba: &[u8], width: u32, height: u32) -> FormatResult<Vec<u8>> {
    if width == 0 || height == 0 || width > MAX_DIM || height > MAX_DIM {
        return Err(FormatError::DimTooLarge {
            dim: width.max(height),
        });
    }
    let want = (width as usize)
        .checked_mul(height as usize)
        .and_then(|px| px.checked_mul(4))
        .ok_or(FormatError::DimTooLarge {
            dim: width.max(height),
        })?;
    if rgba.len() != want {
        return Err(FormatError::SizeMismatch);
    }
    let mut out = Vec::new();
    {
        let mut enc = png::Encoder::new(&mut out, width, height);
        enc.set_color(png::ColorType::Rgba);
        enc.set_compression(png::Compression::Fast);
        let mut w = enc
            .write_header()
            .map_err(|e| FormatError::BadPng(e.to_string()))?;
        w.write_image_data(rgba)
            .map_err(|e| FormatError::BadPng(e.to_string()))?;
        w.finish()
            .map_err(|e| FormatError::BadPng(e.to_string()))?;
    }
    Ok(out)
}

/// Straight-alpha RGBA tile → PNG bytes. Fallible: mismatched buffers or
/// zero size are errors, not panics (review BUG-STORAGE-01.5).
pub fn encode_tile_png(rgba: &[u8], size: u32) -> FormatResult<Vec<u8>> {
    encode_rgba_png(rgba, size, size)
}

/// PNG bytes → straight-alpha RGBA tile + dimensions. NEW-01/BUG-18 bounds:
/// IHDR is validated (and the allocation bounded) BEFORE any inflate; only
/// Rgba color type is accepted (stamps may add conversion later).
pub fn decode_tile_png(png: &[u8], max_dim: u32) -> FormatResult<(Vec<u8>, u32, u32)> {
    // SEC-NEW-03.1: bound the input before the parser touches any chunks
    if png.len() > MAX_INPUT_BYTES {
        return Err(FormatError::BadPng("png exceeds 16 MB".to_string()));
    }
    let max_dim = max_dim.min(MAX_DIM);
    // Bound png::Decoder memory BEFORE read_info() so ancillary chunks
    // (zTXt/iTXt/iCCP) cannot inflate 64 MiB before the IHDR dimension gate.
    let max_bytes = (max_dim as usize)
        .checked_mul(max_dim as usize)
        .and_then(|px| px.checked_mul(4))
        .and_then(|b| b.checked_add(64 * 1024))
        .unwrap_or(MAX_INPUT_BYTES);
    let limits = png::Limits { bytes: max_bytes };
    let decoder = png::Decoder::new_with_limits(png, limits);
    let mut reader = decoder
        .read_info()
        .map_err(|e| FormatError::BadPng(e.to_string()))?;
    // copy IHDR facts out before next_frame() takes a mutable borrow
    let (width, height, color, depth) = {
        let info = reader.info();
        (info.width, info.height, info.color_type, info.bit_depth)
    };
    if width == 0 || height == 0 || width > max_dim || height > max_dim {
        return Err(FormatError::DimTooLarge { dim: width.max(height) });
    }
    if color != png::ColorType::Rgba || depth != png::BitDepth::Eight {
        return Err(FormatError::BadPng(format!(
            "unsupported color/depth {color:?}/{depth:?}"
        )));
    }
    let want = (width as usize)
        .checked_mul(height as usize)
        .and_then(|px| px.checked_mul(4))
        .ok_or(FormatError::DimTooLarge { dim: width.max(height) })?;
    let mut decoded = vec![0u8; want];
    let out = reader
        .next_frame(&mut decoded)
        .map_err(|e| FormatError::BadPng(e.to_string()))?;
    if out.buffer_size() != want {
        return Err(FormatError::BadPng(format!(
            "decoded size {} != expected {}",
            out.buffer_size(),
            want
        )));
    }
    Ok((decoded, width, height))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn tile(size: u32) -> Vec<u8> {
        let mut rgba = vec![0u8; (size * size * 4) as usize];
        for i in 0..(size * size) as usize {
            rgba[i * 4] = (i * 7) as u8;
            rgba[i * 4 + 1] = (i * 3) as u8;
            rgba[i * 4 + 2] = (i * 11) as u8;
            rgba[i * 4 + 3] = if i % 2 == 0 { 255 } else { 90 };
        }
        rgba
    }

    #[test]
    fn tile_png_round_trips_through_the_decoder() {
        let size = 4u32;
        let rgba = tile(size);
        let png_bytes = encode_tile_png(&rgba, size).unwrap();
        assert_eq!(&png_bytes[0..8], b"\x89PNG\r\n\x1a\n");
        let (decoded, w, h) = decode_tile_png(&png_bytes, MAX_DIM).unwrap();
        assert_eq!((w, h), (size, size));
        assert_eq!(decoded, rgba);
    }

    #[test]
    fn encode_rejects_mismatched_buffers_and_zero_size() {
        assert_eq!(encode_tile_png(&[0u8; 7], 4), Err(FormatError::SizeMismatch));
        assert_eq!(encode_tile_png(&[], 0), Err(FormatError::DimTooLarge { dim: 0 }));
    }

    #[test]
    fn decode_rejects_oversized_input() {
        // SEC-NEW-03.1: bounded before chunk parsing
        let big = vec![0u8; MAX_INPUT_BYTES + 1];
        assert!(matches!(
            decode_tile_png(&big, MAX_DIM),
            Err(FormatError::BadPng(_))
        ));
    }

    #[test]
    fn decode_rejects_garbage_and_oversized_ihdr() {
        // not a png at all
        assert!(matches!(
            decode_tile_png(b"nope", MAX_DIM),
            Err(FormatError::BadPng(_))
        ));
        fn crc32(buf: &[u8]) -> u32 {
            let mut table = [0u32; 256];
            for i in 0..256u32 {
                let mut c = i;
                for _ in 0..8 {
                    c = if c & 1 != 0 { 0xedb88320 ^ (c >> 1) } else { c >> 1 };
                }
                table[i as usize] = c;
            }
            let mut c = 0xffffffffu32;
            for b in buf {
                c = table[((c ^ *b as u32) & 0xff) as usize] ^ (c >> 8);
            }
            !c
        }

        // bomb: a REAL small png whose IHDR claims 100000x100000; the dim
        // gate must fire before any inflate/allocation (NEW-01/BUG-18)
        let mut bomb = encode_tile_png(&tile(2), 2).unwrap();
        // layout: 8 sig + 4 len + 4 "IHDR" => IHDR data starts at 16;
        // width at 16..20, height at 20..24, CRC at 29..33
        bomb[16..20].copy_from_slice(&100000u32.to_be_bytes());
        bomb[20..24].copy_from_slice(&100000u32.to_be_bytes());
        let crc_input = bomb[12..29].to_vec();
        bomb[29..33].copy_from_slice(&crc32(&crc_input).to_be_bytes());
        let err = decode_tile_png(&bomb, MAX_DIM).unwrap_err();
        assert_eq!(err, FormatError::DimTooLarge { dim: 100000 });
    }
}
