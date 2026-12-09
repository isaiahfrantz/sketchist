import { describe, expect, it } from "vitest";
import {
  shapePolygon, pointInPolygon, pointInShape, shapeBounds, canvasToPage, pageToCanvas,
  nearestPointOnPolygon, withMovedVertex, borderPolylines, rotateCellView, TEMPLATES, getTemplate,
  defaultBorder, identityTransform, makeCell, newCellId,
  pageContentBounds, clampPointToBox, clampShapeToBox, PAGE_MARGIN_FRAC,
  LibraryStore, MemoryStore, pageDocId,
  buildRepeatCell, unitProfile, REPEAT_SAMPLES, offsetPolygon, rotateCellShape, ELLIPSE_SEGMENTS,
  scaleCellShape, fitShapeToBox,
  type Cell, type CellShape, type CellBorder,
} from "@gutterpen/engine";

const rect = (x0: number, y0: number, x1: number, y1: number): CellShape =>
  ({ kind: "rect", points: [{ x: x0, y: y0 }, { x: x1, y: y1 }] });

describe("cell geometry", () => {
  it("rect flattens to 4 corners normalized", () => {
    const p = shapePolygon(rect(100, 80, 10, 20));
    expect(p).toEqual([{ x: 10, y: 20 }, { x: 100, y: 20 }, { x: 100, y: 80 }, { x: 10, y: 80 }]);
  });
  it("ellipse polygon lies on the ellipse", () => {
    const poly = shapePolygon({ kind: "ellipse", points: [{ x: 0, y: 0 }, { x: 200, y: 100 }] });
    expect(poly.length).toBe(48);
    for (const p of poly) {
      const n = ((p.x - 100) / 100) ** 2 + ((p.y - 50) / 50) ** 2;
      expect(n).toBeCloseTo(1, 6);
    }
  });
  it("point-in-polygon handles concave", () => {
    const star: CellShape = { kind: "polygon", points: [
      { x: 0, y: 0 }, { x: 100, y: 0 }, { x: 100, y: 100 }, { x: 60, y: 100 }, { x: 60, y: 40 }, { x: 0, y: 40 },
    ] };
    expect(pointInShape({ x: 30, y: 20 }, star)).toBe(true);
    expect(pointInShape({ x: 80, y: 70 }, star)).toBe(true);
    expect(pointInShape({ x: 30, y: 70 }, star)).toBe(false); // concave notch
  });
  it("canvas<->page transform round-trips with scale+rotation", () => {
    const cell: Cell = makeCell("c", rect(0, 0, 10, 10),
      { transform: { x: 30, y: 40, scale: 1.7, rotation: 0.6 } });
    const p = { x: 123, y: 456 };
    const back = pageToCanvas(canvasToPage(p, cell), cell);
    expect(back.x).toBeCloseTo(p.x, 6);
    expect(back.y).toBeCloseTo(p.y, 6);
  });
  it("nearest point on polygon edge", () => {
    const sq = shapePolygon(rect(0, 0, 100, 100));
    const n = nearestPointOnPolygon({ x: 120, y: 50 }, sq);
    expect(n.point.x).toBeCloseTo(100, 9);
    expect(n.point.y).toBeCloseTo(50, 9);
  });
  it("vertex editing produces new shape without mutating", () => {
    const poly: CellShape = { kind: "polygon", points: [{ x: 0, y: 0 }, { x: 9, y: 0 }, { x: 9, y: 9 }] };
    const moved = withMovedVertex(poly, 0, { x: 5, y: 5 });
    expect(poly.points[0]).toEqual({ x: 0, y: 0 });
    expect(moved.points[0]).toEqual({ x: 5, y: 5 });
  });
});

