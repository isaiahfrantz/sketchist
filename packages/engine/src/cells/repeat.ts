import type { CellShape, Pt } from "./types.js";

/**
 * Segment-stamp cell builder (user request 2026-12-08; DESIGN §3.1):
 * the user draws ONE segment (polyline) in a small window; the builder
 * repeats/curves it into a full cell outline:
 *  - rect:    the segment is tiled `repeats` times across the top edge
 *             (mirrored on the bottom) -> textured/long-or-short sides
 *  - ellipse: the segment's deviation is repeated `repeats` times around
 *             the circumference -> scalloped circle/oval
 *  - polygon: each of `sides` edges is tiled `repeats` times -> multi-side
 *             cells with textured edges
 * All outputs are closed freehand polygons in page px (cell-sized, origin
 * at 0,0) and stay vertex-editable like any other cell.
 */

export type RepeatCellKind = "rect" | "ellipse" | "polygon";

export interface RepeatCellSpec {
  kind: RepeatCellKind;
  /** drawn polyline (any px); normalized to a unit profile internally */
  segment: Pt[];
  /** >=1 — rect: tiles per edge; ellipse: curve repeats around; polygon: tiles per side */
  repeats: number;
  /** polygon only: side count (>=3, default 6) */
  sides?: number;
  /** target cell size in page px */
  w: number;
  h: number;
}

/** Profile samples per repeat tile. */
export const REPEAT_SAMPLES = 48;

const clampInt = (v: number, lo: number, hi: number) =>
  Math.max(lo, Math.min(hi, Math.round(Number.isFinite(v) ? v : lo)));

/**
 * Resample the drawn segment into a unit profile: equal arc-length steps,
 * x mapped to [0,1] across the drawn bbox, y as deviation in units of the
 * drawn bbox height (max |y| = 0.5). A straight or degenerate segment
 * yields a flat profile (all y = 0).
 */
export function unitProfile(segment: Pt[], n = REPEAT_SAMPLES): Pt[] {
  if (segment.length < 2) {
    return Array.from({ length: n }, (_, i) => ({ x: i / (n - 1), y: 0 }));
  }
  // cumulative arc length
  const cum: number[] = [0];
  for (let i = 1; i < segment.length; i++) {
    cum.push(cum[i - 1] + Math.hypot(segment[i].x - segment[i - 1].x, segment[i].y - segment[i - 1].y));
  }
  const total = cum[cum.length - 1];
  let minX = Infinity, maxX = -Infinity, minY = Infinity, maxY = -Infinity;
  for (const p of segment) {
    minX = Math.min(minX, p.x); maxX = Math.max(maxX, p.x);
    minY = Math.min(minY, p.y); maxY = Math.max(maxY, p.y);
  }
  const spanX = maxX - minX, spanY = maxY - minY;
  const out: Pt[] = [];
  let j = 0; // segment index cursor
  for (let i = 0; i < n; i++) {
    const target = (i / (n - 1)) * total;
    while (j < cum.length - 2 && cum[j + 1] < target) j++;
    const segLen = cum[j + 1] - cum[j] || 1;
    const f = Math.max(0, Math.min(1, (target - cum[j]) / segLen));
    const x = segment[j].x + (segment[j + 1].x - segment[j].x) * f;
    const y = segment[j].y + (segment[j + 1].y - segment[j].y) * f;
    out.push({
      x: spanX > 1e-9 ? (x - minX) / spanX : i / (n - 1),
      y: spanY > 1e-9 ? (y - (minY + maxY) / 2) / spanY : 0,
    });
  }
  return out;
}

/**
 * Build the cell shape from a spec. Returns a closed freehand polygon in
 * page px, sized w×h around the origin (the app translates + clamps it).
 */
export function buildRepeatCell(spec: RepeatCellSpec): CellShape {
  const profile = unitProfile(spec.segment);
  const n = profile.length;
  const R = clampInt(spec.repeats, 1, 32);
  const w = Math.max(8, spec.w), h = Math.max(8, spec.h);
  switch (spec.kind) {
    case "rect": {
      const tileW = w / R;
      const top: Pt[] = [];
      for (let r = 0; r < R; r++) {
        for (const p of profile) {
          top.push({ x: (r + p.x) * tileW, y: p.y * tileW });
        }
      }
      // bottom edge: mirrored profile, right -> left, baseline y = h
      const bottom: Pt[] = [];
      for (let i = top.length - 1; i >= 0; i--) bottom.push({ x: top[i].x, y: h - top[i].y });
      return { kind: "freehand", points: [...top, ...bottom] };
    }
    case "ellipse": {
      const K = Math.max(96, R * 24);
      const pts: Pt[] = [];
      for (let i = 0; i < K; i++) {
        const th = (2 * Math.PI * i) / K;
        const u = ((i * R) / K) % 1;
        const p = profile[Math.min(n - 1, Math.floor(u * (n - 1)))];
        const f = 1 + 0.3 * p.y; // ±15% radial modulation
        pts.push({
          x: w / 2 + (w / 2) * Math.cos(th) * f,
          y: h / 2 + (h / 2) * Math.sin(th) * f,
        });
      }
      return { kind: "freehand", points: pts };
    }
    case "polygon": {
      const S = clampInt(spec.sides ?? 6, 3, 24);
      const verts: Pt[] = [];
      for (let k = 0; k < S; k++) {
        const th = (2 * Math.PI * k) / S - Math.PI / 2;
        verts.push({ x: w / 2 + (w / 2) * Math.cos(th), y: h / 2 + (h / 2) * Math.sin(th) });
      }
      const pts: Pt[] = [];
      for (let k = 0; k < S; k++) {
        const a = verts[k], b = verts[(k + 1) % S];
        const ex = b.x - a.x, ey = b.y - a.y;
        const sideLen = Math.hypot(ex, ey) || 1;
        const nx = -ey / sideLen, ny = ex / sideLen; // unit normal
        const tileLen = sideLen / R;
        for (let r = 0; r < R; r++) {
          for (const p of profile) {
            const along = (r + p.x) / R;
            const off = p.y * tileLen;
            pts.push({ x: a.x + ex * along + nx * off, y: a.y + ey * along + ny * off });
          }
        }
      }
      return { kind: "freehand", points: pts };
    }
  }
}