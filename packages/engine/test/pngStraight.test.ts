import { describe, expect, it } from "vitest";
import { encodePngStraight, decodePngStraight } from "@gutterpen/engine";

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