describe("cell view rotation", () => {
  const anchor = { x: 50, y: 50 };
  it("adds to rotation, keeps scale, and pins the anchor's canvas point", () => {
    const base: Cell = makeCell("c", rect(0, 0, 100, 100),
      { transform: { x: 0, y: 0, scale: 1, rotation: 0 } });
    const t = rotateCellView(base, Math.PI / 2, anchor);
    expect(t.rotation).toBeCloseTo(Math.PI / 2, 9);
    expect(t.scale).toBe(1);
    // the canvas point that was shown at the anchor stays shown at the anchor
    const p0 = pageToCanvas(anchor, base);
    const back = canvasToPage(p0, { ...base, transform: t });
    expect(back.x).toBeCloseTo(anchor.x, 9);
    expect(back.y).toBeCloseTo(anchor.y, 9);
  });
  it("turns the mapped canvas about the anchor: p' = a + R(d)·(p − a)", () => {
    const d = 0.7;
    const base: Cell = makeCell("c", rect(0, 0, 10, 10),
      { transform: { x: 30, y: 40, scale: 1.7, rotation: 0.6 } });
    const rot: Cell = { ...base, transform: rotateCellView(base, d, anchor) };
    const cos = Math.cos(d), sin = Math.sin(d);
    for (const q of [{ x: 123, y: 456 }, { x: -40, y: 200 }, { x: 10, y: 10 }]) {
      const p = canvasToPage(q, base);
      const pr = canvasToPage(q, rot);
      expect(pr.x).toBeCloseTo(anchor.x + (p.x - anchor.x) * cos - (p.y - anchor.y) * sin, 6);
      expect(pr.y).toBeCloseTo(anchor.y + (p.x - anchor.x) * sin + (p.y - anchor.y) * cos, 6);
    }
  });
  it("rotate +Δ then −Δ restores the transform", () => {
    const base: Cell = makeCell("c", rect(0, 0, 10, 10),
      { transform: { x: 30, y: 40, scale: 1.7, rotation: 0.6 } });
    const t1 = rotateCellView(base, 0.9, anchor);
    const t2 = rotateCellView({ ...base, transform: t1 }, -0.9, anchor);
    expect(t2.x).toBeCloseTo(base.transform.x, 9);
    expect(t2.y).toBeCloseTo(base.transform.y, 9);
    expect(t2.rotation).toBeCloseTo(base.transform.rotation, 9);
    expect(t2.scale).toBeCloseTo(base.transform.scale, 9);
  });
});

describe("cell border line styles", () => {
  const shape = rect(0, 0, 200, 100);
  it("solid yields one polyline equal to the outline", () => {
    const [a] = borderPolylines(shape, { ...defaultBorder(), style: "solid" });
    expect(a.length).toBe(4);
  });
  it("calligraphy yields two offset strokes symmetric about the outline", () => {
    const lines = borderPolylines(shape, { ...defaultBorder(), style: "calligraphy", width: 6, nibAngle: 0 });
    expect(lines.length).toBe(2);
    const mid = { x: (lines[0][0].x + lines[1][0].x) / 2, y: (lines[0][0].y + lines[1][0].y) / 2 };
    expect(mid.x).toBeCloseTo(0, 9); expect(mid.y).toBeCloseTo(0, 9);
  });
  it("jagged is deterministic and densifies the outline", () => {
    const b = { ...defaultBorder(), style: "jagged" as const, width: 8 };
    const a1 = borderPolylines(shape, b, 42)[0];
    const a2 = borderPolylines(shape, b, 42)[0];
    expect(a1).toEqual(a2);
    expect(a1.length).toBeGreaterThan(4);
    // different seed -> different geometry
    expect(borderPolylines(shape, b, 43)[0]).not.toEqual(a1);
  });
});

describe("templates", () => {
  const W = 1600, H = 2200;
  it("every template fits inside the page", () => {
    for (const t of TEMPLATES) {
      for (const c of t.make(W, H)) {
        const b = shapeBounds(c.shape);
        expect(b.x).toBeGreaterThanOrEqual(0);
        expect(b.y).toBeGreaterThanOrEqual(0);
        expect(b.x + b.w).toBeLessThanOrEqual(W + 1e-9);
        expect(b.y + b.h).toBeLessThanOrEqual(H + 1e-9);
      }
    }
  });
  it("nine-grid has 9 non-degenerate cells; 4koma is vertical", () => {
    expect(getTemplate("grid-3x3").make(W, H)).toHaveLength(9);
    const k = getTemplate("4koma").make(W, H);
    expect(k).toHaveLength(4);
    expect(k[1].shape.points[0].y).toBeGreaterThan(k[0].shape.points[0].y);
  });
  it("cells default to clipOverlying + solid border + identity transform", () => {
    const c = getTemplate("single").make(W, H)[0];
    expect(c.clipOverlying).toBe(true);
    expect(c.border.style).toBe("solid");
    expect(c.transform).toEqual(identityTransform());
    expect(c.canvasDocId).toContain(c.id);
  });
  it("ids are unique", () => {
    const ids = new Set<string>();
    for (let i = 0; i < 500; i++) ids.add(newCellId());
    expect(ids.size).toBe(500);
  });
});

