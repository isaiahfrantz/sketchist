//! gpen-format — page/book file formats and tile pixel encoding.
//!
//! M2c: straight-alpha RGBA tile encoding to PNG so the Flutter side can
//! upload dirty tiles as `ui.Image` (dart:ui has no raw-bytes image ctor).

pub fn encode_tile_png(rgba: &[u8], size: u32) -> Vec<u8> {
    let mut out = Vec::new();
    {
        let mut enc = png::Encoder::new(&mut out, size, size);
        enc.set_color(png::ColorType::Rgba);
        enc.set_compression(png::Compression::Fast);
        let mut w = enc.write_header().expect("png dims");
        w.write_image_data(rgba).expect("png buffer");
        w.finish().expect("png finish");
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tile_png_round_trips_through_the_decoder() {
        let size = 4u32;
        let mut rgba = vec![0u8; (size * size * 4) as usize];
        for i in 0..(size * size) as usize {
            rgba[i * 4] = (i * 7) as u8;
            rgba[i * 4 + 1] = (i * 3) as u8;
            rgba[i * 4 + 2] = (i * 11) as u8;
            rgba[i * 4 + 3] = if i % 2 == 0 { 255 } else { 90 };
        }
        let png_bytes = encode_tile_png(&rgba, size);
        assert_eq!(&png_bytes[0..8], b"\x89PNG\r\n\x1a\n");

        let decoder = png::Decoder::new(png_bytes.as_slice());
        let mut reader = decoder.read_info().expect("info");
        let color = reader.info().color_type;
        let width = reader.info().width;
        let height = reader.info().height;
        assert_eq!(color, png::ColorType::Rgba);
        assert_eq!(width, size);
        assert_eq!(height, size);
        let mut decoded = vec![0u8; reader.output_buffer_size()];
        let out = reader.next_frame(&mut decoded).expect("frame");
        assert_eq!(&decoded[..out.buffer_size()], &rgba[..]);
    }
}
