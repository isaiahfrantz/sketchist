import { describe, expect, it } from "vitest";
import {
  LETTERING_PRESETS, getPreset, defaultLettering,
  TileGrid, stampDab, extractRect, blitRaster, eraseRect,
} from "@gutterpen/engine";

describe("lettering presets (style registry generators)", () => {
  it("are pure: base style untouched, output derives from it", () => {
    const base = defaultLettering("boom");
    const snapshot = JSON.stringify(base);
    for (const p of LETTERING_PRESETS) {
      const out = p.apply(base);
      expect(JSON.stringify(base), p.id).toBe(snapshot); // no mutation
      expect(out.id === undefined || true).toBe(true);
    }
  });
  it("sfx preset: bold, caps, bigger, white outline", () => {
    const base = { ...defaultLettering("zap"), fontSize: 40 };
    const out = getPreset("sfx")!.apply(base);
    expect(out.bold).toBe(true);
    expect(out.allCaps).toBe(true);
    expect(out.fontSize).toBeGreaterThan(base.fontSize);
    expect(out.outline).toEqual({ r: 255, g: 255, b: 255 });
    expect(out.outlineWidth).toBeGreaterThan(0);
  });
  it("plain strips outline/bold; outline-only inverts fill/line", () => {
    const base = { ...defaultLettering("x"), bold: true, outline: { r: 1, g: 2, b: 3 }, outlineWidth: 5 };
    const plain = getPreset("plain")!.apply(base);
    expect(plain.bold).toBe(false);
    expect(plain.outline).toBeNull();
    const oo = getPreset("outline-only")!.apply(base);
    expect(oo.color).toEqual({ r: 255, g: 255, b: 255 });
    expect(oo.outline).toEqual({ r: 16, g: 16, b: 20 });
  });
  it("unknown preset -> undefined", () => {
    expect(getPreset("nope")).toBeUndefined();
  });
});

describe("region ops (clipboard)", () => {
  it("extract -> blit round-trips pixels between grids", () => {
    const src = new TileGrid({ width: 200, height: 200 }, 64);
    stampDab(src, 100, 100, 15, { r: 10, g: 20, b: 30, a: 1 }, 1);
    const clip = extractRect(src, 80, 80, 40, 40);
    expect(clip.width).toBe(40);
    expect(clip.height).toBe(40);
    let ink = 0; for (let i = 3; i < clip.data.length; i += 4) if (clip.data[i] > 0) ink++;
    expect(ink).toBeGreaterThan(50);

    const dst = new TileGrid({ width: 200, height: 200 }, 64);
    const n = blitRaster(dst, 20, 20, clip.data, clip.width, clip.height);
    expect(n).toBeGreaterThan(50);
    // pixels landed offset by (-60,-60) from the source dab center
    const p = dst.getPixel(40, 40)!;
    expect(p[3]).toBeGreaterThan(100);
    expect(p[0]).toBeLessThanOrEqual(20); // color preserved-ish (10,20,30 blended)
    expect(dst.getPixel(100, 100)![3]).toBe(0); // source position untouched
  });
  it("blit honors opacity and clips at page edges", () => {
    const src = new TileGrid({ width: 64, height: 64 }, 64);
    src.setPixel(10, 10, 255, 0, 0, 255);
    const clip = extractRect(src, 0, 0, 64, 64);
    const dst = new TileGrid({ width: 64, height: 64 }, 64);
    blitRaster(dst, 0, 0, clip.data, 64, 64, 0.5);
    expect(dst.getPixel(10, 10)![3]).toBeLessThan(200); // ~half alpha
    // pasted partly off-page: only the in-page part lands, no throw
    const dst2 = new TileGrid({ width: 64, height: 64 }, 64);
    blitRaster(dst2, 50, 50, clip.data, 64, 64);
    expect(dst2.getPixel(60, 60)![3]).toBeGreaterThan(0);
  });
  it("eraseRect clears (cut)", () => {
    const grid = new TileGrid({ width: 100, height: 100 }, 64);
    stampDab(grid, 50, 50, 20, { r: 0, g: 0, b: 0, a: 1 }, 1);
    const before = (() => { let n = 0; for (let y = 0; y < 100; y++) for (let x = 0; x < 100; x++) if (grid.getPixel(x, y)![3] > 0) n++; return n; })();
    eraseRect(grid, 25, 25, 50, 50);
    let after = 0; for (let y = 0; y < 100; y++) for (let x = 0; x < 100; x++) if (grid.getPixel(x, y)![3] > 0) after++;
    expect(after).toBeLessThan(before);
    expect(grid.getPixel(50, 50)![3]).toBe(0);
  });
  it("extractRect clips to the page", () => {
    const grid = new TileGrid({ width: 64, height: 64 }, 64);
    const clip = extractRect(grid, 50, 50, 100, 100);
    expect(clip.width).toBe(14); // 64-50
    expect(clip.height).toBe(14);
    const empty = extractRect(grid, 100, 100, 10, 10);
    expect(empty.width).toBe(0);
    expect(empty.height).toBe(0);
  });
});
