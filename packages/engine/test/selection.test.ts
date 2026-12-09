import { describe, expect, it } from "vitest";
import {
  TileGrid, stampDab,
  floodSelect, growMask, shrinkMask, extractMask, eraseMask,
  recolorMask, invertMask, flipMask, rotateMask, stretchMask,
  type SelMask,
} from "@gutterpen/engine";

const grid = (w = 200, h = 120) => new TileGrid({ width: w, height: h });
const dark = { r: 30, g: 30, b: 30, a: 1 };
const count = (m: SelMask) => { let n = 0; for (const v of m.data) n += v; return n; };
const at = (m: SelMask, x: number, y: number) => {
  const dx = x - m.ox, dy = y - m.oy;
  return dx >= 0 && dy >= 0 && dx < m.w && dy < m.h ? m.data[dy * m.w + dx] : 0;
};

describe("floodSelect (content-aware magic select)", () => {
  it("selects only the clicked blob", () => {
    const g = grid();
    stampDab(g, 40, 40, 8, dark, 1);
    stampDab(g, 150, 40, 8, dark, 1);
    const m = floodSelect(g, 40, 40)!;
    expect(count(m)).toBeGreaterThan(50);
    expect(at(m, 40, 40)).toBe(1);
    expect(at(m, 150, 40)).toBe(0);
  });
  it("returns null on empty paper", () => {
    const g = grid();
    expect(floodSelect(g, 10, 10)).toBeNull();
  });
  it("bridges near-touching strokes but not far ones", () => {
    const near = grid();
    stampDab(near, 40, 40, 6, dark, 1);
    stampDab(near, 54, 40, 6, dark, 1); // ~2px edge gap
    const mn = floodSelect(near, 40, 40)!;
    expect(at(mn, 54, 40)).toBe(1); // the second stroke joined
    const far = grid();
    stampDab(far, 40, 40, 6, dark, 1);
    stampDab(far, 120, 40, 6, dark, 1); // far apart
    const mf = floodSelect(far, 40, 40)!;
    expect(at(mf, 120, 40)).toBe(0);
  });
  it("keeps different colours separate", () => {
    const g = grid();
    stampDab(g, 40, 40, 8, dark, 1);
    stampDab(g, 52, 40, 8, { r: 200, g: 20, b: 20, a: 1 }, 1); // touching, red
    const m = floodSelect(g, 40, 40)!;
    expect(at(m, 60, 40)).toBe(0); // red centre not selected from the dark seed
  });
});

describe("grow / shrink", () => {
  it("grow dilates, shrink erodes, over-shrink is null", () => {
    const g = grid();
    stampDab(g, 40, 40, 8, dark, 1);
    const m = floodSelect(g, 40, 40)!;
    const grown = growMask(m, 3)!;
    expect(count(grown)).toBeGreaterThan(count(m));
    // grow keeps the ink's page position (§6.38 scratch-offset bug)
    expect(at(grown, 40, 40)).toBe(1);
    expect(grown.ox).toBeLessThanOrEqual(m.ox);
    expect(grown.ox).toBeGreaterThanOrEqual(m.ox - 3);
    expect(grown.w).toBe(m.w + 6);
    const shrunk = shrinkMask(m, 2)!;
    expect(count(shrunk)).toBeLessThan(count(m));
    // shrink stays inside the original bounds
    expect(shrunk.ox).toBeGreaterThanOrEqual(m.ox);
    expect(shrunk.ox + shrunk.w).toBeLessThanOrEqual(m.ox + m.w);
    expect(at(shrunk, 40, 40)).toBe(1);
    // a 1px mark erodes away entirely
    const thin = grid();
    thin.setPixel(50, 50, 30, 30, 30, 255);
    const mt = floodSelect(thin, 50, 50)!;
    expect(shrinkMask(mt, 2)).toBeNull();
  });
});

