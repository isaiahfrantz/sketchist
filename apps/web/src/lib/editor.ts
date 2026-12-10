/**
 * Editor document state — the single mutable model behind the React shell.
 * React re-renders chrome only; the canvas compositor reads this directly
 * (DESIGN §2.2: React never touches per-frame draw code).
 */
import {
  Page, TileGrid, PagePersistence, getTemplate, makeCell, newCellId,
  LibraryStore, TemplateStore, pageDocId, cellDocId, readJson, writeJson,
  CORE_PACK, type BookFile, type PageVector, type PageStore, type TileCodec, type UserTemplate,
} from "@gutterpen/engine";
import type { Cell, CellShape } from "@gutterpen/engine";
import type { TopObject } from "@gutterpen/engine";
import type { SelMask } from "@gutterpen/engine";

export const PAGE_W = 1600, PAGE_H = 2200, TILE = 256;

/** Default inter-cell gap in page px + its library-wide config path (§6.33):
 *  0 = shared border; the value is remembered in settings/cells.json and
 *  resettable from the configuration page. */
export const DEFAULT_CELL_GAP = 10;
export const CELLS_CONFIG = "settings/cells.json";

export interface Surface {
  kind: "page" | "cell";
  pageId: string;
  cellId?: string;
  title: string;
  docId: string;
  page: Page;
  persist: PagePersistence;
}

export type Mode = "draw" | "cells" | "letter" | "select";

export interface EditorHooks {
  onSurfacesChanged?(): void;
  onPageSceneChanged?(): void;
  onStatus?(s: string): void;
}

let seq = 0;
const newPageId = () => `p-${Date.now().toString(36)}-${(seq++).toString(36)}`;

/** Everything the editor owns for one open book. */
export class BookEditor {
  book!: BookFile;
  /** raster surfaces by docId (lazy: created on first open) */
  readonly surfaces = new Map<string, Surface>();
  activeDocId = "";
  mode: Mode = "draw";
  /** effective inter-cell gap (library setting, loaded on mount; §6.33) */
  cellGap = DEFAULT_CELL_GAP;
  /** selected cell in cells mode */
  selectedCellId: string | null = null;
  /** selected top object (balloon/text) in letter mode */
  selectedObjectId: string | null = null;
  /** rect selection in select mode (clipboard ops; page coords) */
  selectionRect: { x: number; y: number; w: number; h: number } | null = null;
  /** magic-select perimeter (page coords); copy/cut target (§6.37) */
  selectionShape: CellShape | null = null;
  /** content-aware magic-select mask (§6.38): the drawn ink under the wand
   *  click; effects/copy/delete operate on it */
  selectionMask: SelMask | null = null;
  saveStatus = "idle";

  // ---------- vector undo (DESIGN §3.4): snapshot commands for cell/letter
  // edits; raster strokes keep their own tile-diff History. Merged per gesture:
  // same pageId + label within MERGE_MS replaces the command's after-state. ----------
  private static MERGE_MS = 800;
  private static MAX_VECTOR = 80;
  private vecUndo: { pageId: string; label: string; before: string; after: string; at: number }[] = [];
  private vecRedo: { pageId: string; label: string; before: string; after: string; at: number }[] = [];

  /** Record a vector edit (cells or objects of one page). `after` = new scene JSON. */
  commitVector(pageId: string, label: string, before: unknown, after: unknown): void {
    const beforeJson = JSON.stringify(before);
    const afterJson = JSON.stringify(after);
    if (beforeJson === afterJson) return; // no-op edits don't stack
    const now = Date.now();
    const top = this.vecUndo[this.vecUndo.length - 1];
    if (top && top.pageId === pageId && top.label === label && now - top.at < BookEditor.MERGE_MS) {
      top.after = afterJson; // merged drag / slider: one undo step
      top.at = now;
      return;
    }
    this.vecUndo.push({ pageId, label, before: beforeJson, after: afterJson, at: now });
    if (this.vecUndo.length > BookEditor.MAX_VECTOR) this.vecUndo.shift();
    this.vecRedo.length = 0;
  }
  get canUndoVector(): boolean { return this.vecUndo.length > 0; }
  get canRedoVector(): boolean { return this.vecRedo.length > 0; }
  undoVector(): string | null {
    const cmd = this.vecUndo.pop();
    if (!cmd) return null;
    this.applyScene(cmd.pageId, cmd.before);
    this.vecRedo.push(cmd);
    if (this.vecRedo.length > BookEditor.MAX_VECTOR) this.vecRedo.shift();
    return cmd.label;
  }
  redoVector(): string | null {
    const cmd = this.vecRedo.pop();
    if (!cmd) return null;
    this.applyScene(cmd.pageId, cmd.after);
    this.vecUndo.push(cmd);
    return cmd.label;
  }
  private applyScene(pageId: string, json: string): void {
    const scene = JSON.parse(json) as { cells: Cell[]; objects: TopObject[] };
    const v = this.pageVector(pageId);
    v.cells = scene.cells;
    v.objects = scene.objects;
    this.hooks.onPageSceneChanged?.();
    void this.saveBook();
  }

