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
 * `region` (optional) clips the fill: pixels where it returns false are
 * skipped and the flood never crosses them — used to keep a page fill inside
 * one cell (user request 2026-12-08). The seed must be inside the region.
 * Returns number of pixels filled; 0 if seed outside page/region or tolerance rejects.
 */
export function floodFill(
  grid: TileGrid, sx: number, sy: number, fill: Rgba, tolerance = 32, contiguous = true,
  region?: ((x: number, y: number) => boolean) | null,
): number {
  const seedX = Math.floor(sx), seedY = Math.floor(sy);
  const seed = grid.getPixel(seedX, seedY);
  if (!seed) return 0;
  if (region && !region(seedX + 0.5, seedY + 0.5)) return 0;
  if (!contiguous) {
    // global fill: recolor every pixel matching the seed color (region-clipped)
    let n = 0;
    for (let y = 0; y < grid.size.height; y++)
      for (let x = 0; x < grid.size.width; x++) {
        if (region && !region(x + 0.5, y + 0.5)) continue;
        const p = grid.getPixel(x, y)!;
        if (colorClose(p, seed, tolerance)) { grid.setPixel(x, y, fill.r, fill.g, fill.b, Math.round(fill.a * 255)); n++; }
      }
    return n;
  }
  const W = grid.size.width, H = grid.size.height;
  const visited = new Uint8Array(W * H);
  const stack: number[] = [];
  const match = (p: [number, number, number, number] | null) =>
    p !== null && colorClose(p, seed, tolerance);
  const inRegion = (x: number, y: number) => !region || region(x + 0.5, y + 0.5);
  // passable = color matches AND inside the clip region
  const pass = (x: number, y: number) => inRegion(x, y) && match(grid.getPixel(x, y));
  if (!match(seed)) return 0;
  stack.push(seedX, seedY);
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
    if (!inRegion(x, y)) continue;
    // scan left/right on this row (region stops the scan)
    let left = x;
    while (left > 0 && !visited[y * W + left - 1] && pass(left - 1, y)) left--;
    let right = x;
    while (right < W - 1 && !visited[y * W + right + 1] && pass(right + 1, y)) right++;
    for (let px = left; px <= right; px++) set(px, y);
    for (const ny of [y - 1, y + 1]) {
      if (ny < 0 || ny >= H) continue;
      let px = left;
      while (px <= right) {
        if (!visited[ny * W + px] && pass(px, ny)) {
          stack.push(px, ny);
          while (px <= right && !visited[ny * W + px] && pass(px, ny)) px++;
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

/**
 * One-pixel deposit: source-over paint, or destination-out for the eraser.
 * `a` is 0..1. Shared by every dab renderer (M3).
 */
export function deposit(
  grid: TileGrid, px: number, py: number,
  r: number, g: number, b: number, a: number, mode: "paint" | "eraser",
): void {
  if (a <= 0.001) return;
  const cur = grid.getPixel(px, py);
  if (!cur) return;
  const da = cur[3] / 255; // stored bytes -> float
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

/** User stamp / texture mask: straight-alpha RGBA, row-major (M3 stamp maker). */
export interface StampMask {
  width: number;
  height: number;
  data: Uint8ClampedArray; // width*height*4
}

/**
 * Airbrush: `points` deterministic spray samples inside the disk; density
 * falls off toward the rim, per-sample alpha varies (flow-based deposit).
 * Same (x, y, seed) always yields the same spray — redo-safe.
 */
export function sprayDab(
  grid: TileGrid, x: number, y: number, radius: number, color: Rgba, opacity: number,
  seed: number, flow: number, points: number, mode: "paint" | "eraser" = "paint",
): void {
  if (radius <= 0 || opacity <= 0 || points <= 0) return;
  const r2 = radius * radius;
  for (let k = 0; k < points; k++) {
    const u1 = hash01(x + k * 7919, y + k * 104729, seed);
    const u2 = hash01(x - k * 15485863, y + k * 32452843, (seed ^ 0x9e3779b9) | 0);
    const u3 = hash01(k * 2654435761, seed, (Math.floor(x) ^ Math.floor(y)) | 0);
    const rr = radius * Math.sqrt(u1); // uniform over the disk
    const th = u2 * Math.PI * 2;
    const fall = 1 - 0.55 * ((rr * rr) / r2); // denser toward the center
    const a = opacity * flow * fall * (0.6 + 0.4 * u3);
    deposit(grid, Math.floor(x + Math.cos(th) * rr), Math.floor(y + Math.sin(th) * rr),
      color.r, color.g, color.b, a, mode);
  }
}

/**
 * Flat/marker brush: an elliptical dab stretched along `angle`
 * (long axis = radius*ratio, short = radius). Deterministic.
 */
export function ribbonDab(
  grid: TileGrid, x: number, y: number, radius: number, angle: number,
  color: Rgba, opacity: number, ratio: number, mode: "paint" | "eraser" = "paint",
): void {
  if (radius <= 0 || opacity <= 0) return;
  const rl = Math.max(1, radius * ratio), rs = Math.max(1, radius);
  const c = Math.cos(angle), s = Math.sin(angle);
  const reach = Math.ceil(rl);
  for (let dy = -reach; dy <= reach; dy++) {
    for (let dx = -reach; dx <= reach; dx++) {
      const along = (dx * c + dy * s) / rl;   // offset rotated into ribbon space
      const perp = (-dx * s + dy * c) / rs;
      const d = Math.sqrt(along * along + perp * perp);
      if (d > 1) continue;
      const edge = Math.min(1, (1 - d) * rs * 0.9); // ~1px antialiased rim
      deposit(grid, Math.floor(x) + dx, Math.floor(y) + dy,
        color.r, color.g, color.b, opacity * edge, mode);
    }
  }
}

/**
 * Stamp brush: blit a user stamp mask scaled to the dab size. Mask colors are
 * kept; mask alpha scales with `opacity`. Nearest-neighbor sampling (stamps
 * are small; crisp edges are the look).
 */
export function stampImageDab(
  grid: TileGrid, x: number, y: number, radius: number, mask: StampMask,
  opacity: number, mode: "paint" | "eraser" = "paint",
): void {
  if (radius <= 0 || opacity <= 0 || mask.width === 0 || mask.height === 0) return;
  const size = radius * 2;
  const x0 = Math.floor(x - radius), y0 = Math.floor(y - radius);
  const w = Math.ceil(size), h = Math.ceil(size);
  for (let py = 0; py < h; py++) {
    for (let px = 0; px < w; px++) {
      const mx = Math.min(mask.width - 1, Math.floor((px / size) * mask.width));
      const my = Math.min(mask.height - 1, Math.floor((py / size) * mask.height));
      const mi = (my * mask.width + mx) * 4;
      const ma = (mask.data[mi + 3] / 255) * opacity;
      if (ma <= 0.001) continue;
      deposit(grid, x0 + px, y0 + py, mask.data[mi], mask.data[mi + 1], mask.data[mi + 2], ma, mode);
    }
  }
}

// ---------- region ops (clipboard copy/cut/paste, M4 tail) ----------

/**
 * Extract a page region as straight-alpha RGBA (clipboard copy). Clipped to
 * the page; returns width/height actually extracted (0 when fully outside).
 */
export function extractRect(
  grid: TileGrid, x: number, y: number, w: number, h: number,
): { data: Uint8ClampedArray; width: number; height: number } {
  const x0 = Math.max(0, Math.floor(x)), y0 = Math.max(0, Math.floor(y));
  const x1 = Math.min(grid.size.width, Math.ceil(x + w));
  const y1 = Math.min(grid.size.height, Math.ceil(y + h));
  const rw = Math.max(0, x1 - x0), rh = Math.max(0, y1 - y0);
  const data = new Uint8ClampedArray(rw * rh * 4);
  for (let py = 0; py < rh; py++) {
    for (let px = 0; px < rw; px++) {
      const p = grid.getPixel(x0 + px, y0 + py);
      if (p) data.set(p, (py * rw + px) * 4);
    }
  }
  return { data, width: rw, height: rh };
}

/** Source-over blit of straight-alpha RGBA into the grid (clipboard paste). */
export function blitRaster(
  grid: TileGrid, x: number, y: number,
  data: Uint8ClampedArray, w: number, h: number, opacity = 1,
): number {
  let n = 0;
  for (let py = 0; py < h; py++) {
    for (let px = 0; px < w; px++) {
      const i = (py * w + px) * 4;
      const a = (data[i + 3] / 255) * opacity;
      if (a <= 0.001) continue;
      deposit(grid, Math.floor(x) + px, Math.floor(y) + py,
        data[i], data[i + 1], data[i + 2], a, "paint");
      n++;
    }
  }
  return n;
}

/** Fully erase a page region (clipboard cut). */
export function eraseRect(grid: TileGrid, x: number, y: number, w: number, h: number): void {
  const x0 = Math.floor(x), y0 = Math.floor(y);
  for (let py = 0; py < h; py++) {
    for (let px = 0; px < w; px++) {
      deposit(grid, x0 + px, y0 + py, 0, 0, 0, 1, "eraser");
    }
  }
}