describe("mask pixel ops", () => {
  // asymmetric mark: horizontal run (20..30, y=50) + tail UP from its right
  // end (x=30, y=40..50) — flip/rotate results are unambiguous
  const lShape = () => {
    const g = grid();
    for (let x = 20; x <= 30; x++) g.setPixel(x, 50, 0, 0, 0, 255);
    for (let y = 40; y <= 50; y++) g.setPixel(30, y, 0, 0, 0, 255);
    return g;
  };
  it("extract + erase round-trips the masked ink", () => {
    const g = lShape();
    const m = floodSelect(g, 25, 50)!;
    const clip = extractMask(g, m);
    expect(clip.width).toBe(11);
    expect(clip.height).toBe(11);
    eraseMask(g, m);
    expect(g.getPixel(25, 50)![3]).toBe(0);
    expect(g.getPixel(30, 42)![3]).toBe(0);
  });
  it("recolor keeps alpha, invert flips RGB", () => {
    const g = lShape();
    const m = floodSelect(g, 25, 50)!;
    expect(recolorMask(g, m, { r: 255, g: 0, b: 0 })).toBeGreaterThan(0);
    expect(g.getPixel(25, 50)).toEqual([255, 0, 0, 255]);
    expect(invertMask(g, m)).toBeGreaterThan(0);
    expect(g.getPixel(25, 50)).toEqual([0, 255, 255, 255]);
  });
  it("flip-h mirrors the object in place", () => {
    const g = lShape();
    const m = floodSelect(g, 25, 50)!;
    const m2 = flipMask(g, m, "h")!;
    expect(g.getPixel(30, 42)![3]).toBe(0); // tail left the right end
    expect(g.getPixel(20, 42)![3]).toBe(255); // tail moved to the left end
    expect(at(m2, 20, 42)).toBe(1);
  });
  it("rotate-90 turns the run vertical and the tail horizontal", () => {
    const g = lShape();
    const m = floodSelect(g, 25, 50)!;
    expect(g.getPixel(20, 45)![3]).toBe(0); // blank before the rotate
    const m2 = rotateMask(g, m, 90)!;
    expect([m2.w, m2.h]).toEqual([m.h, m.w]);
    expect(g.getPixel(30, 42)![3]).toBe(0); // tail moved off the right end
    expect(g.getPixel(20, 45)![3]).toBe(255); // run became a vertical line
  });
  it("stretch widens the object", () => {
    const g = lShape();
    const m = floodSelect(g, 25, 50)!;
    const m2 = stretchMask(g, m, 2, 1)!;
    expect(m2.w).toBeGreaterThan(m.w);
    expect(m2.h).toBe(m.h);
  });
});

describe("BUG-04 bounded gap bridging", () => {
  it("bridges a 4px gap onto a long stroke but not onto a far dot", () => {
    const g = grid(400, 400);
    for (let y = 100; y <= 110; y++) g.setPixel(100, y, 10, 10, 10, 255); // stroke A
    for (let y = 114; y <= 320; y++) g.setPixel(100, y, 10, 10, 10, 255); // stroke B (4px gap)
    g.setPixel(200, 100, 10, 10, 10, 255);                                // unrelated C
    const m = floodSelect(g, 100, 105, { gap: 6 });
    expect(m).toBeTruthy();
    expect(at(m!, 100, 105)).toBe(1);   // A
    expect(at(m!, 100, 200)).toBe(1);   // B joined via the 4px gap
    expect(at(m!, 100, 320)).toBe(1);
    expect(at(m!, 200, 100)).toBe(0);   // C stays out (100px of empty paper)
  });
});

describe("BUG-11 growMask stays on-page", () => {
  it("clamps exact geometry at both page corners, bounds or not", () => {
    const g = grid(200, 200);
    g.setPixel(1, 1, 10, 10, 10, 255);
    const m = floodSelect(g, 1, 1, { gap: 0 });
    expect(m).toBeTruthy();
    const bounds = { w: 200, h: 200 };
    const grown = growMask(m!, 4, bounds);
    expect(grown).toBeTruthy();
    // 1px at (1,1) grown by 4: scratch 9x9 starting at -3 → clipped to 0..5
    expect(grown!.ox).toBe(0);
    expect(grown!.oy).toBe(0);
    expect(grown!.w).toBe(6);
    expect(grown!.h).toBe(6);
    // opposite corner clamps at 194..199
    g.setPixel(198, 198, 10, 10, 10, 255);
    const m2 = floodSelect(g, 198, 198, { gap: 0 });
    const grown2 = growMask(m2!, 4, bounds);
    expect(grown2!.ox).toBe(194);
    expect(grown2!.oy).toBe(194);
    expect(grown2!.w).toBe(6);
    expect(grown2!.h).toBe(6);
    // without bounds the origin is still never negative
    const grown3 = growMask(m!, 4);
    expect(grown3!.ox).toBeGreaterThanOrEqual(0);
    expect(grown3!.oy).toBeGreaterThanOrEqual(0);
    for (const e of grown!.edge) {
      expect(e >>> 16).toBeLessThan(100);
      expect(e & 0xffff).toBeLessThan(100);
    }
  });
});
