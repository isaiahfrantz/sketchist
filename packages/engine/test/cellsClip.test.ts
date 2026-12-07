import { describe, expect, it } from "vitest";
import {
  TileGrid, stampDab, getCoreTool, pageDocId, cellDocId,
  shapeBounds, makeCell, rasterizeShapeToBuffer, polygonFlatPoints,
  canvasToPage, pageToCanvas, pointInPolygon, shapePolygon,
  TemplateStore, MemoryStore, readJson, writeJson,
  type Cell,
} from "@gutterpen/engine";

/**
 * M2 integration: clip the PAGE paint layer to cells and composite into a
 * cell's own view (the "everything drawn on a page can be clipped to cells"
 * requirement, DESIGN §3.1). The app compositor calls exactly these functions.
 */
const rect = (x0: number, y0: number, x1: number, y1: number): Cell =>
  makeCell("c1", { kind: "rect", points: [{ x: x0, y: y0 }, { x: x1, y: y1 }] });

describe("cell clipping of page paint", () => {
  it("page pixels inside the cell pass through; outside are cleared", () => {
    const grid = new TileGrid({ width: 200, height: 200 }, 64);
    const pen = getCoreTool("core.pen");
    // two solid dabs: one inside the cell, one outside
    stampDab(grid, 50, 50, 8, { r: 0, g: 0, b: 0, a: 1 }, 1);
    stampDab(grid, 150, 150, 8, { r: 0, g: 0, b: 0, a: 1 }, 1);

    const cell = rect(20, 20, 90, 90);
    const out = new Uint8ClampedArray(200 * 200 * 4);
    grid.copyTilesInto(out, 200);
    // full-page clip region: the clipping rule is global, not per-cell-bbox
    clipRectToCells(out, 200, 200, { x: 0, y: 0, w: 200, h: 200 }, [cell]);

    const alphaAt = (x: number, y: number) => out[(y * 200 + x) * 4 + 3];
    expect(alphaAt(50, 50)).toBeGreaterThan(200);   // inside survives
    expect(alphaAt(150, 150)).toBe(0);              // outside clipped away
  });

  it("clipOverlying:false cells do not clip", () => {
    const grid = new TileGrid({ width: 200, height: 200 }, 64);
    stampDab(grid, 150, 150, 8, { r: 0, g: 0, b: 0, a: 1 }, 1);
    const cell = rect(20, 20, 90, 90);
    cell.clipOverlying = false;

    const out = new Uint8ClampedArray(200 * 200 * 4);
    grid.copyTilesInto(out, 200);
    clipRectToCells(out, 200, 200, { x: 0, y: 0, w: 200, h: 200 }, [cell]);
    expect(out[(150 * 200 + 150) * 4 + 3]).toBeGreaterThan(200);
  });

  it("union of two overlapping cells keeps both interiors", () => {
    const grid = new TileGrid({ width: 200, height: 200 }, 64);
    stampDab(grid, 50, 50, 6, { r: 0, g: 0, b: 0, a: 1 }, 1);
    stampDab(grid, 150, 150, 6, { r: 0, g: 0, b: 0, a: 1 }, 1);
    stampDab(grid, 100, 100, 6, { r: 0, g: 0, b: 0, a: 1 }, 1);

    const out = new Uint8ClampedArray(200 * 200 * 4);
    grid.copyTilesInto(out, 200);
    clipRectToCells(out, 200, 200, { x: 0, y: 0, w: 200, h: 200 }, [rect(30, 30, 70, 70), rect(130, 130, 170, 170)]);

    const alphaAt = (x: number, y: number) => out[(y * 200 + x) * 4 + 3];
    expect(alphaAt(50, 50)).toBeGreaterThan(200);
    expect(alphaAt(150, 150)).toBeGreaterThan(200);
    expect(alphaAt(100, 100)).toBe(0); // between the cells -> clipped
  });

  it("ellipse cell clips corners that its rect bbox would keep", () => {
    const ellipse: Cell = makeCell("e", { kind: "ellipse", points: [{ x: 0, y: 0 }, { x: 100, y: 100 }] });
    const grid = new TileGrid({ width: 100, height: 100 }, 64);
    stampDab(grid, 95, 95, 4, { r: 0, g: 0, b: 0, a: 1 }, 1); // corner, outside ellipse
    stampDab(grid, 50, 50, 4, { r: 0, g: 0, b: 0, a: 1 }, 1); // center, inside
    const out = new Uint8ClampedArray(100 * 100 * 4);
    grid.copyTilesInto(out, 100);
    clipRectToCells(out, 100, 100, shapeBounds(ellipse.shape), [ellipse]);
    expect(out[(50 * 100 + 50) * 4 + 3]).toBeGreaterThan(200);
    expect(out[(95 * 100 + 95) * 4 + 3]).toBe(0);
  });
});