  private constructor(
    readonly store: PageStore,
    readonly codec: TileCodec,
    readonly hooks: EditorHooks = {},
  ) {}

  static async open(bookId: string, store: PageStore, codec: TileCodec, hooks: EditorHooks = {}): Promise<BookEditor> {
    // NEW-05: an unmount-time `void editor.saveAll()` must finish writing
    // before a reopen reads the store, or the load races the flush.
    await lastFlush;
    const ed = new BookEditor(store, codec, hooks);
    const lib = new LibraryStore(store);
    const book = await lib.loadBook(bookId);
    if (!book) throw new Error(`book not found: ${bookId}`);
    ed.book = book;
    if (book.pageOrder.length === 0) await ed.addPage("blank");
    ed.activeDocId = pageDocId(book.meta.id, book.pageOrder[0]);
    await ed.ensureSurface(ed.activeDocId);
    return ed;
  }

  // ---------- pages ----------
  get activePageId(): string {
    const s = this.surfaces.get(this.activeDocId);
    if (s) return s.pageId;
    const id = this.book.pageOrder[0];
    return pageIdFromDoc(this.book.meta.id, id) ?? id;
  }

  pageVector(pageId: string): PageVector {
    let v = this.book.pages[pageId];
    if (!v) {
      v = { id: pageId, background: { kind: "blank" }, cells: [], objects: [] };
      this.book.pages[pageId] = v;
    }
    return v;
  }

  cellsOf(pageId: string): Cell[] {
    return this.pageVector(pageId).cells;
  }

  setCells(pageId: string, cells: Cell[]) {
    this.pageVector(pageId).cells = cells;
    this.hooks.onPageSceneChanged?.();
  }

  /** Top objects (balloons/text) of a page — M4 lettering layer. */
  objectsOf(pageId: string): TopObject[] {
    return this.pageVector(pageId).objects;
  }
  setObjects(pageId: string, objects: TopObject[]) {
    this.pageVector(pageId).objects = objects;
    this.hooks.onPageSceneChanged?.();
  }

  async addPage(templateId: string): Promise<string> {
    const id = newPageId();
    this.book.pageOrder.push(id);
    this.book.pages[id] = {
      id, background: { kind: "template", templateId },
      cells: getTemplate(templateId).make(PAGE_W, PAGE_H), objects: [],
    };
    await this.saveBook();
    this.hooks.onSurfacesChanged?.();
    return id;
  }

  async removePage(pageId: string) {
    if (this.book.pageOrder.length <= 1) return;
    // BUG-13: cancel pending autosaves, purge the page's raster docs and drop
    // its vector-undo entries — otherwise a late debounce timer writes tiles
    // back for a deleted page, and Ctrl+Z resurrects a zombie page
    // (applyScene -> pageVector would re-create book.pages[pageId] without
    // adding it to pageOrder).
    for (const [docId, s] of [...this.surfaces]) {
      if (s.pageId !== pageId) continue;
      s.persist.cancel();
      const inflight = s.persist.inFlight; // BUG-13: finish mid-flight saves first
      if (inflight) await inflight;
      this.dirtyByDoc.delete(docId);
      this.surfaces.delete(docId);
    }
    const docPrefix = `docs/${this.book.meta.id}--${pageId}`;
    for (const p of await this.store.list("")) {
      if (p.startsWith(docPrefix)) await this.store.remove(p);
    }
    this.vecUndo = this.vecUndo.filter((c) => c.pageId !== pageId);
    this.vecRedo = this.vecRedo.filter((c) => c.pageId !== pageId);
    this.book.pageOrder = this.book.pageOrder.filter((p) => p !== pageId);
    delete this.book.pages[pageId];
    for (const [docId, s] of this.surfaces) {
      if (s.pageId === pageId) this.surfaces.delete(docId);
    }
    if (!this.surfaces.has(this.activeDocId)) {
      await this.openPage(this.book.pageOrder[0]);
    }
    await this.saveBook();
    this.hooks.onSurfacesChanged?.();
  }

