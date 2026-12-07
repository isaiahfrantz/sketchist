import {
  Page, CORE_PACK, MemoryStore, PagePersistence,
  type PageStore, type TileCodec, type StylusSample,
} from "@gutterpen/engine";

// ---------- page & viewport ----------
const PAGE_W = 1600, PAGE_H = 2200, TILE = 256, DOC_ID = "m1-sandbox";

const viewC = document.getElementById("view") as HTMLCanvasElement;
const vctx = viewC.getContext("2d")!;
// 1:1 page raster (compositor): dirty tiles are putImageData'd here, then the
// whole page is blitted to the view canvas under the viewport transform.
const pageC = new OffscreenCanvas(PAGE_W, PAGE_H);
const pctx = pageC.getContext("2d")!;

const view = { scale: 0.45, ox: 40, oy: 40 };
let dpr = 1;
function resize() {
  dpr = window.devicePixelRatio || 1;
  viewC.width = Math.round(innerWidth * dpr);
  viewC.height = Math.round((innerHeight - 46) * dpr);
  viewChanged = true;
}
addEventListener("resize", resize);
resize();

function screenToPage(sx: number, sy: number) {
  return { x: (sx - view.ox) / view.scale, y: (sy - view.oy) / view.scale };
}

// ---------- persistence (OPFS with memory fallback) ----------
class OpfsStore implements PageStore {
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

class PngCodec implements TileCodec {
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

// ---------- page + autosave ----------
const dirtyTiles = new Set<string>();
let viewChanged = true;
let saveStatus = "idle";

const page = new Page(
  { width: PAGE_W, height: PAGE_H, tileSize: TILE, tool: "core.pen" },
  { onDirty: (keys) => { for (const k of keys) dirtyTiles.add(k); } },
);

const store: PageStore = (await OpfsStore.create()) ?? new MemoryStore();
const codec = new PngCodec();
const persist = new PagePersistence(
  () => ({ docId: DOC_ID, grid: page.grid }), store, codec,
  { debounceMs: 700, onStatus: (s) => { saveStatus = s; } },
);

// restore last session (crash recovery / relaunch)
let restoredFromDisk = false;
try {
  const loaded = await PagePersistence.load(DOC_ID, store, codec);
  if (loaded) {
    for (let ty = 0; ty < page.grid.rows; ty++)
      for (let tx = 0; tx < page.grid.cols; tx++)
        page.grid.getTile(tx, ty).set(loaded.grid.getTile(tx, ty));
    page.grid.takeDirty();
    restoredFromDisk = true;
  }
} catch (e) { /* start fresh — but surface why */ 
  (window as any).__gpenRestoreError = String((e as Error)?.stack || e);
}

// ---------- toolbar ----------
const statusEl = document.getElementById("status")!;
const toolsEl = document.getElementById("tools")!;
const undoBtn = document.getElementById("undo") as HTMLButtonElement;
const redoBtn = document.getElementById("redo") as HTMLButtonElement;

function selectTool(id: string) {
  page.setTool(id);
  for (const x of toolsEl.querySelectorAll("button")) x.classList.toggle("active", (x as HTMLElement).dataset.tool === id);
}
for (const spec of CORE_PACK) {
  const b = document.createElement("button");
  b.textContent = spec.name;
  b.dataset.tool = spec.id;
  b.onclick = () => selectTool(spec.id);
  toolsEl.appendChild(b);
}
selectTool("core.pen");
undoBtn.onclick = () => page.undo();
redoBtn.onclick = () => page.redo();
(document.getElementById("newpage") as HTMLButtonElement).onclick = async () => {
  for (let ty = 0; ty < page.grid.rows; ty++)
    for (let tx = 0; tx < page.grid.cols; tx++) page.grid.getTile(tx, ty).fill(0);
  page.history.clear();
  page.grid.takeDirty();
  page.grid.markAllDirty();
  const keys = page.grid.takeDirty();
  for (const k of keys) dirtyTiles.add(k);
  persist.markDirty(keys);
  await persist.saveNow();
};

function updateToolbar() {
  undoBtn.disabled = !page.history.canUndo;
  redoBtn.disabled = !page.history.canRedo;
  const t = CORE_PACK.find((s) => s.id === page.tool.id)!;
  statusEl.textContent = `${t.name} · ${Math.round(view.scale * 100)}% · ${saveStatus}`;
}

addEventListener("keydown", (e) => {
  if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "z") {
    e.preventDefault();
    if (e.shiftKey) page.redo(); else page.undo();
  } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "y") {
    e.preventDefault(); page.redo();
  } else if (e.key >= "1" && e.key <= "9") {
    const spec = CORE_PACK[Number(e.key) - 1];
    if (spec) selectTool(spec.id);
  }
});

