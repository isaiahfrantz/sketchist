/** Tiled RGBA raster — the M1 foundation (DESIGN.md §2.2). Straight (non-premultiplied) alpha.
 *
 * PERF-04 (2026-12-08): tiles live in a FLAT integer-indexed array
 * (`idx = ty * cols + tx`) with integer dirty/batch sets, so hot paths
 * (deposit / stampDab via blendPixel) allocate zero temporary arrays or
 * strings per pixel. The external API (string tile keys) is unchanged:
 * `"tx,ty"` strings are produced only at takeDirty / endBatch /
 * snapshotTiles boundaries.
 */
export interface PageSize { width: number; height: number; }

export class TileGrid {
  readonly tileSize: number;
  readonly cols: number;
  readonly rows: number;
  /** PERF-04: flat tile storage, index = ty * cols + tx */
  private flat: (Uint8ClampedArray | undefined)[] = [];
  private dirtyIdx = new Set<number>();
  private batchIdx: Map<number, Uint8ClampedArray> | null = null;

  constructor(public readonly size: PageSize, tileSize = 256) {
    this.tileSize = tileSize;
    this.cols = Math.ceil(size.width / tileSize);
    this.rows = Math.ceil(size.height / tileSize);
  }

  tileKey(tx: number, ty: number): string { return `${tx},${ty}`; }

  inPage(x: number, y: number): boolean {
    return x >= 0 && y >= 0 && x < this.size.width && y < this.size.height;
  }

  tileCoordsAt(x: number, y: number): [number, number] {
    return [Math.floor(x / this.tileSize), Math.floor(y / this.tileSize)];
  }

  tileIndex(key: string): [number, number] {
    const [tx, ty] = key.split(",").map(Number);
    return [tx, ty];
  }

  private idx(tx: number, ty: number): number { return ty * this.cols + tx; }

  getTile(tx: number, ty: number): Uint8ClampedArray {
    const i = this.idx(tx, ty);
    let t = this.flat[i];
    if (!t) {
      t = new Uint8ClampedArray(this.tileSize * this.tileSize * 4);
      this.flat[i] = t;
    }
    return t;
  }

  getPixel(x: number, y: number): [number, number, number, number] | null {
    if (!this.inPage(x, y)) return null;
    const tx = Math.floor(x / this.tileSize);
    const ty = Math.floor(y / this.tileSize);
    const t = this.flat[this.idx(tx, ty)];
    if (!t) return [0, 0, 0, 0];
    const lx = x - tx * this.tileSize;
    const ly = y - ty * this.tileSize;
    const i = (ly * this.tileSize + lx) * 4;
    return [t[i], t[i + 1], t[i + 2], t[i + 3]];
  }

  /** Direct pixel write (marks tile dirty). Clipped to page. */
  setPixel(x: number, y: number, r: number, g: number, b: number, a: number): void {
    if (!this.inPage(x, y)) return;
    const tx = Math.floor(x / this.tileSize);
    const ty = Math.floor(y / this.tileSize);
    const i = this.idx(tx, ty);
    const t = this.getTile(tx, ty);
    if (this.batchIdx && !this.batchIdx.has(i)) this.batchIdx.set(i, t.slice());
    const lx = x - tx * this.tileSize;
    const ly = y - ty * this.tileSize;
    const o = (ly * this.tileSize + lx) * 4;
    t[o] = r; t[o + 1] = g; t[o + 2] = b; t[o + 3] = a;
    this.dirtyIdx.add(i);
  }

  /** PERF-04: zero-allocation source-over / destination-out blend of one dab
   *  pixel, bit-identical to the old getPixel+setPixel deposit math. */
  blendPixel(x: number, y: number, r: number, g: number, b: number, a: number, eraser: boolean): void {
    if (!this.inPage(x, y) || a <= 0.001) return;
    const tx = Math.floor(x / this.tileSize);
    const ty = Math.floor(y / this.tileSize);
    const i = this.idx(tx, ty);
    const t = this.getTile(tx, ty); // allocates (and batch-snapshots below) only on first touch
    const lx = x - tx * this.tileSize;
    const ly = y - ty * this.tileSize;
    const o = (ly * this.tileSize + lx) * 4;
    const da = t[o + 3] / 255; // stored bytes -> float
    if (this.batchIdx && !this.batchIdx.has(i)) this.batchIdx.set(i, t.slice());
    if (eraser) {
      t[o + 3] = Math.round(da * (1 - a) * 255);
    } else {
      const na = a + da * (1 - a);
      const inv = na || 1;
      // source-over: src*a + dst*da*(1-a), divided by na (old deposit math)
      t[o] = Math.round((r * a + t[o] * da * (1 - a)) / inv);
      t[o + 1] = Math.round((g * a + t[o + 1] * da * (1 - a)) / inv);
      t[o + 2] = Math.round((b * a + t[o + 2] * da * (1 - a)) / inv);
      t[o + 3] = Math.round(na * 255);
    }
    this.dirtyIdx.add(i);
  }
  snapshotTiles(keys: Iterable<string>): Map<string, Uint8ClampedArray> {
    const out = new Map<string, Uint8ClampedArray>();
    for (const k of keys) {
      const [tx, ty] = this.tileIndex(k);
      out.set(k, this.getTile(tx, ty).slice());
    }
    return out;
  }