  async duplicatePage(pageId: string): Promise<string> {
    const src = this.pageVector(pageId);
    const id = newPageId();
    this.book.pages[id] = JSON.parse(JSON.stringify({ ...src, id }));
    // fresh ids so cell canvases don't alias the source page's
    const cells = this.book.pages[id].cells.map((c) => {
      // BUG-19: fresh canvas doc ids too — the old code aliased the source
      // page's cell canvases
      const newId = newCellId();
      return { ...c, id: newId, canvasDocId: `${newId}-canvas` };
    });
    this.book.pages[id].cells = cells;
    const i = this.book.pageOrder.indexOf(pageId);
    this.book.pageOrder.splice(i + 1, 0, id);
    await this.saveBook();
    this.hooks.onSurfacesChanged?.();
    return id;
  }

  async applyTemplate(pageId: string, templateId: string) {
    this.pageVector(pageId).background = { kind: "template", templateId };
    this.setCells(pageId, getTemplate(templateId).make(PAGE_W, PAGE_H));
    await this.saveBook();
  }

  /** Open-request sequence: rapid successive row clicks must land on the
   *  LAST clicked page, not the last one whose load finished (§6.38e). */
  private openSeq = 0;

  async openPage(pageId: string): Promise<boolean> {
    const seq = ++this.openSeq;
    const docId = pageDocId(this.book.meta.id, pageId);
    await this.ensureSurface(docId);
    if (seq !== this.openSeq) return false; // a newer open request took over
    this.activeDocId = docId;
    this.mode = "draw";
    this.selectedCellId = null;
    this.selectedObjectId = null;
    this.hooks.onSurfacesChanged?.();
    return true;
  }

  /** Enter a cell's own canvas (full-size edit mode). */
  async openCellCanvas(pageId: string, cellId: string): Promise<boolean> {
    const seq = ++this.openSeq;
    const docId = cellDocId(this.book.meta.id, pageId, cellId);
    await this.ensureSurface(docId, pageId, cellId);
    if (seq !== this.openSeq) return false;
    this.activeDocId = docId;
    this.hooks.onSurfacesChanged?.();
    return true;
  }

  get surface(): Surface {
    const s = this.surfaces.get(this.activeDocId);
    if (!s) throw new Error("no active surface");
    return s;
  }

  private inFlightSurfaces = new Map<string, Promise<void>>();

  private async ensureSurface(docId: string, pageIdHint?: string, cellIdHint?: string) {
    if (this.surfaces.has(docId)) return;
    // BUG-19.3: two concurrent calls (openPage + openCellCanvas racing) share
    // one load instead of overwriting each other's surface entry
    const inflight = this.inFlightSurfaces.get(docId);
    if (inflight) return inflight;
    const p = this.loadSurface(docId, pageIdHint, cellIdHint)
      .finally(() => { this.inFlightSurfaces.delete(docId); });
    this.inFlightSurfaces.set(docId, p);
    return p;
  }

  private async loadSurface(docId: string, pageIdHint?: string, cellIdHint?: string) {
    const isCell = docId.split("--").length === 3;
    const parts = docId.split("--");
    const pageId = pageIdHint ?? parts[1];
    const cellId = cellIdHint ?? (isCell ? parts[2] : undefined);
    const page = new Page(
      { width: PAGE_W, height: PAGE_H, tileSize: TILE, tool: "core.pen" },
      { onDirty: (keys) => this.onDirty(docId, keys) },
    );
    const persist = new PagePersistence(
      () => ({ docId, grid: page.grid }), this.store, this.codec,
      { debounceMs: 700, onStatus: (s) => { this.saveStatus = s; this.hooks.onStatus?.(s); } },
    );
    // restore (never seed-save over a stored doc — M1 rule)
    let restored = false;
    try {
      const loaded = await PagePersistence.load(docId, this.store, this.codec);
      if (loaded) {
        for (let ty = 0; ty < page.grid.rows; ty++)
          for (let tx = 0; tx < page.grid.cols; tx++)
            page.grid.getTile(tx, ty).set(loaded.grid.getTile(tx, ty));
        page.grid.takeDirty();
        restored = true;
      }
    } catch { /* fresh surface */ }
    const title = isCell
      ? `${pageLabel(this.book, pageId)} · cell`
      : pageLabel(this.book, pageId);
    this.surfaces.set(docId, { kind: isCell ? "cell" : "page", pageId, cellId, title, docId, page, persist });
    void restored;
  }

