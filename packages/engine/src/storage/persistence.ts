/**
 * Persistence plumbing (DOM-free). The app supplies:
 *  - PageStore: OPFS / Capacitor / Electron / memory implementation
 *  - TileCodec: PNG encode/decode (browser OffscreenCanvas in apps; identity in tests)
 */
export interface PageStore {
  id: string;
  write(path: string, bytes: Uint8Array): Promise<void>;
  read(path: string): Promise<Uint8Array | null>;
  remove(path: string): Promise<void>;
  list(dir: string): Promise<string[]>;
}

export interface EncodedTile { width: number; height: number; data: Uint8ClampedArray; }

export interface TileCodec {
  encode(data: Uint8ClampedArray, width: number, height: number): Promise<Uint8Array>;
  decode(bytes: Uint8Array): Promise<EncodedTile>;
}

export interface PageMeta {
  docId: string;
  width: number;
  height: number;
  tileSize: number;
  updatedAt: string;
  tileKeys: string[];
}

/** In-memory store: tests + fallback when OPFS is unavailable. */
export class MemoryStore implements PageStore {
  readonly id = "memory";
  private files = new Map<string, Uint8Array>();
  async write(path: string, bytes: Uint8Array) { this.files.set(path, bytes); }
  async read(path: string) { return this.files.get(path) ?? null; }
  async remove(path: string) { this.files.delete(path); }
  async list(dir: string) { return [...this.files.keys()].filter((k) => k.startsWith(dir)); }
  get size() { return this.files.size; }
}

/** Raw (uncompressed) codec — dependency-free, used in Node tests. */
export class RawTileCodec implements TileCodec {
  async encode(data: Uint8ClampedArray, width: number, height: number): Promise<Uint8Array> {
    const out = new Uint8Array(8 + data.length);
    const view = new DataView(out.buffer);
    view.setUint32(0, width); view.setUint32(4, height);
    out.set(data, 8);
    return out;
  }
  async decode(bytes: Uint8Array): Promise<EncodedTile> {
    const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const width = view.getUint32(0), height = view.getUint32(4);
    return { width, height, data: new Uint8ClampedArray(bytes.slice(8)) };
  }
}

export type SaveStatus = "idle" | "pending" | "saving" | "saved" | "error";

export interface PersistenceOptions {
  debounceMs?: number;
  onStatus?(s: SaveStatus, detail?: string): void;
  now?(): number;
}

/**
 * Debounced, tile-incremental autosave of a TileGrid.
 * Tiles are SNAPSHOTTED when queued (not at save time): the grid buffer is
 * reused by later strokes, so a deferred read would capture the wrong pixels.
 */
export class PagePersistence {
  private pending = new Map<string, Uint8ClampedArray>();
  private timer: ReturnType<typeof setTimeout> | null = null;
  private dirtyMeta = true;
  private status: SaveStatus = "idle";

  constructor(
    private gridKey: () => { docId: string; grid: import("../raster/tileGrid.js").TileGrid },
    private store: PageStore,
    private codec: TileCodec,
    private opts: PersistenceOptions = {},
  ) {}

  get lastStatus(): SaveStatus { return this.status; }

  /** Call with tile keys after each render flush; snapshots those tiles now. */
  markDirty(tileKeys: string[]): void {
    const { grid } = this.gridKey();
    for (const k of tileKeys) {
      const [tx, ty] = grid.tileIndex(k);
      this.pending.set(k, grid.getTile(tx, ty).slice());
    }
    this.dirtyMeta = true;
    this.setStatus("pending");
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => { void this.saveNow(); }, this.opts.debounceMs ?? 700);
  }

  async saveNow(): Promise<boolean> {
    if (this.timer) { clearTimeout(this.timer); this.timer = null; }
    if (this.pending.size === 0 && !this.dirtyMeta) return true;
    const { docId } = this.gridKey();
    this.setStatus("saving");
    try {
      const dir = `docs/${docId}/`;
      const queue = [...this.pending];
      this.pending.clear();
      for (const [key, data] of queue) {
        const bytes = await this.codec.encode(data, this.codecTileSize(docId), this.codecTileSize(docId));
        await this.store.write(`${dir}tiles/${key}.bin`, bytes);
      }
      if (this.dirtyMeta) {
        const { grid } = this.gridKey();
        const allKeys: string[] = [];
        for (let ty = 0; ty < grid.rows; ty++) for (let tx = 0; tx < grid.cols; tx++) allKeys.push(grid.tileKey(tx, ty));
        const meta: PageMeta = {
          docId, width: grid.size.width, height: grid.size.height, tileSize: grid.tileSize,
          updatedAt: new Date().toISOString(), tileKeys: allKeys,
        };
        await this.store.write(`${dir}meta.json`, new TextEncoder().encode(JSON.stringify(meta)));
        this.dirtyMeta = false;
      }
      this.setStatus("saved");
      return true;
    } catch (e) {
      this.setStatus("error", String(e));
      return false;
    }
  }

  private codecTileSize(docId: string): number {
    void docId;
    return this.gridKey().grid.tileSize;
  }

  /** Load a previously saved page into a fresh TileGrid. Returns meta or null. */
  static async load(docId: string, store: PageStore, codec: TileCodec): Promise<{ meta: PageMeta; grid: import("../raster/tileGrid.js").TileGrid } | null> {
    const { TileGrid } = await import("../raster/tileGrid.js");
    const raw = await store.read(`docs/${docId}/meta.json`);
    if (!raw) return null;
    const meta = JSON.parse(new TextDecoder().decode(raw)) as PageMeta;
    const grid = new TileGrid({ width: meta.width, height: meta.height }, meta.tileSize);
    // Enumerate existing tile files ONCE: meta lists every grid key but only
    // written tiles exist, and sequential reads of ~60 missing files dominated
    // load time (5.6s observed in E2E). Fall back to per-key reads if list()
    // is unavailable.
    const tilesPrefix = `docs/${docId}/tiles/`;
    let existing: Set<string> | null = null;
    try {
      const files = await store.list(tilesPrefix);
      existing = new Set(files.map((f) => f.slice(tilesPrefix.length).replace(/\.bin$/, "")));
    } catch { existing = null; }
    for (const key of meta.tileKeys) {
      if (existing && !existing.has(key)) continue;
      const bytes = await store.read(`${tilesPrefix}${key}.bin`);
      if (!bytes) continue;
      const { data } = await codec.decode(bytes);
      const [tx, ty] = grid.tileIndex(key);
      grid.getTile(tx, ty).set(data);
    }
    grid.takeDirty();
    return { meta, grid };
  }

  private setStatus(s: SaveStatus, detail?: string): void {
    this.status = s;
    this.opts.onStatus?.(s, detail);
  }
}
