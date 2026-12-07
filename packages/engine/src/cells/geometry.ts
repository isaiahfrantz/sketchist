import type { Cell, CellShape, Pt } from "./types.js";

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
