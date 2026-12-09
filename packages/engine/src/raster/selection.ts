import { TileGrid } from "./tileGrid.js";
import { deposit } from "./dab.js";

/**
 * Content-aware magic select (§6.38, GIMP fuzzy-select parity): a per-pixel
 * mask over page coordinates. Unlike the §6.37 cell-perimeter selection, the
 * wand selects what was clicked — the contiguous drawn ink around the seed
 * (colour tolerance + gap bridging, so a house drawn in near-touching strokes
 * selects as one object), not the panel around it. The mask also carries its
 * precomputed boundary pixels so the compositor can draw marching ants
 * without scanning the mask every frame.
 */
export interface SelMask {
  /** page coords of data[0] */
  ox: number;
  oy: number;
  w: number;
  h: number;
  /** row-major w*h; 1 = selected */
  data: Uint8Array;
  /** boundary pixels for the ants outline, packed (x<<16)|y in page coords */
  edge: Uint32Array;
}

export interface Rgb { r: number; g: number; b: number }

const mAt = (m: { ox: number; oy: number; w: number; h: number; data: Uint8Array },
  x: number, y: number): number =>
  x >= m.ox && x < m.ox + m.w && y >= m.oy && y < m.oy + m.h
    ? m.data[(y - m.oy) * m.w + (x - m.ox)]
    : 0;

/** Boundary pixels of a mask region: selected pixels with a non-selected
 *  4-neighbour (outside the region counts as non-selected). */
function edgesOf(m: { ox: number; oy: number; w: number; h: number; data: Uint8Array }): Uint32Array {
  const out: number[] = [];
  for (let y = 0; y < m.h; y++) {
    for (let x = 0; x < m.w; x++) {
      if (!m.data[y * m.w + x]) continue;
      const px = m.ox + x, py = m.oy + y;
      if (!mAt(m, px - 1, py) || !mAt(m, px + 1, py) || !mAt(m, px, py - 1) || !mAt(m, px, py + 1)) {
        // BUG-11: mask the halves so a negative coord can never bleed into
        // the upper 16 bits and wipe `px`
        out.push((((px & 0xffff) << 16) | (py & 0xffff)) >>> 0);
      }
    }
  }
  return Uint32Array.from(out);
}

/** Tight-crop a scratch region to its selected pixels and attach edges. */
function tighten(ox: number, oy: number, w: number, h: number, data: Uint8Array): SelMask | null {
  let x0 = w, y0 = h, x1 = -1, y1 = -1;
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      if (!data[y * w + x]) continue;
      if (x < x0) x0 = x;
      if (x > x1) x1 = x;
      if (y < y0) y0 = y;
      if (y > y1) y1 = y;
    }
  }
  if (x1 < x0 || y1 < y0) return null;
  const cw = x1 - x0 + 1, ch = y1 - y0 + 1;
  const cropped = new Uint8Array(cw * ch);
  for (let y = 0; y < ch; y++) {
    cropped.set(data.subarray((y0 + y) * w + x0, (y0 + y) * w + x0 + cw), y * cw);
  }
  const m = { ox: ox + x0, oy: oy + y0, w: cw, h: ch, data: cropped };
  return { ...m, edge: edgesOf(m) };
}

export interface FloodOpts {
  /** max abs channel-sum distance from the seed colour (default 48) */
  tolerance?: number;
  /** px of empty space bridged between same-colour strokes (default 6) */
  gap?: number;
  /** min alpha for a pixel to count as ink (default 20) */
  inkAlpha?: number;
}

/**
 * Fuzzy select from a seed pixel: the 8-connected component of ink matching
 * the seed's colour, then `gap`-px bridging so near-touching strokes of the
 * same colour join into one selection (the "house drawn in separate roof and
 * wall lines" case). Returns null when the seed is on empty paper.
 */