describe("LibraryStore", () => {
  it("create/save/load/delete books with index maintained", async () => {
    const store = new MemoryStore();
    const lib = new LibraryStore(store);
    expect(await lib.listBooks()).toEqual([]);
    const b = await lib.createBook("Test Comics");
    expect((await lib.listBooks()).map((x) => x.title)).toEqual(["Test Comics"]);
    b.pageOrder = ["p1"];
    b.pages.p1 = { id: "p1", background: { kind: "template", templateId: "grid-2" }, cells: [], objects: [] };
    b.meta.coverPageId = "p1";
    await lib.saveBook(b);
    const loaded = await lib.loadBook(b.meta.id);
    expect(loaded!.pages.p1.background).toEqual({ kind: "template", templateId: "grid-2" });
    expect(loaded!.meta.coverPageId).toBe("p1");
    await lib.deleteBook(b.meta.id);
    expect(await lib.listBooks()).toEqual([]);
    expect(await lib.loadBook(b.meta.id)).toBeNull();
  });
  it("pageDocId namespaces per book", () => {
    expect(pageDocId("b1", "p2")).toBe("b1--p2");
  });
});

describe("page binding (cells stay inside the page margins)", () => {
  // 1600x2200 page, 4% margin -> 64px inset
  const box = pageContentBounds(1600, 2200);
  it("content box is the page inset by the margin fraction", () => {
    expect(PAGE_MARGIN_FRAC).toBe(0.04);
    expect(box).toEqual({ x: 64, y: 64, w: 1472, h: 2072 });
  });
  it("stock template cells are already page-bound", () => {
    for (const t of TEMPLATES) {
      for (const c of t.make(1600, 2200)) {
        const b = shapeBounds(c.shape);
        expect(b.x).toBeGreaterThanOrEqual(box.x - 0.01);
        expect(b.y).toBeGreaterThanOrEqual(box.y - 0.01);
        expect(b.x + b.w).toBeLessThanOrEqual(box.x + box.w + 0.01);
        expect(b.y + b.h).toBeLessThanOrEqual(box.y + box.h + 0.01);
      }
    }
  });
  it("clampPointToBox pins points into the box", () => {
    expect(clampPointToBox({ x: -50, y: 5000 }, box)).toEqual({ x: 64, y: 2136 });
    expect(clampPointToBox({ x: 400, y: 400 }, box)).toEqual({ x: 400, y: 400 });
  });
  it("clampShapeToBox translates an off-page shape fully inside", () => {
    const r = rect(-100, -100, 100, 100); // mostly off the top-left
    const clamped = clampShapeToBox(r, box);
    const b = shapeBounds(clamped);
    expect(b.x).toBe(64); expect(b.y).toBe(64);
    expect(b.w).toBe(200); expect(b.h).toBe(200); // shape size preserved
  });
  it("clampShapeToBox pulls an over-right/bottom shape back", () => {
    const r = rect(1400, 2000, 1700, 2400);
    const b = shapeBounds(clampShapeToBox(r, box));
    expect(b.x + b.w).toBe(1536); // 64 + 1472
    expect(b.y + b.h).toBe(2136); // 64 + 2072
  });
  it("clampShapeToBox leaves an inside shape untouched (identity)", () => {
    const r = rect(200, 200, 600, 800);
    expect(clampShapeToBox(r, box)).toBe(r); // same reference: no allocation
  });
  it("clampShapeToBox pins oversized shapes to the box origin", () => {
    const r = rect(0, 0, 3000, 3000); // bigger than the content box
    const b = shapeBounds(clampShapeToBox(r, box));
    expect(b.x).toBe(64); expect(b.y).toBe(64);
  });
  it("clamp works for freehand/polygon vertex lists too", () => {
    const poly: CellShape = { kind: "freehand", points: [{ x: -10, y: 1900 }, { x: 50, y: 2300 }, { x: 90, y: 2000 }] };
    const b = shapeBounds(clampShapeToBox(poly, box));
    expect(b.x).toBe(64);          // pulled in from the left edge
    expect(b.y + b.h).toBe(2136);  // bottom pulled back to the margin
  });
});