describe("cell canvas <-> page mapping (compositor direction)", () => {
  it("identity transform maps cell canvas 1:1 at origin", () => {
    const cell = rect(0, 0, 10, 10);
    const p = canvasToPage({ x: 42, y: 17 }, cell);
    expect(p.x).toBeCloseTo(42, 9);
    expect(p.y).toBeCloseTo(17, 9);
  });
  it("pan+scale transform round-trips through the compositor mapping", () => {
    const cell = rect(0, 0, 10, 10);
    cell.transform = { x: 100, y: 50, scale: 2, rotation: 0 };
    const p = canvasToPage({ x: 10, y: 10 }, cell);
    const back = pageToCanvas(p, cell);
    expect(back.x).toBeCloseTo(10, 6);
    expect(back.y).toBeCloseTo(10, 6);
  });
});

describe("rasterizeShapeToBuffer (clip-mask generator)", () => {
  it("fills interior opaque, outside zero, for a rect", () => {
    const buf = new Uint8ClampedArray(60 * 40 * 4);
    rasterizeShapeToBuffer(
      { kind: "rect", points: [{ x: 10, y: 10 }, { x: 50, y: 30 }] }, buf, 60, 40, undefined, 0.5);
    const a = (x: number, y: number) => buf[(y * 60 + x) * 4 + 3];
    expect(a(30, 20)).toBe(255);
    expect(a(5, 20)).toBe(0);
    expect(a(30, 35)).toBe(0);
  });
  it("ellipse mask keeps center, clears corners", () => {
    const buf = new Uint8ClampedArray(100 * 100 * 4);
    rasterizeShapeToBuffer({ kind: "ellipse", points: [{ x: 0, y: 0 }, { x: 100, y: 100 }] }, buf, 100, 100, undefined, 0.5);
    expect(buf[(50 * 100 + 50) * 4 + 3]).toBe(255);
    expect(buf[(5 * 100 + 5) * 4 + 3]).toBe(0);
  });
  it("flat points are [x,y] pairs of the polygon", () => {
    const flat = polygonFlatPoints(shapePolygon({ kind: "rect", points: [{ x: 0, y: 0 }, { x: 4, y: 2 }] }));
    expect(flat).toEqual([0, 0, 4, 0, 4, 2, 0, 2]);
  });
});

describe("library helpers", () => {
  it("readJson/writeJson round-trip; missing file is null", async () => {
    const s = new MemoryStore();
    expect(await readJson(s, "a/b.json")).toBeNull();
    await writeJson(s, "a/b.json", { hi: 1 });
    expect(await readJson<{ hi: number }>(s, "a/b.json")).toEqual({ hi: 1 });
  });
  it("TemplateStore save/list/remove maintains its index", async () => {
    const t = new TemplateStore(new MemoryStore());
    expect(await t.list()).toEqual([]);
    await t.save({ id: "t1", name: "My layout", width: 100, height: 200, cells: [], createdAt: "now" });
    expect((await t.list()).map((x) => x.name)).toEqual(["My layout"]);
    await t.save({ id: "t1", name: "Renamed", width: 100, height: 200, cells: [], createdAt: "now" });
    expect(await t.list()).toHaveLength(1);
    expect((await t.list())[0].name).toBe("Renamed");
    await t.remove("t1");
    expect(await t.list()).toEqual([]);
  });
  it("doc ids namespace pages and cell canvases distinctly", () => {
    expect(pageDocId("b", "p")).toBe("b--p");
    expect(cellDocId("b", "p", "c")).toBe("b--p--c");
    expect(cellDocId("b", "p", "c")).not.toBe(pageDocId("b", "p"));
  });
});

// ---- reference implementation of the clip rule (the app compositor draws the
// same rule with ctx.clip() — apps/web/src/lib/compositor.ts; this pixel loop is
// the golden behavior both must match) ----

function clipRectToCells(
  rgba: Uint8ClampedArray, w: number, h: number,
  rect: { x: number; y: number; w: number; h: number },
  cells: Cell[],
): void {
  const polys = cells.filter((c) => c.clipOverlying).map((c) => shapePolygon(c.shape));
  if (!polys.length) return;
  const x0 = Math.max(0, Math.floor(rect.x)), y0 = Math.max(0, Math.floor(rect.y));
  const x1 = Math.min(w, Math.ceil(rect.x + rect.w)), y1 = Math.min(h, Math.ceil(rect.y + rect.h));
  for (let y = y0; y < y1; y++) {
    for (let x = x0; x < x1; x++) {
      let inside = false;
      for (const poly of polys) {
        if (pointInPolygon({ x: x + 0.5, y: y + 0.5 }, poly)) { inside = true; break; }
      }
      if (!inside) rgba[(y * w + x) * 4 + 3] = 0;
    }
  }
}
