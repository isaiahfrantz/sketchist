/** Tiled RGBA raster — the M1 foundation (DESIGN.md §2.2). Straight (non-premultiplied) alpha. */
export interface PageSize { width: number; height: number; }

export class TileGrid {
  readonly tileSize: number;
  readonly cols: number;
  readonly rows: number;
  private tiles = new Map<string, Uint8ClampedArray>();
  private dirty = new Set<string>();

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

  getTile(tx: number, ty: number): Uint8ClampedArray {
    const key = this.tileKey(tx, ty);
    let t = this.tiles.get(key);
    if (!t) {
      t = new Uint8ClampedArray(this.tileSize * this.tileSize * 4);
      this.tiles.set(key, t);
    }
    return t;
  }

  getPixel(x: number, y: number): [number, number, number, number] | null {
    if (!this.inPage(x, y)) return null;
    const [tx, ty] = this.tileCoordsAt(x, y);
    const t = this.tiles.get(this.tileKey(tx, ty));
    if (!t) return [0, 0, 0, 0];
    const lx = x - tx * this.tileSize;
    const ly = y - ty * this.tileSize;
    const i = (ly * this.tileSize + lx) * 4;
    return [t[i], t[i + 1], t[i + 2], t[i + 3]];
  }

  /** Direct pixel write (marks tile dirty). Clipped to page. */
  setPixel(x: number, y: number, r: number, g: number, b: number, a: number): void {
    if (!this.inPage(x, y)) return;
    const [tx, ty] = this.tileCoordsAt(x, y);
    const t = this.getTile(tx, ty);
    const lx = x - tx * this.tileSize;
    const ly = y - ty * this.tileSize;
    const i = (ly * this.tileSize + lx) * 4;
    if (this.batch && !this.batch.has(this.tileKey(tx, ty))) this.batch.set(this.tileKey(tx, ty), t.slice());
    t[i] = r; t[i + 1] = g; t[i + 2] = b; t[i + 3] = a;
    this.dirty.add(this.tileKey(tx, ty));
  }

  snapshotTiles(keys: Iterable<string>): Map<string, Uint8ClampedArray> {
    const out = new Map<string, Uint8ClampedArray>();
    for (const k of keys) out.set(k, this.getTile(...this.tileIndex(k)).slice());
    return out;
  }

  restoreTiles(snap: Map<string, Uint8ClampedArray>): string[] {
    const keys: string[] = [];
    for (const [k, data] of snap) {
      const [tx, ty] = this.tileIndex(k);
      this.getTile(tx, ty).set(data);
      this.dirty.add(k);
      keys.push(k);
    }
    return keys;
  }

  markAllDirty(): void {
    for (let ty = 0; ty < this.rows; ty++)
      for (let tx = 0; tx < this.cols; tx++) this.dirty.add(this.tileKey(tx, ty));
  }

  // ---- batch snapshots (undo support) ----
  private batch: Map<string, Uint8ClampedArray> | null = null;

  /** Start recording before-images: each tile is copied once, at first touch. */
  beginBatch(): void { this.batch = new Map(); }

  /** End batch; returns before-images of every tile touched during it (and the touched keys). */
  endBatch(): { before: Map<string, Uint8ClampedArray>; keys: string[] } | null {
    if (!this.batch) return null;
    const before = this.batch;
    this.batch = null;
    return { before, keys: [...before.keys()] };
  }

  takeDirty(): string[] {
    const keys = [...this.dirty];
    this.dirty.clear();
    return keys;
  }

  /** Copy a whole tile into a destination buffer region (compositor helper). dst stride = rowStride bytes*? in px. */
  copyTilesInto(dst: Uint8ClampedArray, dstWidth: number): void {
    for (const [key, tile] of this.tiles) {
      const [tx, ty] = this.tileIndex(key);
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
}
