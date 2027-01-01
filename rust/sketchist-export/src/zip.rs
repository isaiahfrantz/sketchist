//! Minimal deterministic ZIP writer — CBZ page archives (DESIGN §5.2) and
//! the future `.gpen` book export. Pure Rust on existing deps: flate2
//! deflate (level 6, matching the TS app's `zipSync(..., { level: 6 })`) +
//! a hand-rolled CRC-32 (IEEE 802.3, reflected polynomial `0xEDB88320`);
//! no new crates, no C toolchain (the podman Linux build stays header-free).
//!
//! Determinism contract (inherited from the `.gpen` format doc): entries are
//! written in the given order with a fixed DOS timestamp (1980-01-01) and no
//! extra fields, so identical inputs produce byte-identical archives.
//!
//! Writer-only by design — `.gpen`/CBZ *import* would add a bounded reader
//! (the TS app's `zipEntries` pattern) as a later pass.

/// Fixed DOS timestamp for byte-determinism: 1980-01-01 00:00:00.
const DOS_TIME: u16 = 0;
/// `(year-1980) << 9 | month << 5 | day` for 1980-01-01.
const DOS_DATE: u16 = 0x0021;

fn push_u16(out: &mut Vec<u8>, v: u16) {
    out.extend_from_slice(&v.to_le_bytes());
}

fn push_u32(out: &mut Vec<u8>, v: u32) {
    out.extend_from_slice(&v.to_le_bytes());
}

/// CRC-32 (IEEE 802.3) — the zip per-entry checksum. The table is built once
/// per process (`OnceLock`) and shared by every entry/call.
fn crc32(data: &[u8]) -> u32 {
    static TABLE: std::sync::OnceLock<[u32; 256]> = std::sync::OnceLock::new();
    let table = TABLE.get_or_init(|| {
        let mut t = [0u32; 256];
        for (i, slot) in t.iter_mut().enumerate() {
            let mut c = i as u32;
            for _ in 0..8 {
                c = if c & 1 != 0 { 0xEDB8_8320 ^ (c >> 1) } else { c >> 1 };
            }
            *slot = c;
        }
        t
    });
    let mut crc = 0xFFFF_FFFFu32;
    for &b in data {
        crc = table[((crc ^ b as u32) & 0xFF) as usize] ^ (crc >> 8);
    }
    crc ^ 0xFFFF_FFFF
}