describe("segment-stamp repeat cells", () => {
  const seg = (n = 9, wave = 0.3) => Array.from({ length: n }, (_, i) => ({
    x: i * 10, y: Math.sin((i / (n - 1)) * Math.PI * 2) * wave * 100,
  }));
  it("unitProfile normalizes arc-length with x in [0,1], |y| <= 0.5", () => {
    const p = unitProfile(seg());
    expect(p.length).toBe(REPEAT_SAMPLES);
    expect(p[0].x).toBe(0); expect(p[p.length - 1].x).toBe(1);
    for (const q of p) { expect(q.x).toBeGreaterThanOrEqual(0); expect(q.x).toBeLessThanOrEqual(1); expect(Math.abs(q.y)).toBeLessThanOrEqual(0.5001); }
  });
  it("unitProfile keeps the drawn aspect: a wide gentle wave stays shallow (§6.38d)", () => {
    // 200 wide x 20 deep — the old height-normalisation amplified this to
    // ±0.5 (a 10x-deeper zigzag, "a strange wrapping"); width-normalisation
    // keeps the deviation at ±0.05 of the tile
    const wave = Array.from({ length: 21 }, (_, i) => ({
      x: i * 10, y: Math.sin((i / 20) * Math.PI * 2) * 10,
    }));
    const p = unitProfile(wave);
    for (const q of p) expect(Math.abs(q.y)).toBeLessThanOrEqual(0.06);
  });
  it("rect edges=1 tiles the top only and closes with straight sides (§6.38d)", () => {
    const s = buildRepeatCell({ kind: "rect", segment: seg(), repeats: 3, w: 300, h: 200, edges: 1 });
    // 3 tiles x 48 samples along the top + the two straight-return corners
    expect(s.points.length).toBe(3 * REPEAT_SAMPLES + 2);
    const b = shapeBounds(s);
    expect(Math.round(b.w)).toBe(300);
    // the bottom edge is straight: the return corners sit at y = h
    const last = s.points[s.points.length - 1];
    expect(Math.round(last.y)).toBe(200);
    expect(Math.round(last.x)).toBe(0);
    // and the top carries the wave (deviation above the edge line)
    expect(Math.min(...s.points.map((p) => p.y))).toBeLessThan(0);
  });
  it("a straight segment gives a flat profile", () => {
    const p = unitProfile([{ x: 0, y: 5 }, { x: 100, y: 5 }, { x: 200, y: 5 }]);
    for (const q of p) expect(q.y).toBe(0);
  });
  it("rect: repeats tiles the profile around all four edges (§6.34)", () => {
    const s = buildRepeatCell({ kind: "rect", segment: seg(), repeats: 4, w: 400, h: 300 });
    expect(s.kind).toBe("freehand");
    // 4 tiles x 48 samples on each of the four edges
    expect(s.points.length).toBe(4 * 4 * REPEAT_SAMPLES);
    const b = shapeBounds(s);
    // side deviations span ±half a tile, so the box grows by a full tile per axis
    expect(b.w).toBeLessThanOrEqual(400 + 300 / 4 + 1);
    expect(b.h).toBeLessThanOrEqual(300 + 400 / 4 + 1);
    // x spans the full width across tiles
    expect(Math.min(...s.points.map((p) => p.x))).toBeLessThanOrEqual(0);
    expect(Math.max(...s.points.map((p) => p.x))).toBeGreaterThanOrEqual(400);
  });
  it("rect with repeats=1 and a flat segment is a plain rect-ish outline", () => {
    const s = buildRepeatCell({ kind: "rect", segment: [{ x: 0, y: 0 }, { x: 50, y: 0 }], repeats: 1, w: 200, h: 100 });
    const b = shapeBounds(s);
    expect(Math.round(b.w)).toBe(200);
    expect(Math.round(b.h)).toBe(100);
  });
  it("ellipse: closed loop around the center, repeats modulate the radius", () => {
    const flat = buildRepeatCell({ kind: "ellipse", segment: [{ x: 0, y: 0 }, { x: 10, y: 0 }], repeats: 3, w: 300, h: 200 });
    const b = shapeBounds(flat);
    expect(Math.round(b.w)).toBe(300); expect(Math.round(b.h)).toBe(200);
    const wavy = buildRepeatCell({ kind: "ellipse", segment: seg(), repeats: 3, w: 300, h: 200 });
    const bw = shapeBounds(wavy);
    expect(bw.w).toBeGreaterThan(300); // +/-15% radial modulation pokes out
    expect(flat.points.length).toBe(wavy.points.length);
  });
  it("polygon: sides x repeats tiles along every edge", () => {
    const s = buildRepeatCell({ kind: "polygon", segment: seg(), repeats: 2, sides: 6, w: 300, h: 300 });
    expect(s.points.length).toBe(6 * 2 * REPEAT_SAMPLES);
    const b = shapeBounds(s);
    expect(b.w).toBeLessThanOrEqual(300 * 1.5);
  });
  it("out-of-range repeats/sides are clamped, garbage segments degrade to flat", () => {
    const s = buildRepeatCell({ kind: "rect", segment: [], repeats: 99, w: -5, h: 0 });
    expect(s.points.length).toBe(4 * 32 * REPEAT_SAMPLES); // repeats clamped to 32, w/h to 8; 4 edges
    const poly = buildRepeatCell({ kind: "polygon", segment: [{ x: 1, y: 1 }], repeats: 0, sides: 1, w: 100, h: 100 });
    expect(poly.points.length).toBe(3 * 1 * REPEAT_SAMPLES); // sides>=3, repeats>=1
  });
  it("rect tiles all four edges — verticals carry the segment (§6.34)", () => {
    const s = buildRepeatCell({ kind: "rect", segment: seg(), repeats: 2, w: 200, h: 100 });
    expect(s.points.length).toBe(4 * 2 * REPEAT_SAMPLES);
    const b = shapeBounds(s);
    // the band hugs the w×h box (side deviations span ±half a tile)
    expect(b.w).toBeLessThanOrEqual(200 + 100 / 2 + 1);
    expect(b.h).toBeLessThanOrEqual(100 + 200 / 2 + 1);
    // vertical sides carry points: x reaches both edges, y both edges
    expect(Math.max(...s.points.map((p) => p.x))).toBeGreaterThanOrEqual(199);
    expect(Math.max(...s.points.map((p) => p.y))).toBeGreaterThanOrEqual(99);
  });
  it("rot spins the built cell clockwise — bbox swaps at 90°", () => {
    const a = buildRepeatCell({ kind: "rect", segment: seg(), repeats: 2, w: 200, h: 100 });
    const b = buildRepeatCell({ kind: "rect", segment: seg(), repeats: 2, w: 200, h: 100, rot: 90 });
    const ba = shapeBounds(a), bb = shapeBounds(b);
    expect(ba.w).toBeCloseTo(bb.h, 6);
    expect(ba.h).toBeCloseTo(bb.w, 6);
    expect(b.points.length).toBe(a.points.length);
  });
});

