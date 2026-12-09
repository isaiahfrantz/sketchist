import type { Cell, CellShape, CellTransform, Pt } from "./types.js";

export const ELLIPSE_SEGMENTS = 48;

/** Flatten a shape to a closed polygon (page space). ellipse/rect are generated. */
export function shapePolygon(shape: CellShape): Pt[] {
  switch (shape.kind) {
    case "rect": {
      const [a, b] = shape.points;
      return [
        { x: Math.min(a.x, b.x), y: Math.min(a.y, b.y) },
        { x: Math.max(a.x, b.x), y: Math.min(a.y, b.y) },
        { x: Math.max(a.x, b.x), y: Math.max(a.y, b.y) },
        { x: Math.min(a.x, b.x), y: Math.max(a.y, b.y) },
      ];
    }
    case "ellipse": {
      const [a, b] = shape.points;
      const cx = (a.x + b.x) / 2, cy = (a.y + b.y) / 2;
      const rx = Math.abs(b.x - a.x) / 2, ry = Math.abs(b.y - a.y) / 2;
      const out: Pt[] = [];
      for (let i = 0; i < ELLIPSE_SEGMENTS; i++) {
        const t = (i / ELLIPSE_SEGMENTS) * Math.PI * 2;
        out.push({ x: cx + Math.cos(t) * rx, y: cy + Math.sin(t) * ry });
      }
      return out;
    }
    default:
      return shape.points.map((p) => ({ x: p.x, y: p.y }));
  }
}

/** Ray-casting point in polygon. */
export function pointInPolygon(p: Pt, poly: Pt[]): boolean {
  let inside = false;
  for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    const a = poly[i], b = poly[j];
    if (a.y > p.y !== b.y > p.y && p.x < ((b.x - a.x) * (p.y - a.y)) / (b.y - a.y) + a.x) inside = !inside;
  }
  return inside;
}

export function pointInShape(p: Pt, shape: CellShape): boolean {
  return pointInPolygon(p, shapePolygon(shape));
}

export function shapeBounds(shape: CellShape): { x: number; y: number; w: number; h: number } {
  const poly = shapePolygon(shape);
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (const p of poly) { x0 = Math.min(x0, p.x); y0 = Math.min(y0, p.y); x1 = Math.max(x1, p.x); y1 = Math.max(y1, p.y); }
  return { x: x0, y: y0, w: x1 - x0, h: y1 - y0 };
}

/**
 * Map a point from the cell canvas space into page space through the cell's
 * viewport transform (the pinch-zoom/rotate/pan that decides what the cell shows).
 */
export function canvasToPage(p: Pt, cell: Cell): Pt {
  const t = cell.transform;
  const cos = Math.cos(t.rotation), sin = Math.sin(t.rotation);
  return {
    x: (p.x - t.x) * t.scale * cos - (p.y - t.y) * t.scale * sin,
    y: (p.x - t.x) * t.scale * sin + (p.y - t.y) * t.scale * cos,
  };
}
export function pageToCanvas(p: Pt, cell: Cell): Pt {
  const t = cell.transform;
  const sx = p.x / t.scale, sy = p.y / t.scale;
  const cos = Math.cos(-t.rotation), sin = Math.sin(-t.rotation);
  return { x: sx * cos - sy * sin + t.x, y: sx * sin + sy * cos + t.y };
}

/**
 * Rotate a cell's VIEW transform by `dAngle` radians about a page-space
 * anchor: the canvas point currently shown at the anchor stays pinned there
 * (same anchoring rule as the app's pinch-zoom helper). Scale is unchanged.
 * Property: canvasToPage'(q) = anchor + R(dAngle)·(canvasToPage(q) − anchor)
 * — the whole mapped canvas turns about the anchor.
 */
export function rotateCellView(cell: Cell, dAngle: number, anchor: Pt): CellTransform {
  const t = cell.transform;
  const p0 = pageToCanvas(anchor, cell); // canvas point currently at the anchor
  const nr = t.rotation + dAngle;
  const cos = Math.cos(-nr), sin = Math.sin(-nr);
  return {
    x: p0.x - (anchor.x * cos - anchor.y * sin) / t.scale,
    y: p0.y - (anchor.x * sin + anchor.y * cos) / t.scale,
    scale: t.scale,
    rotation: nr,
  };
}

/** Closest point on a polygon edge to p (for balloon tail attachment etc.). */
export function nearestPointOnPolygon(p: Pt, poly: Pt[]): { point: Pt; dist: number; edge: number } {
  let best = { point: poly[0], dist: Infinity, edge: 0 };
  for (let i = 0; i < poly.length; i++) {
    const a = poly[i], b = poly[(i + 1) % poly.length];
    const abx = b.x - a.x, aby = b.y - a.y;
    const len2 = abx * abx + aby * aby || 1;
    let t = ((p.x - a.x) * abx + (p.y - a.y) * aby) / len2;
    t = Math.max(0, Math.min(1, t));
    const q = { x: a.x + abx * t, y: a.y + aby * t };
    const d = Math.hypot(p.x - q.x, p.y - q.y);
    if (d < best.dist) best = { point: q, dist: d, edge: i };
  }
  return best;
}

