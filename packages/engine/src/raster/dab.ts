import type { TileGrid } from "./tileGrid.js";

export interface Rgba { r: number; g: number; b: number; a: number; } // a 0..1

/**
 * Stamp one soft round dab into the tile grid at page coords. Straight alpha,
 * source-over (mode "eraser" => destination-out). No canvas involvement —
 * fully deterministic + unit-testable in Node (M1 decision: software raster).
 */
export function stampDab(
  grid: TileGrid,
  x: number, y: number, radius: number, color: Rgba, opacity: number,
  mode: "paint" | "eraser" = "paint",
  jitter = 0, hashSeed = 0,
): void {
  if (radius <= 0 || opacity <= 0) return;
  const r = radius * (jitter > 0 ? 0.85 + 0.3 * hash01(x, y, hashSeed) : 1);
  const x0 = Math.floor(x - r), x1 = Math.ceil(x + r);
  const y0 = Math.floor(y - r), y1 = Math.ceil(y + r);

  for (let py = y0; py <= y1; py++) {
    for (let px = x0; px <= x1; px++) {
      const dx = px + 0.5 - x, dy = py + 0.5 - y;
      const d = Math.sqrt(dx * dx + dy * dy);
      if (d > r) continue;
      // 1px antialiased-ish edge + full core
      const edge = Math.min(1, (r - d) / Math.max(0.9, r * 0.35));
      let a = color.a * opacity * edge;
      if (jitter > 0) {
        const n = hash01(px, py, hashSeed);
        if (n < jitter) continue;          // grain: skip speckles (pencil/pastel)
        a *= 0.6 + 0.4 * n;                // uneven deposit
      }
      if (a <= 0.001) continue;
      const cur = grid.getPixel(px, py);
      if (!cur) continue;
      const da = cur[3] / 255; // stored bytes -> float
      if (mode === "eraser") {
        grid.setPixel(px, py, cur[0], cur[1], cur[2], Math.round(da * (1 - a) * 255));
      } else {
        const na = a + da * (1 - a);
        const blend = (c: number, dc: number) => (dc * a + c * da * (1 - a)) / (na || 1);
        grid.setPixel(px, py,
          Math.round(blend(cur[0], color.r)),
          Math.round(blend(cur[1], color.g)),
          Math.round(blend(cur[2], color.b)),
          Math.round(na * 255));
      }
    }
  }
}

/**
 * Scanline flood fill (4-connected) with per-channel tolerance.
 * Returns number of pixels filled; 0 if seed outside page or tolerance rejects.
 */
export function floodFill(
  grid: TileGrid, sx: number, sy: number, fill: Rgba, tolerance = 32, contiguous = true,
): number {
  const seed = grid.getPixel(Math.floor(sx), Math.floor(sy));
  if (!seed) return 0;
  if (!contiguous) {
    // global fill: recolor every pixel matching the seed color
    let n = 0;
    for (let y = 0; y < grid.size.height; y++)
      for (let x = 0; x < grid.size.width; x++) {
        const p = grid.getPixel(x, y)!;
        if (colorClose(p, seed, tolerance)) { grid.setPixel(x, y, fill.r, fill.g, fill.b, fill.a); n++; }
      }
    return n;
  }
  const W = grid.size.width, H = grid.size.height;
  const visited = new Uint8Array(W * H);
  const stack: number[] = [];
  const match = (p: [number, number, number, number] | null) =>
    p !== null && colorClose(p, seed, tolerance);
  if (!match(seed)) return 0;
  stack.push(Math.floor(sx), Math.floor(sy));
  let filled = 0;
  const set = (x: number, y: number) => {
    grid.setPixel(x, y, fill.r, fill.g, fill.b, Math.round(fill.a * 255));
    visited[y * W + x] = 1;
    filled++;
  };
  while (stack.length) {
    const y = stack.pop()!, x = stack.pop()!;
    if (x < 0 || x >= W || y < 0 || y >= H) continue;
    if (visited[y * W + x]) continue;
    // scan left/right on this row
    let left = x;
    while (left > 0 && !visited[y * W + left - 1] && match(grid.getPixel(left - 1, y))) left--;
    let right = x;
    while (right < W - 1 && !visited[y * W + right + 1] && match(grid.getPixel(right + 1, y))) right++;
    for (let px = left; px <= right; px++) set(px, y);
    for (const ny of [y - 1, y + 1]) {
      if (ny < 0 || ny >= H) continue;
      let px = left;
      while (px <= right) {
        if (!visited[ny * W + px] && match(grid.getPixel(px, ny))) {
          stack.push(px, ny);
          while (px <= right && !visited[ny * W + px] && match(grid.getPixel(px, ny))) px++;
        }
        px++;
      }
    }
  }
  return filled;
}

function colorClose(
  a: [number, number, number, number], b: [number, number, number, number], tol: number,
): boolean {
  // treat both-transparent as close; alpha mismatch beyond tol as different
  if (a[3] === 0 && b[3] === 0) return true;
  if (Math.abs(a[3] - b[3]) > tol) return false;
  return Math.abs(a[0] - b[0]) <= tol && Math.abs(a[1] - b[1]) <= tol && Math.abs(a[2] - b[2]) <= tol;
}

/** Deterministic 2D hash -> [0,1). */
export function hash01(x: number, y: number, seed: number): number {
  let h = seed ^ (Math.floor(x) * 374761393) ^ (Math.floor(y) * 668265263);
  h = (h ^ (h >>> 13)) * 1274126177;
  h = h ^ (h >>> 16);
  return ((h >>> 0) % 100000) / 100000;
}