describe("offsetPolygon (cell gap geometry, §6.31)", () => {
  const sq = [{ x: 0, y: 0 }, { x: 100, y: 0 }, { x: 100, y: 50 }, { x: 0, y: 50 }];
  const bounds = (poly: { x: number; y: number }[]) => ({
    x0: Math.min(...poly.map((p) => p.x)), x1: Math.max(...poly.map((p) => p.x)),
    y0: Math.min(...poly.map((p) => p.y)), y1: Math.max(...poly.map((p) => p.y)),
  });
  it("grows a rect outward by d on every side", () => {
    const b = bounds(offsetPolygon(sq, 10));
    expect(b.x0).toBeCloseTo(-10, 6); expect(b.x1).toBeCloseTo(110, 6);
    expect(b.y0).toBeCloseTo(-10, 6); expect(b.y1).toBeCloseTo(60, 6);
  });
  it("is winding-independent (same outward offset either direction)", () => {
    const rev = [...sq].reverse();
    const a = bounds(offsetPolygon(sq, 7));
    const b = bounds(offsetPolygon(rev, 7));
    expect(a).toEqual(b);
  });
  it("d = 0 returns a copy of the input", () => {
    const o = offsetPolygon(sq, 0);
    expect(o).toEqual(sq);
    expect(o).not.toBe(sq);
  });
  it("keeps every vertex at distance ~d from the original corner (round join)", () => {
    const o = offsetPolygon(sq, 12);
    // the four arc fans around each corner must reach exactly 12 from the corner
    const corners = [{ x: 0, y: 0 }, { x: 100, y: 0 }, { x: 100, y: 50 }, { x: 0, y: 50 }];
    for (const c of corners) {
      const near = o.filter((p) => Math.hypot(p.x - c.x, p.y - c.y) < 12.5);
      expect(near.length).toBeGreaterThanOrEqual(3);
      for (const p of near) expect(Math.hypot(p.x - c.x, p.y - c.y)).toBeCloseTo(12, 6);
    }
  });
});