/** Move vertex i of a polygon/freehand shape (cell designer point editing). */
export function withMovedVertex(shape: CellShape, i: number, to: Pt): CellShape {
  const points = shape.points.map((p, k) => (k === i ? to : p));
  return { ...shape, points };
}

/** Drag-edit helper for rect/ellipse stored as [cornerA, cornerB]. */
export function withResizedBox(shape: CellShape, a: Pt, b: Pt): CellShape {
  return { ...shape, points: [a, b] };
}

// ---------- polygon offset (cell gap / intersection clipping, §6.31) ----------

function signedArea(poly: Pt[]): number {
  let a = 0;
  for (let i = 0, n = poly.length; i < n; i++) {
    const p = poly[i], q = poly[(i + 1) % n];
    a += p.x * q.y - q.x * p.y;
  }
  return a / 2;
}

/** Outward unit normal of the edge with direction `e`, flipped for winding. */
function outwardNormal(e: Pt, sgn: number): Pt {
  const len = Math.hypot(e.x, e.y) || 1;
  return { x: (e.y / len) * sgn, y: (-e.x / len) * sgn };
}

/**
 * Round-join outward offset of a simple polygon by `d` (page units): every edge
 * moves out by d and consecutive offsets are joined by a short arc about the
 * vertex (radius d), so convex corners stay rounded and rect/ellipse polygons
 * offset cleanly. Winding-independent (outward for both directions). Deep
 * reflex notches can still self-intersect at large d — acceptable for the
 * cell-gap use (clips and strokes degrade gracefully there).
 */
export function offsetPolygon(poly: Pt[], d: number): Pt[] {
  const n = poly.length;
  if (n < 3 || d === 0) return poly.map((p) => ({ x: p.x, y: p.y }));
  const sgn = signedArea(poly) >= 0 ? 1 : -1;
  const out: Pt[] = [];
  for (let i = 0; i < n; i++) {
    const p0 = poly[(i - 1 + n) % n], p1 = poly[i], p2 = poly[(i + 1) % n];
    const n1 = outwardNormal({ x: p1.x - p0.x, y: p1.y - p0.y }, sgn);
    const n2 = outwardNormal({ x: p2.x - p1.x, y: p2.y - p1.y }, sgn);
    const a1 = Math.atan2(n1.y, n1.x);
    const a2 = Math.atan2(n2.y, n2.x);
    let da = a2 - a1;
    while (da > Math.PI) da -= 2 * Math.PI;
    while (da < -Math.PI) da += 2 * Math.PI;
    // round join: sweep the short way from n1 to n2 about the vertex
    const steps = Math.max(2, Math.ceil(Math.abs(da) / (Math.PI / 8)));
    for (let s = 0; s <= steps; s++) {
      const a = a1 + (da * s) / steps;
      out.push({ x: p1.x + Math.cos(a) * d, y: p1.y + Math.sin(a) * d });
    }
  }
  return out;
}

// ---------- page binding (cells stay inside the page margins) ----------

/** Content margin as a fraction of min(pageW, pageH). 4% (64px on the stock
    1600×2200 page) — the tightest margin any stock template uses, so every
    template cell is page-bound out of the box. */
export const PAGE_MARGIN_FRAC = 0.04;

export interface Box { x: number; y: number; w: number; h: number }

/** The area cells may occupy: the page inset by PAGE_MARGIN_FRAC on each side. */
export function pageContentBounds(pageW: number, pageH: number, marginFrac = PAGE_MARGIN_FRAC): Box {
  const m = Math.round(marginFrac * Math.min(pageW, pageH));
  return { x: m, y: m, w: pageW - 2 * m, h: pageH - 2 * m };
}

/**
 * Clamp a point into a box (vertex drags, resize handles, freehand points).
 */
export function clampPointToBox(p: Pt, box: Box): Pt {
  return {
    x: Math.min(Math.max(p.x, box.x), box.x + box.w),
    y: Math.min(Math.max(p.y, box.y), box.y + box.h),
  };
}

/**
 * Keep a cell shape page-bound: translate it so its bounding box lies fully
 * inside `box`. A shape larger than the box is pinned to the box origin
 * (it overflows on the far sides — nothing to translate into). Cells are
 * never draggable off the page (user request 2026-12-08; DESIGN §3.1).
 */
export function clampShapeToBox(shape: CellShape, box: Box): CellShape {
  const b = shapeBounds(shape);
  let dx = 0, dy = 0;
  if (b.w > box.w) dx = box.x - b.x;
  else if (b.x < box.x) dx = box.x - b.x;
  else if (b.x + b.w > box.x + box.w) dx = box.x + box.w - (b.x + b.w);
  if (b.h > box.h) dy = box.y - b.y;
  else if (b.y < box.y) dy = box.y - b.y;
  else if (b.y + b.h > box.y + box.h) dy = box.y + box.h - (b.y + b.h);
  if (!dx && !dy) return shape;
  return { ...shape, points: shape.points.map((p) => ({ x: p.x + dx, y: p.y + dy })) };
}