// ---------- input pipeline ----------
const touches = new Map<number, { x: number; y: number }>();
let drawPointer: number | null = null;
let panStart: { x: number; y: number; ox: number; oy: number } | null = null;
let pinch: { dist: number; scale: number; cx: number; cy: number } | null = null;
let spaceDown = false;
addEventListener("keydown", (e) => { if (e.code === "Space") spaceDown = true; });
addEventListener("keyup", (e) => { if (e.code === "Space") spaceDown = false; });

function toSample(e: PointerEvent): StylusSample {
  const p = screenToPage(e.clientX, e.clientY - 46);
  return {
    x: p.x, y: p.y, t: e.timeStamp, pressure: e.pressure,
    tiltX: e.tiltX, tiltY: e.tiltY,
    pointerType: (e.pointerType || "") as StylusSample["pointerType"],
    buttons: e.buttons, isPrimary: e.isPrimary,
  };
}

viewC.addEventListener("pointerdown", (e) => {
  try { viewC.setPointerCapture(e.pointerId); } catch { /* synthetic */ }
  if (e.pointerType === "touch") {
    touches.set(e.pointerId, { x: e.clientX, y: e.clientY });
    if (touches.size === 2) {
      if (drawPointer !== null) { page.endStroke(); drawPointer = null; }
      const [a, b] = [...touches.values()];
      pinch = { dist: Math.hypot(a.x - b.x, a.y - b.y), scale: view.scale, cx: (a.x + b.x) / 2, cy: (a.y + b.y) / 2 };
    } else if (touches.size === 1) {
      panStart = { x: e.clientX, y: e.clientY, ox: view.ox, oy: view.oy }; // one finger pans
    }
    return; // fingers never draw
  }
  const wantPan = spaceDown || e.button === 1 || (e.button === 0 && e.altKey);
  if (wantPan) { panStart = { x: e.clientX, y: e.clientY, ox: view.ox, oy: view.oy }; return; }
  if (drawPointer === null) {
    drawPointer = e.pointerId;
    page.beginStroke(toSample(e));
  }
}, { passive: false });

viewC.addEventListener("pointermove", (e) => {
  if (e.pointerType === "touch") {
    if (!touches.has(e.pointerId)) return;
    touches.set(e.pointerId, { x: e.clientX, y: e.clientY });
    if (touches.size === 1 && panStart) {
      view.ox = panStart.ox + (e.clientX - panStart.x);
      view.oy = panStart.oy + (e.clientY - panStart.y);
      viewChanged = true;
      return;
    }
    if (touches.size === 2 && pinch) {
      const [a, b] = [...touches.values()];
      const dist = Math.hypot(a.x - b.x, a.y - b.y);
      const cx = (a.x + b.x) / 2, cy = (a.y + b.y) / 2;
      const ns = Math.max(0.05, Math.min(8, (pinch.scale * dist) / pinch.dist));
      const wx = (pinch.cx - view.ox) / view.scale, wy = (pinch.cy - view.oy) / view.scale;
      view.scale = ns;
      view.ox = cx - wx * ns;
      view.oy = cy - wy * ns;
      viewChanged = true;
    }
    return;
  }
  if (panStart) {
    view.ox = panStart.ox + (e.clientX - panStart.x);
    view.oy = panStart.oy + (e.clientY - panStart.y);
    viewChanged = true;
    return;
  }
  if (e.pointerId !== drawPointer) return;
  e.preventDefault();
  const raws: PointerEvent[] = typeof (e as PointerEvent & { getCoalescedEvents?: () => PointerEvent[] }).getCoalescedEvents === "function"
    ? (e as PointerEvent & { getCoalescedEvents: () => PointerEvent[] }).getCoalescedEvents()
    : [e];
  page.appendStroke((raws.length ? raws : [e]).map(toSample));
}, { passive: false });

