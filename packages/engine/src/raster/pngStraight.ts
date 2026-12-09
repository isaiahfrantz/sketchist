import { unzlibSync, zlibSync } from "fflate";

/**
 * BUG-18: lossless straight-alpha PNG codec (BUG-18 / DESIGN §11).
 *
 * TileGrid stores straight (non-premultiplied) RGBA. Canvas2D backing stores
 * hold 8-bit PREMULTIPLIED alpha, so the old OffscreenCanvas round-trip
 * quantized RGB of low-alpha pixels on every save/reload cycle. This codec
 * encodes/decodes raw straight RGBA through fflate's zlib — bit-exact for
 * every [r,g,b,a], works in Node tests and browsers alike.
 */

const SIG = Uint8Array.of(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a);

let CRC_TABLE: Uint32Array | null = null;
function crcTable(): Uint32Array {
  if (CRC_TABLE) return CRC_TABLE;
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  CRC_TABLE = t;
  return t;
}
function crc32(buf: Uint8Array): number {
  const t = crcTable();
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i++) c = t[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}
function chunk(type: string, data: Uint8Array): Uint8Array {
  const out = new Uint8Array(data.length + 12);
  const dv = new DataView(out.buffer);
  dv.setUint32(0, data.length);
  for (let i = 0; i < 4; i++) out[4 + i] = type.charCodeAt(i);
  out.set(data, 8);
  dv.setUint32(8 + data.length, crc32(out.subarray(4, 8 + data.length)));
  return out;
}

/** Encode straight RGBA (row-major, 4 bytes/px) as an 8-bit PNG (filter 0). */
export function encodePngStraight(data: Uint8ClampedArray | Uint8Array, width: number, height: number): Uint8Array {
  const raw = new Uint8Array(height * (1 + width * 4));
  for (let y = 0; y < height; y++) {
    raw[y * (1 + width * 4)] = 0; // filter: None
    raw.set(data.subarray(y * width * 4, (y + 1) * width * 4), y * (1 + width * 4) + 1);
  }
  const ihdr = new Uint8Array(13);
  const dv = new DataView(ihdr.buffer);
  dv.setUint32(0, width);
  dv.setUint32(4, height);
  ihdr[8] = 8;  // bit depth
  ihdr[9] = 6;  // colour type: truecolour + alpha
  ihdr[10] = 0; ihdr[11] = 0; ihdr[12] = 0;
  const idat = zlibSync(raw, { level: 6 });
  const parts: Uint8Array[] = [SIG, chunk("IHDR", ihdr), chunk("IDAT", idat), chunk("IEND", new Uint8Array(0))];
  const total = parts.reduce((n, p) => n + p.length, 0);
  const out = new Uint8Array(total);
  let off = 0;
  for (const p of parts) { out.set(p, off); off += p.length; }
  return out;
}

/** Decode an 8-bit RGBA PNG (all five scanline filters supported, so tiles
 *  written by the old Canvas2D codec still read back).
 *  NEW-01/BUG-18: untrusted input (.gtoolkit stamp PNGs) — every chunk length,
 *  the IHDR shape, the inflated size and the scanline filters are validated
 *  before allocating, so a bomb or a truncated file cannot OOM or read OOB. */
export interface PngDecodeOpts {
  /** reject images wider/taller than this before allocating (default 4096) */
  maxDim?: number;
  /** reject IDAT streams larger than this compressed (default 64 MB) */
  maxCompressed?: number;
}

export function decodePngStraight(
  bytes: Uint8Array, opts: PngDecodeOpts = {},
): { width: number; height: number; data: Uint8ClampedArray } {
  const maxDim = opts.maxDim ?? 4096;
  const maxCompressed = opts.maxCompressed ?? 64 * 1024 * 1024;
  if (bytes.length < 8 || SIG.some((b, i) => bytes[i] !== b)) throw new Error("not a PNG");
  let off = 8;
  let width = 0, height = 0;
  let sawIhdr = false, sawIend = false;
  const idat: Uint8Array[] = [];
  const dv = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  while (off + 12 <= bytes.length) {
    const len = dv.getUint32(off);
    // chunk bound: 8-byte header + payload + 4-byte CRC must all be present
    if (len > bytes.length - off - 12) throw new Error("truncated PNG chunk");
    const type = String.fromCharCode(bytes[off + 4], bytes[off + 5], bytes[off + 6], bytes[off + 7]);
    const data = bytes.subarray(off + 8, off + 8 + len);
    if (type === "IHDR") {
      if (sawIhdr || len !== 13) throw new Error("bad IHDR");
      width = dv.getUint32(off + 8);
      height = dv.getUint32(off + 12);
      if (data[8] !== 8 || data[9] !== 6 || data[10] !== 0 || data[11] !== 0 || data[12] !== 0)
        throw new Error("unsupported PNG format");
      // dimension cap BEFORE the big allocation
      if (width === 0 || height === 0 || width > maxDim || height > maxDim)
        throw new Error("PNG dimensions out of bounds");
      sawIhdr = true;
    } else if (type === "IDAT") {
      if (!sawIhdr) throw new Error("IDAT before IHDR");
      idat.push(data);
    }
    else if (type === "IEND") { sawIend = true; break; }
    off += 12 + len;
  }
  if (!sawIhdr) throw new Error("missing IHDR");
  if (!sawIend) throw new Error("missing IEND");
  const comp = concat(idat);
  if (comp.length > maxCompressed) throw new Error("IDAT stream too large");
  const stride = width * 4;
  const expect = height * (1 + stride);
  // NEW-05: pre-bound the inflate so a crafted bomb cannot allocate gigabytes
  // before the length check; the +1 sentinel lets us detect truncation (a
  // bomb inflates past `expect` and is cut at expect+1 → rejected below).
  const raw = unzlibSync(comp, { out: new Uint8Array(expect + 1) });
  if (raw.length !== expect) throw new Error("IDAT size mismatch");
  const out = new Uint8ClampedArray(width * height * 4);
  const prev = new Uint8Array(stride);
  let pos = 0;
  for (let y = 0; y < height; y++) {
    const filter = raw[pos++];
    if (filter > 4) throw new Error("bad scanline filter");
    const line = raw.subarray(pos, pos + stride);
    pos += stride;
    const cur = new Uint8Array(stride);
    for (let x = 0; x < stride; x++) {
      const a = x >= 4 ? cur[x - 4] : 0;
      const b = prev[x];
      const c = x >= 4 ? prev[x - 4] : 0;
      let v = line[x];
      if (filter === 1) v += a;
      else if (filter === 2) v += b;
      else if (filter === 3) v += (a + b) >> 1;
      else if (filter === 4) {
        const p = a + b - c;
        const pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
        v += pa <= pb && pa <= pc ? a : pb <= pc ? b : c;
      }
      cur[x] = v & 0xff;
    }
    out.set(cur, y * stride);
    prev.set(cur);
  }
  return { width, height, data: out };
}

function concat(parts: Uint8Array[]): Uint8Array {
  const total = parts.reduce((n, p) => n + p.length, 0);
  const out = new Uint8Array(total);
  let off = 0;
  for (const p of parts) { out.set(p, off); off += p.length; }
  return out;
}