/**
 * Fill the pixels covered by `shape` into an RGBA buffer (row-major, w*h*4).
 * Edge pixels (center within `edgeTol` px of the outline) get partial alpha so
 * clipped content and mask previews look smooth. Used to turn any cell shape
 * into a canvas clip mask / Path2D-free fill.
 */
export function rasterizeShapeToBuffer(
  shape: CellShape, rgba: Uint8ClampedArray, w: number, h: number,
  bounds?: { x: number; y: number; w: number; h: number }, edgeTol = 1.0,
): void {
  const poly = shapePolygon(shape);
  const b = bounds ?? shapeBounds(shape);
  const x0 = Math.max(0, Math.floor(b.x)), y0 = Math.max(0, Math.floor(b.y));
  const x1 = Math.min(w, Math.ceil(b.x + b.w)), y1 = Math.min(h, Math.ceil(b.y + b.h));
  for (let y = y0; y < y1; y++) {
    for (let x = x0; x < x1; x++) {
      const p = { x: x + 0.5, y: y + 0.5 };
      let a = pointInPolygon(p, poly) ? 1 : 0;
      if (a === 1 && edgeTol > 0) {
        const n = nearestPointOnPolygon(p, poly);
        if (n.dist < edgeTol) a = 0.5 + 0.5 * (n.dist / edgeTol); // near edge -> fade out
      }
      if (a > 0) rgba[(y * w + x) * 4 + 3] = Math.round(a * 255);
    }
  }
}

/** Shape outline as a flat [x0,y0,x1,y1,...] array (Path2D / batch drawing input). */
export function polygonFlatPoints(poly: Pt[]): number[] {
  const out: number[] = [];
  for (const p of poly) { out.push(p.x, p.y); }
  return out;
}

/**
 * Rotate a cell's shape about a pivot (§6.38e — the shape-rotate handle).
 * rect/ellipse are axis-aligned by definition, so they convert to freehand
 * polygons: a rect becomes its four rotated corners, an ellipse a sampled
 * rotated outline. polygon/freehand rotate their points as-is. The result
 * stays vertex-editable like any other cell.
 */
export function rotateCellShape(shape: CellShape, angle: number, cp: Pt): CellShape {
  // a pure radial knob drag arrives with d ≈ 0 — keep the shape's kind
  // (a rect scaled is still a rect; no freehand conversion needed)
  if (Math.abs(angle) < 1e-9) return shape;
  const c = Math.cos(angle), s = Math.sin(angle);
  const rot = (p: Pt): Pt => {
    const dx = p.x - cp.x, dy = p.y - cp.y;
    return { x: cp.x + dx * c - dy * s, y: cp.y + dx * s + dy * c };
  };
  if (shape.kind === "rect" || shape.kind === "ellipse") {
    const b = shapeBounds(shape);
    const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
    if (shape.kind === "rect") {
      const corners: Pt[] = [
        { x: b.x, y: b.y }, { x: b.x + b.w, y: b.y },
        { x: b.x + b.w, y: b.y + b.h }, { x: b.x, y: b.y + b.h },
      ];
      return { kind: "freehand", points: corners.map(rot) };
    }
    const pts: Pt[] = [];
    for (let i = 0; i < ELLIPSE_SEGMENTS; i++) {
      const th = (2 * Math.PI * i) / ELLIPSE_SEGMENTS;
      pts.push(rot({ x: cx + (b.w / 2) * Math.cos(th), y: cy + (b.h / 2) * Math.sin(th) }));
    }
    return { kind: "freehand", points: pts };
  }
  return { ...shape, points: shape.points.map(rot) };
}

/**
 * Scale a cell's shape about a pivot (§6.38f — the multi-use knob's radial
 * component). A uniform scale keeps rect/ellipse axis-aligned (their bbox
 * corners scale), so the kind survives; polygon/freehand scale their points.
 */
export function scaleCellShape(shape: CellShape, f: number, cp: Pt): CellShape {
  if (!(f > 0)) return shape;
  return {
    ...shape,
    points: shape.points.map((p) => ({ x: cp.x + (p.x - cp.x) * f, y: cp.y + (p.y - cp.y) * f })),
  };
}

/**
 * Scale + translate a shape so its bounding box fills `box` (§6.38f —
 * applying a saved segment template or a freshly drawn one replaces a cell's
 * outline in place, fitted to the box it occupies).
 */
export function fitShapeToBox(
  shape: CellShape, box: { x: number; y: number; w: number; h: number },
): CellShape {
  const b = shapeBounds(shape);
  const fx = b.w > 1e-9 ? box.w / b.w : 1;
  const fy = b.h > 1e-9 ? box.h / b.h : 1;
  return {
    ...shape,
    points: shape.points.map((p) => ({ x: box.x + (p.x - b.x) * fx, y: box.y + (p.y - b.y) * fy })),
  };
}