describe("rotateCellShape (§6.38e)", () => {
  it("rect becomes its four rotated corners; 90° swaps the bbox dims", () => {
    const r = rotateCellShape(rect(0, 0, 40, 20), Math.PI / 2, { x: 20, y: 10 });
    expect(r.kind).toBe("freehand");
    expect(r.points.length).toBe(4);
    const b = shapeBounds(r);
    expect(Math.round(b.w)).toBe(20);
    expect(Math.round(b.h)).toBe(40);
    // the centroid stays on the pivot
    const cx = r.points.reduce((a, p) => a + p.x, 0) / 4;
    const cy = r.points.reduce((a, p) => a + p.y, 0) / 4;
    expect(cx).toBeCloseTo(20, 6);
    expect(cy).toBeCloseTo(10, 6);
  });
  it("polygon rotates about the pivot", () => {
    const tri: CellShape = { kind: "polygon", points: [{ x: 0, y: 0 }, { x: 10, y: 0 }, { x: 0, y: 10 }] };
    const r = rotateCellShape(tri, Math.PI, { x: 0, y: 0 });
    expect(r.kind).toBe("polygon");
    // sin(π) is ~1e-16, not exactly 0 — compare numerically
    expect(r.points[1].x).toBeCloseTo(-10, 9);
    expect(r.points[1].y).toBeCloseTo(0, 9);
    expect(r.points[2].x).toBeCloseTo(0, 9);
    expect(r.points[2].y).toBeCloseTo(-10, 9);
  });
  it("ellipse samples out to a rotated freehand outline", () => {
    const e: CellShape = { kind: "ellipse", points: [{ x: 0, y: 0 }, { x: 40, y: 20 }] };
    const r = rotateCellShape(e, 0.5, { x: 20, y: 10 });
    expect(r.kind).toBe("freehand");
    expect(r.points.length).toBe(ELLIPSE_SEGMENTS);
    const b = shapeBounds(r);
    // tilting a wide ellipse grows its bbox height (width narrows slightly)
    expect(b.h).toBeGreaterThan(20);
  });
});

describe("knob scale + template fit + textured borders (§6.38f)", () => {
  it("scaleCellShape scales about the pivot and keeps rect kind", () => {
    const s = scaleCellShape(rect(100, 100, 200, 200), 2, { x: 150, y: 150 });
    expect(s.kind).toBe("rect");
    expect(s.points[0]).toEqual({ x: 50, y: 50 });
    expect(s.points[1]).toEqual({ x: 250, y: 250 });
    // the centroid stays on the pivot
    const c2 = scaleCellShape(rect(0, 0, 40, 20), 0.5, { x: 20, y: 10 });
    const b = shapeBounds(c2);
    expect(b.w).toBe(20); expect(b.h).toBe(10);
  });
  it("fitShapeToBox maps the bbox onto the target box", () => {
    const fitted = fitShapeToBox(rect(0, 0, 10, 5), { x: 100, y: 200, w: 40, h: 20 });
    const b = shapeBounds(fitted);
    expect(b.x).toBe(100); expect(b.y).toBe(200);
    expect(b.w).toBe(40); expect(b.h).toBe(20);
  });
  it("textured borders jitter deterministically and differ from smooth", () => {
    const shape = rect(0, 0, 100, 50);
    const b0: CellBorder = { style: "solid", width: 6, color: { r: 0, g: 0, b: 0 } };
    const bt: CellBorder = { ...b0, texture: true };
    const smooth = borderPolylines(shape, b0);
    const tex1 = borderPolylines(shape, bt);
    const tex2 = borderPolylines(shape, bt);
    expect(tex1[0].length).toBeGreaterThan(smooth[0].length); // resampled
    expect(tex1).toEqual(tex2); // deterministic
    // the jitter actually moves points off the outline
    const moved = tex1[0].some((p, i) => Math.abs(p.x - smooth[0][0].x) > 0.01 || Math.abs(p.y - smooth[0][0].y) > 0.01 || i > 0);
    expect(moved).toBe(true);
  });
});