export function floodSelect(grid: TileGrid, sxIn: number, syIn: number, opts: FloodOpts = {}): SelMask | null {
  const tol = opts.tolerance ?? 48;
  const gap = Math.max(0, Math.floor(opts.gap ?? 6));
  const inkAlpha = opts.inkAlpha ?? 20;
  const W = grid.size.width, H = grid.size.height;
  const sx = Math.floor(sxIn), sy = Math.floor(syIn);
  if (sx < 0 || sy < 0 || sx >= W || sy >= H) return null;
  const seed = grid.getPixel(sx, sy);
  if (!seed || seed[3] <= inkAlpha) return null;
  const [sr, sg, sb] = seed;
  const dist = (p: [number, number, number, number]) =>
    Math.abs(p[0] - sr) + Math.abs(p[1] - sg) + Math.abs(p[2] - sb);
  const matches = (x: number, y: number): boolean => {
    const p = grid.getPixel(x, y);
    return !!p && p[3] > inkAlpha && dist(p) <= tol;
  };

  const mask = new Uint8Array(W * H);
  const queue = new Int32Array(W * H);
  let qt = 0;
  mask[sy * W + sx] = 1;
  queue[qt++] = sy * W + sx;
  // pass 1: 8-connected BFS over same-colour ink
  let qh = 0;
  while (qh < qt) {
    const i = queue[qh++];
    const x = i % W, y = (i / W) | 0;
    for (let dy = -1; dy <= 1; dy++) {
      for (let dx = -1; dx <= 1; dx++) {
        if (!dx && !dy) continue;
        const nx = x + dx, ny = y + dy;
        if (nx < 0 || ny < 0 || nx >= W || ny >= H) continue;
        const ni = ny * W + nx;
        if (mask[ni] || !matches(nx, ny)) continue;
        mask[ni] = 1;
        queue[qt++] = ni;
      }
    }
  }

  // pass 2: bounded gap bridging (BUG-04). Empty paper propagates at most
  // `gap` px (Chebyshev steps) from current mask ink; the moment a matching
  // ink pixel is reached its whole 8-connected matching component joins the
  // mask at the same step (the wave closure floods it), and dilation
  // restarts from the new ink. Distances never reset for other branches, so
  // a long nearby stroke cannot drag the wavefront hundreds of px across
  // empty space onto unrelated objects (the old single global `idle` did).
  {
    const dist = new Int32Array(W * H).fill(-1);
    let wave: number[] = [];
    for (let i = 0; i < qt; i++) { dist[queue[i]] = 0; wave.push(queue[i]); }
    for (let step = 0; step <= gap; step++) {
      // 0-cost closure: matching ink adjacent to the wave joins the mask
      for (;;) {
        const nxt: number[] = [];
        for (const i of wave) {
          const x = i % W, y = (i / W) | 0;
          for (let dy = -1; dy <= 1; dy++) {
            const ny = y + dy;
            if (ny < 0 || ny >= H) continue;
            for (let dx = -1; dx <= 1; dx++) {
              const nx = x + dx;
              if (nx < 0 || nx >= W) continue;
              const ni = ny * W + nx;
              if (dist[ni] >= 0) continue;
              if (matches(nx, ny)) { dist[ni] = step; mask[ni] = 1; nxt.push(ni); }
            }
          }
        }
        if (!nxt.length) break;
        wave = nxt;
      }
      if (step === gap) break;
      // 1-cost step: dilate through empty paper (never selected)
      const nxt: number[] = [];
      for (const i of wave) {
        const x = i % W, y = (i / W) | 0;
        for (let dy = -1; dy <= 1; dy++) {
          const ny = y + dy;
          if (ny < 0 || ny >= H) continue;
          for (let dx = -1; dx <= 1; dx++) {
            const nx = x + dx;
            if (nx < 0 || nx >= W) continue;
            const ni = ny * W + nx;
            if (dist[ni] >= 0) continue;
            dist[ni] = step + 1;
            nxt.push(ni);
          }
        }
      }
      wave = nxt;
    }
  }

  // tight crop to page bounds + edges
  return tighten(0, 0, W, H, mask);
}

/** Dilate the selection by r px (iterated 3×3) — "grow". BUG-11: r is floored
 *  to an integer and the result is clamped into `bounds` (page px) so a mask
 *  near the top/left border never yields negative coords. */