/// Write `entries` (name, uncompressed bytes — order preserved, duplicates
/// rejected) as a deflate-level-6 zip archive.
///
/// Errors: empty list, empty/duplicate names, names ≥ 64 KiB (zip limit),
/// entries ≥ 4 GiB (zip32 limit; zip64 not implemented).
pub fn write_zip_deflate(entries: &[(String, Vec<u8>)]) -> Result<Vec<u8>, String> {
    if entries.is_empty() {
        return Err("zip: no entries".into());
    }
    if entries.len() > u16::MAX as usize {
        return Err("zip: too many entries for zip32".into());
    }
    let mut seen: std::collections::HashSet<&str> = std::collections::HashSet::new();
    for (name, data) in entries {
        if name.is_empty() {
            return Err("zip: empty entry name".into());
        }
        if name.starts_with('/')
            || name.contains('\\')
            || name.contains('\0')
            || name.split('/').any(|seg| seg == "..")
        {
            return Err(format!("zip: unsafe entry name: {name:?}"));
        }
        if name.len() > 0xFFFF {
            return Err(format!("zip: entry name too long: {:.32}…", name));
        }
        if data.len() > u32::MAX as usize {
            return Err(format!("zip: entry too large for zip32: {name:?}"));
        }
        if !seen.insert(name.as_str()) {
            return Err(format!("zip: duplicate entry \"{name}\""));
        }
    }

    let mut out: Vec<u8> = Vec::new();
    let mut central: Vec<u8> = Vec::new();
    for (name, data) in entries {
        let name_b = name.as_bytes();
        let crc = crc32(data);
        let mut enc =
            flate2::write::DeflateEncoder::new(Vec::new(), flate2::Compression::new(6));
        std::io::Write::write_all(&mut enc, data)
            .map_err(|e| format!("zip: deflate {name}: {e}"))?;
        let comp = enc
            .finish()
            .map_err(|e| format!("zip: deflate finish {name}: {e}"))?;
        let offset = u32::try_from(out.len())
            .map_err(|_| format!("zip: archive offset exceeds zip32 limit at {name:?}"))?;
        let comp_len = u32::try_from(comp.len())
            .map_err(|_| format!("zip: compressed entry exceeds zip32 limit: {name:?}"))?;

        // Local file header.
        out.extend_from_slice(b"PK\x03\x04");
        push_u16(&mut out, 20); // version needed: 2.0
        push_u16(&mut out, 0); // general flags
        push_u16(&mut out, 8); // method: deflate
        push_u16(&mut out, DOS_TIME);
        push_u16(&mut out, DOS_DATE);
        push_u32(&mut out, crc);
        push_u32(&mut out, comp_len);
        push_u32(&mut out, data.len() as u32);
        push_u16(&mut out, name_b.len() as u16);
        push_u16(&mut out, 0); // extra length
        out.extend_from_slice(name_b);
        out.extend_from_slice(&comp);

        // Central directory record.
        central.extend_from_slice(b"PK\x01\x02");
        push_u16(&mut central, 20); // version made by
        push_u16(&mut central, 20); // version needed
        push_u16(&mut central, 0); // flags
        push_u16(&mut central, 8); // method
        push_u16(&mut central, DOS_TIME);
        push_u16(&mut central, DOS_DATE);
        push_u32(&mut central, crc);
        push_u32(&mut central, comp_len);
        push_u32(&mut central, data.len() as u32);
        push_u16(&mut central, name_b.len() as u16);
        push_u16(&mut central, 0); // extra length
        push_u16(&mut central, 0); // comment length
        push_u16(&mut central, 0); // disk number start
        push_u16(&mut central, 0); // internal attrs
        push_u32(&mut central, 0); // external attrs
        push_u32(&mut central, offset);
        central.extend_from_slice(name_b);
    }

    let cd_offset = u32::try_from(out.len())
        .map_err(|_| "zip: central directory offset exceeds zip32 limit".to_string())?;
    let cd_len = u32::try_from(central.len())
        .map_err(|_| "zip: central directory size exceeds zip32 limit".to_string())?;
    out.extend_from_slice(&central);

    // End-of-central-directory record (no archive comment).
    out.extend_from_slice(b"PK\x05\x06");
    push_u16(&mut out, 0); // this disk
    push_u16(&mut out, 0); // cd start disk
    push_u16(&mut out, entries.len() as u16);
    push_u16(&mut out, entries.len() as u16);
    push_u32(&mut out, cd_len);
    push_u32(&mut out, cd_offset);
    push_u16(&mut out, 0); // comment length
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use flate2::read::DeflateDecoder;
    use std::io::Read;

    #[test]
    fn crc32_matches_the_standard_check_value() {
        // IEEE check value for "123456789".
        assert_eq!(crc32(b"123456789"), 0xCBF4_3926);
        assert_eq!(crc32(b""), 0);
    }

    #[test]
    fn writes_a_parseable_deterministic_archive() {
        let entries = vec![
            ("page-001.png".to_string(), b"PNGDATA-one".to_vec()),
            ("page-002.png".to_string(), b"PNGDATA-two-two-two".to_vec()),
        ];
        let a = write_zip_deflate(&entries).unwrap();
        let b = write_zip_deflate(&entries).unwrap();
        assert_eq!(a, b, "same inputs must produce byte-identical archives");
        assert!(a.starts_with(b"PK\x03\x04"));
        // EOCD is the last record: signature at len-22, no comment.
        assert_eq!(&a[a.len() - 22..a.len() - 18], b"PK\x05\x06");
        assert_eq!(u16::from_le_bytes([a[a.len() - 2], a[a.len() - 1]]), 0);

        // Walk the local headers in order; inflate each payload back.
        let mut i = 0usize;
        let mut names: Vec<String> = Vec::new();
        for (name, data) in &entries {
            assert_eq!(&a[i..i + 4], b"PK\x03\x04", "local header at {i}");
            assert_eq!(u16::from_le_bytes([a[i + 8], a[i + 9]]), 8, "deflate");
            let crc = u32::from_le_bytes([a[i + 14], a[i + 15], a[i + 16], a[i + 17]]);
            let comp_len =
                u32::from_le_bytes([a[i + 18], a[i + 19], a[i + 20], a[i + 21]]) as usize;
            let raw_len =
                u32::from_le_bytes([a[i + 22], a[i + 23], a[i + 24], a[i + 25]]) as usize;
            let name_len = u16::from_le_bytes([a[i + 26], a[i + 27]]) as usize;
            let extra_len = u16::from_le_bytes([a[i + 28], a[i + 29]]) as usize;
            assert_eq!(&a[i + 30..i + 30 + name_len], name.as_bytes());
            assert_eq!(raw_len, data.len());
            assert_eq!(crc, crc32(data));
            let start = i + 30 + name_len + extra_len;
            let mut back = Vec::new();
            DeflateDecoder::new(&a[start..start + comp_len])
                .read_to_end(&mut back)
                .unwrap();
            assert_eq!(back, *data);
            i = start + comp_len;
            names.push(name.clone());
        }
        assert_eq!(names, vec!["page-001.png", "page-002.png"]);

        // Central directory + EOCD bookkeeping.
        assert_eq!(&a[i..i + 4], b"PK\x01\x02");
        let eocd = a.len() - 22;
        assert_eq!(&a[eocd..eocd + 4], b"PK\x05\x06");
        let count = u16::from_le_bytes([a[eocd + 8], a[eocd + 9]]);
        assert_eq!(count as usize, entries.len());
        let cd_size =
            u32::from_le_bytes([a[eocd + 12], a[eocd + 13], a[eocd + 14], a[eocd + 15]])
                as usize;
        let cd_off =
            u32::from_le_bytes([a[eocd + 16], a[eocd + 17], a[eocd + 18], a[eocd + 19]])
                as usize;
        assert_eq!(cd_off, i);
        assert_eq!(cd_size, a.len() - 22 - cd_off);
    }

    #[test]
    fn rejects_empty_duplicate_and_oversize_names() {
        assert!(write_zip_deflate(&[]).is_err());
        let dup = vec![
            ("a".to_string(), b"1".to_vec()),
            ("a".to_string(), b"2".to_vec()),
        ];
        assert!(write_zip_deflate(&dup).is_err());
        assert!(write_zip_deflate(&[(String::new(), b"1".to_vec())]).is_err());
        let long = "x".repeat(0xFFFF + 1);
        assert!(write_zip_deflate(&[(long, b"1".to_vec())]).is_err());
    }
}