  private dirtyByDoc = new Map<string, Set<string>>();
  private onDirty(docId: string, keys: string[]) {
    let set = this.dirtyByDoc.get(docId);
    if (!set) this.dirtyByDoc.set(docId, (set = new Set()));
    for (const k of keys) set.add(k);
    // PERF-02: raster edits must wake the demand-driven renderer
    this.notifySurface();
  }

  // ---------- PERF-02: demand-driven rendering ----------
  /** CanvasView (and anyone else) subscribes here to schedule a repaint when
   *  the scene or raster changes without a React version bump. */
  private surfaceSubs = new Set<() => void>();
  subscribeSurface(cb: () => void): () => void {
    this.surfaceSubs.add(cb);
    return () => { this.surfaceSubs.delete(cb); };
  }
  private notifySurface(): void {
    for (const cb of [...this.surfaceSubs]) cb();
  }
  /** External raster edits (clipboard cut/paste) report their tiles here —
   *  same path as stroke dirtying: compositor blit + autosave. */
  noteDirty(docId: string, keys: string[]): void {
    if (keys.length) this.onDirty(docId, keys);
  }

  /** Deep snapshot of a page's vector scene — the `before` side of commitVector. */
  snapshotScene(pageId: string): { cells: unknown[]; objects: unknown[] } {
    return JSON.parse(JSON.stringify({ cells: this.cellsOf(pageId), objects: this.objectsOf(pageId) }));
  }
  /** Compositor calls after blitting: hand tiles to autosave. */
  flushDirty(docId: string): string[] {
    const set = this.dirtyByDoc.get(docId);
    if (!set || !set.size) return [];
    const keys = [...set];
    set.clear();
    this.surfaces.get(docId)?.persist.markDirty(keys);
    return keys;
  }

  // ---------- templates ----------
  async saveAsUserTemplate(name: string): Promise<UserTemplate> {
    const t = new TemplateStore(this.store);
    const tpl: UserTemplate = {
      id: `tpl-${crypto.randomUUID()}`, name, width: PAGE_W, height: PAGE_H,
      cells: JSON.parse(JSON.stringify(this.cellsOf(this.activePageId))), createdAt: new Date().toISOString(),
    };
    await t.save(tpl);
    return tpl;
  }
  async listUserTemplates(): Promise<UserTemplate[]> {
    return new TemplateStore(this.store).list();
  }
  async deleteUserTemplate(id: string) {
    await new TemplateStore(this.store).remove(id);
  }

  // ---------- book persistence ----------
  async saveBook() {
    await new LibraryStore(this.store).saveBook(this.book);
  }
  async saveAll(): Promise<void> {
    lastFlush = this.runSaveAll();
    return lastFlush;
  }

  private async runSaveAll(): Promise<void> {
    // BUG-16: flush in-progress strokes and any undrained dirty tiles first —
    // saveNow() alone skips tiles recorded in dirtyByDoc but not yet blitted
    for (const s of this.surfaces.values()) {
      s.page.endStroke();
      const keys = this.dirtyByDoc.get(s.docId);
      if (keys?.size) {
        s.persist.markDirty([...keys]);
        this.dirtyByDoc.delete(s.docId);
      }
    }
    for (const s of this.surfaces.values()) await s.persist.saveNow();
    await this.saveBook();
  }
}

/** NEW-05: the in-flight unmount flush, awaited by BookEditor.open(). */
let lastFlush: Promise<void> = Promise.resolve();

export function pageLabel(book: BookFile, pageId: string): string {
  const i = book.pageOrder.indexOf(pageId);
  return `Page ${i + 1}`;
}
function pageIdFromDoc(bookId: string, docId: string): string | null {
  return docId.startsWith(bookId + "--") ? docId.slice(bookId.length + 2) : null;
}

// ---------- library helpers used by the bookshelf ----------
export async function createBookWithFirstPage(store: PageStore, title: string, templateId: string): Promise<BookFile> {
  const lib = new LibraryStore(store);
  const book = await lib.createBook(title);
  const pageId = newPageId();
  book.pageOrder = [pageId];
  book.pages[pageId] = {
    id: pageId, background: { kind: "template", templateId },
    cells: getTemplate(templateId).make(PAGE_W, PAGE_H), objects: [],
  };
  book.meta.coverPageId = pageId;
  await lib.saveBook(book);
  return book;
}

export { readJson, writeJson, CORE_PACK };