export function growMask(m: SelMask, r: number, bounds?: { w: number; h: number }): SelMask | null {
  const pad = Math.floor(r);
  if (pad <= 0) return m;
  const w = m.w + 2 * pad, h = m.h + 2 * pad;
  let cur = new Uint8Array(w * h);
  for (let y = 0; y < m.h; y++) {
    cur.set(m.data.subarray(y * m.w, (y + 1) * m.w), (y + pad) * w + pad);
  }
  for (let step = 0; step < pad; step++) {
    const next = new Uint8Array(cur);
    // full-range scan: Uint8Array reads outside the buffer are `undefined`
    // (falsy), so edge rings dilate correctly without bounds guards
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const i = y * w + x;
        if (next[i]) continue;
        if (cur[i - 1] || cur[i + 1] || cur[i - w] || cur[i + w] ||
            cur[i - w - 1] || cur[i - w + 1] || cur[i + w - 1] || cur[i + w + 1]) next[i] = 1;
      }
    }
    cur = next;
  }
  // the scratch is page coords shifted by the pad — undo the shift (§6.38)
  // BUG-11 (round 2): clamp BOTH ends with an explicit shift, so a clipped
  // scratch never slices `shiftX` px past each row into the next row
  const rawOx = m.ox - pad, rawOy = m.oy - pad;
  const x0 = Math.max(0, rawOx); // never negative, bounds or not
  const y0 = Math.max(0, rawOy);
  const x1 = bounds ? Math.min(rawOx + w, bounds.w) : rawOx + w;
  const y1 = bounds ? Math.min(rawOy + h, bounds.h) : rawOy + h;
  const cw = x1 - x0, ch = y1 - y0;
  if (cw <= 0 || ch <= 0) return null;
  const shiftX = x0 - rawOx, shiftY = y0 - rawOy;
  if (shiftX === 0 && shiftY === 0 && cw === w && ch === h) {
    return tighten(rawOx, rawOy, w, h, cur);
  }
  const clipped = new Uint8Array(cw * ch);
  for (let y = 0; y < ch; y++) {
    clipped.set(cur.subarray((y + shiftY) * w + shiftX, (y + shiftY) * w + shiftX + cw), y * cw);
  }
  return tighten(x0, y0, cw, ch, clipped);
}

/** Erode the selection by r px (iterated 3×3) — "shrink"; null when it
 *  erodes away entirely. */
export function shrinkMask(m: SelMask, r: number): SelMask | null {
  if (r <= 0) return m;
  const w = m.w, h = m.h;
  let cur = new Uint8Array(m.data);
  for (let step = 0; step < r; step++) {
    const next = new Uint8Array(w * h);
    for (let y = 0; y < h; y++) {
      for (let x = 0; x < w; x++) {
        const i = y * w + x;
        if (!cur[i]) continue;
        let ok = true;
        for (let dy = -1; dy <= 1 && ok; dy++) {
          for (let dx = -1; dx <= 1; dx++) {
            const nx = x + dx, ny = y + dy;
            if (nx < 0 || ny < 0 || nx >= w || ny >= h || !cur[ny * w + nx]) { ok = false; break; }
          }
        }
        if (ok) next[i] = 1;
      }
    }
    cur = next;
  }
  return tighten(m.ox, m.oy, w, h, cur);
}

/** The masked ink as a tight straight-alpha clip (clipboard copy/cut). */
export function extractMask(
  grid: TileGrid, m: SelMask,
): { data: Uint8ClampedArray; width: number; height: number; ox: number; oy: number } {
  let x0 = m.ox + m.w, y0 = m.oy + m.h, x1 = -1, y1 = -1;
  for (let y = m.oy; y < m.oy + m.h; y++) {
    for (let x = m.ox; x < m.ox + m.w; x++) {
      if (!mAt(m, x, y)) continue;
      const p = grid.getPixel(x, y);
      if (!p || p[3] === 0) continue;
      if (x < x0) x0 = x;
      if (x > x1) x1 = x;
      if (y < y0) y0 = y;
      if (y > y1) y1 = y;
    }
  }
  const w = x1 >= x0 ? x1 - x0 + 1 : 0, h = y1 >= y0 ? y1 - y0 + 1 : 0;
  const data = new Uint8ClampedArray(w * h * 4);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      if (!mAt(m, x0 + x, y0 + y)) continue;
      const p = grid.getPixel(x0 + x, y0 + y);
      if (p) data.set(p, (y * w + x) * 4);
    }
  }
  return { data, width: w, height: h, ox: x0, oy: y0 };
}

/** Erase every masked pixel (cut / Delete). */
export function eraseMask(grid: TileGrid, m: SelMask): void {
  for (let y = 0; y < m.h; y++) {
    for (let x = 0; x < m.w; x++) {
      if (!m.data[y * m.w + x]) continue;
      deposit(grid, m.ox + x, m.oy + y, 0, 0, 0, 1, "eraser");
    }
  }
}

/** Paint masked ink with a flat colour, keeping per-pixel alpha (soft edges
 *  survive). Returns the pixel count recoloured. */
export function recolorMask(grid: TileGrid, m: SelMask, rgb: Rgb): number {
  let n = 0;
  for (let y = 0; y < m.h; y++) {
    for (let x = 0; x < m.w; x++) {
      if (!m.data[y * m.w + x]) continue;
      const p = grid.getPixel(m.ox + x, m.oy + y);
      if (!p || p[3] === 0) continue;
      grid.setPixel(m.ox + x, m.oy + y, rgb.r, rgb.g, rgb.b, p[3]);
      n++;
    }
  }
  return n;
}

