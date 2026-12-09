import { describe, expect, it } from "vitest";
import { encodePngStraight, decodePngStraight } from "@gutterpen/engine";
import { zlibSync } from "fflate";

describe("BUG-18 lossless straight-alpha PNG codec", () => {
  it("round-trips low-alpha pixels bit-exactly", () => {
    const w = 4, h = 2;
    const src = new Uint8ClampedArray(w * h * 4);
    // the exact values the review calls out, plus a few neighbours
    const px: [number, number, number, number][] = [
      [200, 60, 90, 3], [40, 90, 160, 12], [255, 255, 255, 254],
      [0, 0, 0, 0], [128, 128, 128, 127], [7, 200, 60, 1],
      [250, 5, 5, 200], [3, 3, 3, 255],
    ];
    px.forEach(([r, g, b, a], i) => {
      src[i * 4] = r; src[i * 4 + 1] = g; src[i * 4 + 2] = b; src[i * 4 + 3] = a;
    });
    const bytes = encodePngStraight(src, w, h);
    const out = decodePngStraight(bytes);
    expect(out.width).toBe(w);
    expect(out.height).toBe(h);
    expect(Array.from(out.data)).toEqual(Array.from(src));
  });
  it("round-trips every alpha value 1..254", () => {
    const w = 254, h = 1;
    const src = new Uint8ClampedArray(w * 4);
    for (let i = 0; i < w; i++) {
      src[i * 4] = i * 255 / 253; src[i * 4 + 1] = 255 - i; src[i * 4 + 2] = i % 251;
      src[i * 4 + 3] = i + 1; // 1..254
    }
    const out = decodePngStraight(encodePngStraight(src, w, h));
    expect(Array.from(out.data)).toEqual(Array.from(src));
  });
});

describe("NEW-01/BUG-18 decode hardening", () => {
  const SIG = Uint8Array.of(0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a);
  const chunk = (type: string, data: Uint8Array): Uint8Array => {
    const out = new Uint8Array(12 + data.length);
    const dv = new DataView(out.buffer);
    dv.setUint32(0, data.length);
    for (let i = 0; i < 4; i++) out[4 + i] = type.charCodeAt(i);
    out.set(data, 8);
    return out;
  };
  const ihdr = (w: number, h: number, colorType = 6, interlace = 0): Uint8Array => {
    const d = new Uint8Array(13);
    const dv = new DataView(d.buffer);
    dv.setUint32(0, w);
    dv.setUint32(4, h);
    d[8] = 8; d[9] = colorType; d[12] = interlace;
    return d;
  };
  const cat = (...parts: Uint8Array[]): Uint8Array => {
    const n = parts.reduce((a, p) => a + p.length, 0);
    const out = new Uint8Array(n);
    let o = 0;
    for (const p of parts) { out.set(p, o); o += p.length; }
    return out;
  };
  it("rejects an oversized IHDR before allocating", () => {
    const bytes = cat(SIG, chunk("IHDR", ihdr(10000, 10000)), chunk("IEND", new Uint8Array(0)));
    expect(() => decodePngStraight(bytes)).toThrow(/dimensions out of bounds/);
  });
  it("rejects a truncated chunk", () => {
    const ih = chunk("IHDR", ihdr(4, 4));
    const truncated = cat(SIG, ih, ih.subarray(0, 20)); // IDAT-like len lies
    expect(() => decodePngStraight(truncated)).toThrow(/truncated PNG chunk/);
  });
  it("rejects interlaced PNGs", () => {
    const bytes = cat(SIG, chunk("IHDR", ihdr(4, 4, 6, 1)), chunk("IEND", new Uint8Array(0)));
    expect(() => decodePngStraight(bytes)).toThrow(/unsupported PNG format/);
  });
  it("rejects invalid scanline filter bytes", () => {
    // 1x1 RGBA, filter byte 99
    const raw = new Uint8Array([99, 255, 0, 0, 255]);
    const idat = zlibSync(raw);
    const bytes = cat(SIG, chunk("IHDR", ihdr(1, 1)), chunk("IDAT", idat), chunk("IEND", new Uint8Array(0)));
    expect(() => decodePngStraight(bytes)).toThrow(/bad scanline filter/);
  });
  it("rejects a missing IEND", () => {
    const raw = new Uint8Array([0, 255, 0, 0, 255]);
    const bytes = cat(SIG, chunk("IHDR", ihdr(1, 1)), chunk("IDAT", zlibSync(raw)));
    expect(() => decodePngStraight(bytes)).toThrow(/missing IEND/);
  });
  it("rejects colorType 2 (RGB) — callers fall back to the browser decoder", () => {
    const bytes = cat(SIG, chunk("IHDR", ihdr(1, 1, 2)), chunk("IEND", new Uint8Array(0)));
    expect(() => decodePngStraight(bytes)).toThrow(/unsupported PNG format/);
  });
});
