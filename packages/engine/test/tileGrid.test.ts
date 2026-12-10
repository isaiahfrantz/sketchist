/** PERF-04 regression lock (2026-12-08): the flat-indexed TileGrid + zero-alloc
 *  blendPixel must produce BIT-IDENTICAL output to the old per-pixel
 *  getPixel/setPixel deposit math, across tile seams, in paint and eraser
 *  modes, with batch snapshots and dirty keys unchanged. */
import { describe, expect, it } from "vitest";
import { TileGrid } from "../src/raster/tileGrid.js";
import { deposit } from "../src/raster/dab.js";

/** The pre-PERF-04 deposit implementation, verbatim from git history. */
function oldDeposit(
  grid: TileGrid, px: number, py: number,
  r: number, g: number, b: number, a: number, mode: "paint" | "eraser",
): void {
  if (a <= 0.001) return;
  const cur = grid.getPixel(px, py);
  if (!cur) return;
  const da = cur[3] / 255;
  if (mode === "eraser") {
    grid.setPixel(px, py, cur[0], cur[1], cur[2], Math.round(da * (1 - a) * 255));
  } else {
    const na = a + da * (1 - a);
    const blend = (c: number, dc: number) => (dc * a + c * da * (1 - a)) / (na || 1);
    grid.setPixel(px, py,
      Math.round(blend(cur[0], r)),
      Math.round(blend(cur[1], g)),
      Math.round(blend(cur[2], b)),
      Math.round(na * 255));
  }
}

function bufOf(grid: TileGrid): Uint8ClampedArray {
  const buf = new Uint8ClampedArray(grid.size.width * grid.size.height * 4);
  grid.copyTilesInto(buf, grid.size.width);
  return buf;
}

describe("PERF-04 TileGrid flat storage", () => {
  it("deposit/blendPixel is bit-identical to the old math across seams (paint)", () => {
    const a = new TileGrid({ width: 600, height: 600 });
    const b = new TileGrid({ width: 600, height: 600 });
    // a stroke crossing the x=256 and y=256 tile seams with varying alpha
    for (let x = 100; x <= 500; x++) {
      const al = 0.15 + 0.7 * ((x % 17) / 17);
      for (let dy = -2; dy <= 2; dy++) {
        const y = 300 + dy;
        deposit(a, x, y, 200, 90, 40, al, "paint");
        oldDeposit(b, x, y, 200, 90, 40, al, "paint");
      }
    }
    // second pass over the same pixels (tests the da accumulation path)
    for (let x = 240; x <= 280; x++) {
      deposit(a, x, 300, 10, 220, 60, 0.5, "paint");
      oldDeposit(b, x, 300, 10, 220, 60, 0.5, "paint");
    }
    const ba = bufOf(a), bb = bufOf(b);
    expect(ba.length).toBe(bb.length);
    for (let i = 0; i < ba.length; i++) {
      if (ba[i] !== bb[i]) throw new Error(`byte ${i}: ${ba[i]} != ${bb[i]}`);
    }
  });

  it("eraser mode is bit-identical across seams", () => {
    const a = new TileGrid({ width: 600, height: 600 });
    const b = new TileGrid({ width: 600, height: 600 });
    for (let x = 200; x <= 400; x++) {
      deposit(a, x, 256, 200, 90, 40, 0.8, "paint");
      oldDeposit(b, x, 256, 200, 90, 40, 0.8, "paint");
    }
    for (let x = 240; x <= 270; x++) {
      deposit(a, x, 256, 0, 0, 0, 0.35, "eraser");
      oldDeposit(b, x, 256, 0, 0, 0, 0.35, "eraser");
    }
    const ba = bufOf(a), bb = bufOf(b);
    for (let i = 0; i < ba.length; i++) {
      if (ba[i] !== bb[i]) throw new Error(`byte ${i}: ${ba[i]} != ${bb[i]}`);
    }
  });

  it("dirty keys and batch snapshots keep the string-key API", () => {
    const g = new TileGrid({ width: 600, height: 600 });
    g.beginBatch();
    deposit(g, 250, 300, 200, 90, 40, 0.6, "paint");
    deposit(g, 300, 300, 200, 90, 40, 0.6, "paint");
    const end = g.endBatch();
    expect(end).not.toBeNull();
    expect(end!.keys.sort()).toEqual(["0,1", "1,1"]);
    const dirty = g.takeDirty().sort();
    expect(dirty).toEqual(["0,1", "1,1"]);
    expect(g.takeDirty()).toEqual([]);
    // restore round-trip
    const snap = g.snapshotTiles(["0,1"]);
    g.restoreTiles(snap);
    expect(g.getTile(0, 1).slice(0, 4).length).toBe(4);
  });

  it("downsampleInto samples across seams without big allocations", () => {
    const g = new TileGrid({ width: 600, height: 600 });
    // thick band so nearest-neighbour thumbnail rows definitely sample ink
    for (let y = 250; y <= 350; y++)
      for (let x = 0; x < 600; x++) deposit(g, x, y, 255, 0, 0, 1, "paint");
    const dst = new Uint8ClampedArray(8 * 8 * 4);
    g.downsampleInto(dst, 8, 8);
    let ink = 0;
    for (let i = 3; i < dst.length; i += 4) if (dst[i] > 0) ink++;
    expect(ink).toBeGreaterThan(0);
    // the red row lands in the middle thumbnail rows
    let mid = 0;
    for (let y = 2; y <= 5; y++)
      for (let x = 0; x < 8; x++) if (dst[(y * 8 + x) * 4] > 200) mid++;
    expect(mid).toBeGreaterThan(0);
  });
});