  restoreTiles(snap: Map<string, Uint8ClampedArray>): string[] {
    const keys: string[] = [];
    for (const [k, data] of snap) {
      const [tx, ty] = this.tileIndex(k);
      this.getTile(tx, ty).set(data);
      this.dirtyIdx.add(this.idx(tx, ty));
      keys.push(k);
    }
    return keys;
  }

  markAllDirty(): void {
    for (let i = 0; i < this.cols * this.rows; i++) this.dirtyIdx.add(i);
  }

  // ---- batch snapshots (undo support) ----
  /** Start recording before-images: each tile is copied once, at first touch. */
  beginBatch(): void { this.batchIdx = new Map(); }

  /** End batch; returns before-images of every tile touched during it (and the touched keys). */
  endBatch(): { before: Map<string, Uint8ClampedArray>; keys: string[] } | null {
    if (!this.batchIdx) return null;
    const before = new Map<string, Uint8ClampedArray>();
    const keys: string[] = [];
    for (const [i, data] of this.batchIdx) {
      const ty = Math.floor(i / this.cols);
      const tx = i - ty * this.cols;
      const k = this.tileKey(tx, ty);
      before.set(k, data);
      keys.push(k);
    }
    this.batchIdx = null;
    return { before, keys };
  }

  takeDirty(): string[] {
    const keys: string[] = [];
    for (const i of this.dirtyIdx) {
      const ty = Math.floor(i / this.cols);
      const tx = i - ty * this.cols;
      keys.push(this.tileKey(tx, ty));
    }
    this.dirtyIdx.clear();
    return keys;
  }

  /** Copy a whole tile into a destination buffer region (compositor helper). */
  copyTilesInto(dst: Uint8ClampedArray, dstWidth: number): void {
    for (let i = 0; i < this.flat.length; i++) {
      const tile = this.flat[i];
      if (!tile) continue;
      const ty = Math.floor(i / this.cols);
      const tx = i - ty * this.cols;
      const x0 = tx * this.tileSize;
      const y0 = ty * this.tileSize;
      const w = Math.min(this.tileSize, this.size.width - x0);
      const h = Math.min(this.tileSize, this.size.height - y0);
      for (let row = 0; row < h; row++) {
        const srcOff = row * this.tileSize * 4;
        const dstOff = ((y0 + row) * dstWidth + x0) * 4;
        dst.set(tile.subarray(srcOff, srcOff + w * 4), dstOff);
      }
    }
  }

  /** PERF-01: nearest-neighbour downsample straight from the tiles into a
   *  small thumbnail buffer — zero big temporary allocations. */
  downsampleInto(dst: Uint8ClampedArray, dstW: number, dstH: number): void {
    for (let y = 0; y < dstH; y++) {
      const sy = Math.min(this.size.height - 1, Math.floor((y + 0.5) * this.size.height / dstH));
      const ty = Math.floor(sy / this.tileSize);
      for (let x = 0; x < dstW; x++) {
        const sx = Math.min(this.size.width - 1, Math.floor((x + 0.5) * this.size.width / dstW));
        const tx = Math.floor(sx / this.tileSize);
        const t = this.flat[this.idx(tx, ty)];
        const o = (y * dstW + x) * 4;
        if (!t) continue; // dst already zero-filled
        const lx = sx - tx * this.tileSize;
        const ly = sy - ty * this.tileSize;
        const s = (ly * this.tileSize + lx) * 4;
        dst[o] = t[s]; dst[o + 1] = t[s + 1]; dst[o + 2] = t[s + 2]; dst[o + 3] = t[s + 3];
      }
    }
  }
}
