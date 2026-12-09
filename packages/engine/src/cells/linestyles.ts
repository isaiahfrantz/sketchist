import { hash01 } from "../raster/dab.js";
import { shapePolygon } from "./geometry.js";
import type { CellBorder, CellShape, Pt } from "./types.js";

/**
 * Generate the polyline(s) used to render a cell border. Pure + deterministic:
 * the same shape/border/seed always yields the same geometry (golden-testable).
 */
export function borderPolylines(shape: CellShape, border: CellBorder, seed = 1337): Pt[][] {
  const poly = shapePolygon(shape);
  let out: Pt[][];
  switch (border.style) {
    case "solid":
    case "dashed":
    case "none":
      out = [poly];
      break;
    case "calligraphy":
      out = calligraphy(poly, border.nibAngle ?? Math.PI / 4, Math.max(2, border.width));
      break;
    case "jagged":
      out = [jagged(poly, border.width, seed)];
      break;
  }
  // §6.38f: the texture flag roughens whatever the style produced
  if (border.texture) out = out.map((pl) => textured(pl, border.width, seed));
  return out;
}

/**
 * Rough "textured" stroke: resample the outline and jitter each point along
 * its edge normal — deterministic via hash, like `jagged` but small-amplitude
 * and single-pass, so it reads as a hand-drawn pen line (§6.38f).
 */
function textured(poly: Pt[], width: number, seed: number): Pt[] {
  const step = Math.max(5, width);
  const out: Pt[] = [];
  let carry = 0, k = 0;
  for (let i = 0; i < poly.length; i++) {
    const a = poly[i], b = poly[(i + 1) % poly.length];
    const len = Math.hypot(b.x - a.x, b.y - a.y);
    if (len < 1e-6) continue;
    const nx = -(b.y - a.y) / len, ny = (b.x - a.x) / len; // edge normal
    let d = carry;
    while (d <= len) {
      const t = d / len;
      const amp = width * 0.45 * (hash01(k, seed, seed + 7) * 2 - 1);
      out.push({ x: a.x + (b.x - a.x) * t + nx * amp, y: a.y + (b.y - a.y) * t + ny * amp });
      d += step; k++;
    }
    carry = d - len;
  }
  return out;
}

/** Two offset strokes simulate an angled nib; corners join by construction. */
function calligraphy(poly: Pt[], nib: number, width: number): Pt[][] {
  const off = width / 2;
  const dx = Math.cos(nib + Math.PI / 2) * off;
  const dy = Math.sin(nib + Math.PI / 2) * off;
  return [
    poly.map((p) => ({ x: p.x + dx, y: p.y + dy })),
    poly.map((p) => ({ x: p.x - dx, y: p.y - dy })),
  ];
}

/** Comic "crash" border: zigzag along the outline, deterministic via hash. */
function jagged(poly: Pt[], width: number, seed: number): Pt[] {
  const step = Math.max(6, width * 1.5);
  const out: Pt[] = [];
  let carry = 0, k = 0;
  for (let i = 0; i < poly.length; i++) {
    const a = poly[i], b = poly[(i + 1) % poly.length];
    const len = Math.hypot(b.x - a.x, b.y - a.y);
    if (len < 1e-6) continue;
    const nx = -(b.y - a.y) / len, ny = (b.x - a.x) / len; // edge normal
    let d = carry;
    while (d <= len) {
      const t = d / len;
      const amp = width * (0.6 + 1.2 * hash01(k, seed, seed));
      const sign = k % 2 === 0 ? 1 : -1;
      out.push({ x: a.x + (b.x - a.x) * t + nx * amp * sign, y: a.y + (b.y - a.y) * t + ny * amp * sign });
      d += step; k++;
    }
    carry = d - len;
  }
  return out;
}