/** Invert the RGB of masked ink (alpha preserved). Returns the count. */
export function invertMask(grid: TileGrid, m: SelMask): number {
  let n = 0;
  for (let y = 0; y < m.h; y++) {
    for (let x = 0; x < m.w; x++) {
      if (!m.data[y * m.w + x]) continue;
      const p = grid.getPixel(m.ox + x, m.oy + y);
      if (!p || p[3] === 0) continue;
      grid.setPixel(m.ox + x, m.oy + y, 255 - p[0], 255 - p[1], 255 - p[2], p[3]);
      n++;
    }
  }
  return n;
}

/** Read the masked region + its bbox into scratch buffers. */
function readRegion(grid: TileGrid, m: SelMask) {
  const { ox, oy, w, h } = m;
  const src = new Uint8ClampedArray(w * h * 4);
  const sel = new Uint8Array(w * h);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const p = grid.getPixel(ox + x, oy + y);
      if (p) src.set(p, (y * w + x) * 4);
      sel[y * w + x] = m.data[y * m.w + x];
    }
  }
  return { src, sel };
}

/** Write a scratch pixel onto the grid at its own alpha (the original is
 *  erased first, so this is an exact move). */
function blitPixel(grid: TileGrid, x: number, y: number, src: Uint8ClampedArray, i: number): void {
  const a = src[i + 3] / 255;
  if (a > 0.004) deposit(grid, x, y, src[i], src[i + 1], src[i + 2], a, "paint");
}

/** Flip the selected object in place (mirror across the bbox centre). */
export function flipMask(grid: TileGrid, m: SelMask, axis: "h" | "v"): SelMask | null {
  const { ox, oy, w, h } = m;
  const { src, sel } = readRegion(grid, m);
  eraseMask(grid, m);
  const data = new Uint8Array(w * h);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      if (!sel[y * w + x]) continue;
      const nx = axis === "h" ? w - 1 - x : x;
      const ny = axis === "h" ? y : h - 1 - y;
      blitPixel(grid, ox + nx, oy + ny, src, (y * w + x) * 4);
      data[ny * w + nx] = 1;
    }
  }
  return tighten(ox, oy, w, h, data);
}

/** Rotate the selected object 90/180/270° clockwise about its bbox corner. */
export function rotateMask(grid: TileGrid, m: SelMask, deg: 90 | 180 | 270): SelMask | null {
  const { ox, oy, w, h } = m;
  const { src, sel } = readRegion(grid, m);
  eraseMask(grid, m);
  const nw = deg === 180 ? w : h;
  const nh = deg === 180 ? h : w;
  const data = new Uint8Array(nw * nh);
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      if (!sel[y * w + x]) continue;
      let nx: number, ny: number;
      if (deg === 90) { nx = h - 1 - y; ny = x; }
      else if (deg === 180) { nx = w - 1 - x; ny = h - 1 - y; }
      else { nx = y; ny = w - 1 - x; }
      blitPixel(grid, ox + nx, oy + ny, src, (y * w + x) * 4);
      data[ny * nw + nx] = 1;
    }
  }
  return tighten(ox, oy, nw, nh, data);
}

/** Stretch the selected object by (fx, fy) (nearest-neighbour sampling of
 *  the ink, anchored at the bbox corner). */
export function stretchMask(grid: TileGrid, m: SelMask, fx: number, fy: number): SelMask | null {
  const { ox, oy, w, h } = m;
  if (fx <= 0 || fy <= 0) return m;
  const { src, sel } = readRegion(grid, m);
  eraseMask(grid, m);
  const nw = Math.max(1, Math.round(w * fx));
  const nh = Math.max(1, Math.round(h * fy));
  const data = new Uint8Array(nw * nh);
  for (let dy = 0; dy < nh; dy++) {
    for (let dx = 0; dx < nw; dx++) {
      const sxp = Math.min(w - 1, Math.floor((dx + 0.5) / fx));
      const syp = Math.min(h - 1, Math.floor((dy + 0.5) / fy));
      const si = syp * w + sxp;
      if (!sel[si]) continue;
      blitPixel(grid, ox + dx, oy + dy, src, si * 4);
      data[dy * nw + dx] = 1;
    }
  }
  return tighten(ox, oy, nw, nh, data);
}