for (const up of ["pointerup", "pointercancel"] as const) {
  viewC.addEventListener(up, (e: PointerEvent) => {
    touches.delete(e.pointerId);
    if (touches.size < 2) pinch = null;
    if (touches.size === 1) {
      const [t] = [...touches.values()];
      panStart = { x: t.x, y: t.y, ox: view.ox, oy: view.oy };
    }
    if (touches.size === 0 && e.pointerType === "touch") panStart = null;
    if (e.pointerId === drawPointer) { page.endStroke(); drawPointer = null; }
    if (panStart && e.pointerType !== "touch" && e.buttons === 0) panStart = null;
  });
}

viewC.addEventListener("wheel", (e) => {
  e.preventDefault();
  const factor = Math.exp(-e.deltaY * 0.0015);
  const ns = Math.max(0.05, Math.min(8, view.scale * factor));
  const wx = (e.clientX - view.ox) / view.scale, wy = (e.clientY - 46 - view.oy) / view.scale;
  view.scale = ns;
  view.ox = e.clientX - wx * ns;
  view.oy = e.clientY - 46 - wy * ns;
  viewChanged = true;
}, { passive: false });

// ---------- render loop ----------
function drawFrame() {
  if (dirtyTiles.size) {
    const dirty = [...dirtyTiles];
    dirtyTiles.clear();
    for (const key of dirty) {
      const [tx, ty] = page.grid.tileIndex(key);
      pctx.putImageData(
        new ImageData(new Uint8ClampedArray(page.grid.getTile(tx, ty)), TILE, TILE),
        tx * TILE, ty * TILE,
      );
    }
    persist.markDirty(dirty);
  }
  const ctx = vctx;
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, viewC.width / dpr, viewC.height / dpr);
  ctx.setTransform(dpr * view.scale, 0, 0, dpr * view.scale, dpr * view.ox, dpr * view.oy);
  ctx.fillStyle = "#f4f1ea"; // paper
  ctx.fillRect(0, 0, PAGE_W, PAGE_H);
  ctx.drawImage(pageC, 0, 0);
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.strokeStyle = "#39414e";
  ctx.strokeRect(view.ox - 0.5, view.oy - 0.5, PAGE_W * view.scale + 1, PAGE_H * view.scale + 1);
  viewChanged = false;
  updateToolbar();
}
function loop() {
  drawFrame(); // rAF is throttled in hidden tabs; drawFrame stays callable (visibilitychange + E2E)
  requestAnimationFrame(loop);
}
document.addEventListener("visibilitychange", () => { if (!document.hidden) drawFrame(); });

// expose for E2E tests & debugging (documented in dev quickstart)
(window as any).__gpen = { page, view, persist, store, drawFrame, restoredFromDisk };

// First paint. Push restored/initial grid content into dirtyTiles — tile
// buffer copies alone never reach the compositor. Only seed a save when the
// doc is genuinely new (never overwrite a stored doc with a failed restore).
page.grid.markAllDirty();
{
  const allKeys = page.grid.takeDirty();
  for (const k of allKeys) dirtyTiles.add(k);
  if (!restoredFromDisk) persist.markDirty(allKeys);
}
loop();
