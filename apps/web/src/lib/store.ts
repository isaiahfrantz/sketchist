import { MemoryStore, type PageStore, type TileCodec } from "@gutterpen/engine";

/** OPFS-backed PageStore + OffscreenCanvas PNG codec (browser side). */
export class OpfsStore implements PageStore {
  readonly id = "opfs";
  constructor(private root: FileSystemDirectoryHandle) {}
  static async create(): Promise<OpfsStore | null> {
    try { return new OpfsStore(await navigator.storage.getDirectory()); }
    catch { return null; }
  }
  private async dir(path: string[], create = true) {
    let h = this.root;
    for (const d of path) h = await h.getDirectoryHandle(d, { create });
    return h;
  }
  async write(path: string, bytes: Uint8Array) {
    const parts = path.split("/");
    const name = parts.pop()!;
    const d = await this.dir(parts);
    const fh = await d.getFileHandle(name, { create: true });
    const w = await (fh as FileSystemFileHandle & { createWritable(): Promise<FileSystemWritableFileStream> }).createWritable();
    await w.write(new Blob([bytes.slice() as BlobPart]));
    await w.close();
  }
  async read(path: string) {
    try {
      const parts = path.split("/");
      const name = parts.pop()!;
      const d = await this.dir(parts, false);
      const fh = await d.getFileHandle(name);
      return new Uint8Array(await (await fh.getFile()).arrayBuffer());
    } catch { return null; }
  }
  async remove(path: string) {
    try {
      const parts = path.split("/");
      const name = parts.pop()!;
      const d = await this.dir(parts, false);
      await d.removeEntry(name);
    } catch { /* missing is fine */ }
  }
  async list(dirPath: string) {
    const out: string[] = [];
    const walk = async (h: FileSystemDirectoryHandle, prefix: string) => {
      for await (const [name, entry] of (h as unknown as { entries(): AsyncIterableIterator<[string, FileSystemHandle]> }).entries()) {
        if (entry.kind === "file") out.push(prefix + name);
        else await walk(entry as FileSystemDirectoryHandle, `${prefix}${name}/`);
      }
    };
    try { await walk(await this.dir(dirPath.split("/").filter(Boolean), false), dirPath); } catch { /* empty */ }
    return out;
  }
}

/**
 * IndexedDB-backed PageStore — the §5.1 fallback for origins where OPFS is
 * unavailable: non-secure contexts (plain http on a LAN IP, e.g. testing the
 * web build from a tablet) expose no `navigator.storage`. Keyed by full path.
 */
export class IdbStore implements PageStore {
  readonly id = "idb";
  private constructor(private db: IDBDatabase) {}
  static async create(): Promise<IdbStore | null> {
    try {
      if (typeof indexedDB === "undefined") return null;
      const db = await new Promise<IDBDatabase>((resolve, reject) => {
        const rq = indexedDB.open("gutterpen-pages", 1);
        rq.onupgradeneeded = () => { rq.result.createObjectStore("pages"); };
        rq.onsuccess = () => resolve(rq.result);
        rq.onerror = () => reject(rq.error);
      });
      return new IdbStore(db);
    } catch { return null; }
  }
  private store(mode: IDBTransactionMode) {
    return this.db.transaction("pages", mode).objectStore("pages");
  }
  async write(path: string, bytes: Uint8Array) {
    await new Promise<void>((resolve, reject) => {
      const rq = this.store("readwrite").put(bytes.slice(), path);
      rq.onsuccess = () => resolve();
      rq.onerror = () => reject(rq.error);
    });
  }
  async read(path: string) {
    return new Promise<Uint8Array | null>((resolve, reject) => {
      const rq = this.store("readonly").get(path);
      rq.onsuccess = () => resolve((rq.result as Uint8Array | undefined) ?? null);
      rq.onerror = () => reject(rq.error);
    });
  }
  async remove(path: string) {
    await new Promise<void>((resolve, reject) => {
      const rq = this.store("readwrite").delete(path);
      rq.onsuccess = () => resolve();
      rq.onerror = () => reject(rq.error);
    });
  }
  async list(dir: string) {
    const prefix = dir.replace(/^\/+|\/+$/g, "");
    return new Promise<string[]>((resolve, reject) => {
      const out: string[] = [];
      const rq = this.store("readonly").getAllKeys();
      rq.onsuccess = () => {
        for (const k of rq.result as string[]) {
          if (!prefix || k === prefix || k.startsWith(`${prefix}/`)) out.push(k);
        }
        resolve(out);
      };
      rq.onerror = () => reject(rq.error);
    });
  }
}

export class PngCodec implements TileCodec {
  async encode(data: Uint8ClampedArray, width: number, height: number) {
    const c = new OffscreenCanvas(width, height);
    c.getContext("2d")!.putImageData(new ImageData(new Uint8ClampedArray(data), width, height), 0, 0);
    const blob = await c.convertToBlob({ type: "image/png" });
    return new Uint8Array(await blob.arrayBuffer());
  }
  async decode(bytes: Uint8Array) {
    const bmp = await createImageBitmap(new Blob([bytes.slice() as BlobPart], { type: "image/png" }));
    const w = bmp.width, h = bmp.height; // close() zeroes these — capture first
    const c = new OffscreenCanvas(w, h);
    const ctx = c.getContext("2d")!;
    ctx.drawImage(bmp, 0, 0);
    bmp.close();
    const img = ctx.getImageData(0, 0, w, h);
    return { width: img.width, height: img.height, data: img.data };
  }
}

export async function createStore(): Promise<PageStore> {
  // OPFS (secure contexts) → IndexedDB (any origin, incl. plain-http LAN) → memory.
  return (await OpfsStore.create()) ?? (await IdbStore.create()) ?? new MemoryStore();
}
