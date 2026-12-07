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
  return (await OpfsStore.create()) ?? new MemoryStore();
}
