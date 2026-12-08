import { describe, expect, it } from "vitest";
import {
  TileGrid, stampDab, floodFill, hash01,
  getCoreTool, samplesToDabs, renderStroke, IncrementalDabber,
  stabilizeSamples, History, makeStrokeCommand,
  MemoryStore, RawTileCodec, PagePersistence, Page,
  type StylusSample,
} from "@gutterpen/engine";

const pen = getCoreTool("core.pen");
const eraser = getCoreTool("core.eraser");
const fill = getCoreTool("core.fill");

const S = (x: number, y: number, pressure = 0.5, t = 0): StylusSample => ({
  x, y, t, pressure, tiltX: 0, tiltY: 0, pointerType: "pen", buttons: 1, isPrimary: true,
});

describe("TileGrid", () => {
  it("maps page coords to tiles", () => {
    const g = new TileGrid({ width: 600, height: 300 }, 256);
    expect(g.cols).toBe(3);
    expect(g.rows).toBe(2);
    expect(g.tileCoordsAt(255, 256)).toEqual([0, 1]);
    expect(g.tileCoordsAt(256, 0)).toEqual([1, 0]);
  });
  it("clips out-of-page writes and reads null", () => {
    const g = new TileGrid({ width: 10, height: 10 }, 4);
    g.setPixel(-1, 5, 1, 2, 3, 4);
    g.setPixel(10, 5, 1, 2, 3, 4);
    expect(g.getPixel(-1, 5)).toBeNull();
    expect(g.getPixel(10, 0)).toBeNull();
    expect(g.getPixel(0, 0)).toEqual([0, 0, 0, 0]);
  });
  it("copyTilesInto assembles tiles into a page buffer", () => {
    const g = new TileGrid({ width: 300, height: 8 }, 256);
    g.setPixel(10, 2, 255, 0, 0, 255);
    g.setPixel(260, 3, 0, 255, 0, 255);
    const page = new Uint8ClampedArray(300 * 8 * 4);
    g.copyTilesInto(page, 300);
    const at = (x: number, y: number) => { const i = (y * 300 + x) * 4; return [page[i], page[i + 1], page[i + 2], page[i + 3]]; };
    expect(at(10, 2)).toEqual([255, 0, 0, 255]);
    expect(at(260, 3)).toEqual([0, 255, 0, 255]);
  });
});

describe("stampDab", () => {
  it("paints a solid core", () => {
    const g = new TileGrid({ width: 64, height: 64 }, 16);
    stampDab(g, 32, 32, 6, { r: 200, g: 10, b: 10, a: 1 }, 1);
    expect(g.getPixel(32, 32)).toEqual([200, 10, 10, 255]);
    expect(g.getPixel(48, 48)).toEqual([0, 0, 0, 0]);
  });
  it("source-over blends semi-transparent dabs", () => {
    const g = new TileGrid({ width: 32, height: 32 }, 32);
    stampDab(g, 16, 16, 8, { r: 255, g: 0, b: 0, a: 0.5 }, 1);
    const p = g.getPixel(16, 16)!;
    expect(p[0]).toBe(255);
    expect(p[3]).toBeGreaterThanOrEqual(120); // ~half alpha
    expect(p[3]).toBeLessThan(140);
    // second pass deepens alpha toward 1, color stays
    stampDab(g, 16, 16, 8, { r: 255, g: 0, b: 0, a: 0.5 }, 1);
    const p2 = g.getPixel(16, 16)!;
    expect(p2[3]).toBeGreaterThan(p[3]);
  });
  it("eraser removes alpha (destination-out)", () => {
    const g = new TileGrid({ width: 32, height: 32 }, 32);
    stampDab(g, 16, 16, 10, { r: 0, g: 0, b: 0, a: 1 }, 1);
    stampDab(g, 16, 16, 5, { r: 0, g: 0, b: 0, a: 1 }, 1, "eraser");
    expect(g.getPixel(16, 16)![3]).toBe(0);
    expect(g.getPixel(22, 16)![3]).toBeGreaterThanOrEqual(250); // near-full core, outside eraser radius
  });
  it("hash01 is deterministic and in range", () => {
    expect(hash01(3, 4, 7)).toBe(hash01(3, 4, 7));
    for (const [x, y] of [[0, 0], [17, 23], [9999, 1]]) expect(hash01(x, y, 1)).toBeGreaterThanOrEqual(0);
  });
});

describe("floodFill", () => {
  it("fills a contiguous transparent region, stopping at a wall", () => {
    const g = new TileGrid({ width: 32, height: 16 }, 16);
    for (let y = 0; y < 16; y++) g.setPixel(15, y, 0, 0, 0, 255); // wall column
    const n = floodFill(g, 5, 5, { r: 0, g: 0, b: 255, a: 1 }, 32);
    expect(g.getPixel(5, 5)).toEqual([0, 0, 255, 255]);
    expect(g.getPixel(20, 5)).toEqual([0, 0, 0, 0]); // right of wall untouched
    expect(n).toBe(15 * 16);
  });
  it("tolerance: fills similar colors", () => {
    const g = new TileGrid({ width: 8, height: 8 }, 8);
    for (let y = 0; y < 8; y++) for (let x = 0; x < 8; x++) g.setPixel(x, y, 10, 12, 9, 255);
    const n = floodFill(g, 4, 4, { r: 0, g: 255, b: 0, a: 1 }, 20);
    expect(n).toBe(64);
    expect(g.getPixel(0, 0)).toEqual([0, 255, 0, 255]);
  });
  it("narrow tolerance from a colored seed stops at transparency", () => {
    const g = new TileGrid({ width: 4, height: 4 }, 4);
    g.setPixel(1, 1, 255, 0, 0, 255);
    // seed on the red pixel: transparent neighbors differ in alpha => only seed fills
    expect(floodFill(g, 1, 1, { r: 0, g: 0, b: 0, a: 1 }, 8)).toBe(1);
  });
  it("region clip: fill never crosses the region boundary (cell binding)", () => {
    const g = new TileGrid({ width: 32, height: 16 }, 16);
    // region = x < 16; flood from inside must stop at the region edge
    const n = floodFill(g, 5, 5, { r: 0, g: 0, b: 255, a: 1 }, 32, true, (x) => x < 16);
    expect(g.getPixel(5, 5)).toEqual([0, 0, 255, 255]);
    expect(g.getPixel(15, 5)).toEqual([0, 0, 255, 255]); // last pixel inside
    expect(g.getPixel(16, 5)).toEqual([0, 0, 0, 0]);     // outside untouched
    expect(n).toBe(16 * 16);
  });
  it("region clip: seed outside the region fills nothing", () => {
    const g = new TileGrid({ width: 32, height: 16 }, 16);
    const n = floodFill(g, 20, 5, { r: 0, g: 0, b: 255, a: 1 }, 32, true, (x) => x < 16);
    expect(n).toBe(0);
    expect(g.getPixel(20, 5)).toEqual([0, 0, 0, 0]);
  });
  it("region clip also applies to the global (non-contiguous) fill", () => {
    const g = new TileGrid({ width: 16, height: 8 }, 8);
    for (let y = 0; y < 8; y++) for (let x = 0; x < 16; x++) g.setPixel(x, y, 10, 10, 10, 255);
    const n = floodFill(g, 2, 2, { r: 255, g: 0, b: 0, a: 1 }, 8, false, (x) => x < 8);
    expect(n).toBe(8 * 8);
    expect(g.getPixel(3, 3)).toEqual([255, 0, 0, 255]);
    expect(g.getPixel(10, 3)).toEqual([10, 10, 10, 255]); // outside region untouched
  });
  it("no region: behavior unchanged (whole grid)", () => {
    const g = new TileGrid({ width: 8, height: 8 }, 8);
    const n = floodFill(g, 0, 0, { r: 0, g: 0, b: 255, a: 1 }, 32, true, null);
    expect(n).toBe(64);
  });
});

describe("dab interpolation", () => {
  it("produces ~length/spacing dabs along a line", () => {
    const spec = { ...pen, baseSize: 10, spacing: 0.5 }; // spacing 10px
    const samples = [S(0, 0, 1), S(100, 0, 1, 50)];
    const dabs = samplesToDabs(spec, samples);
    expect(dabs.length).toBeGreaterThanOrEqual(10);
    expect(dabs.length).toBeLessThanOrEqual(13); // + first & final cap
  });
  it("incremental dabbing total ≈ whole-stroke dabbing (minus final cap)", () => {
    const spec = { ...pen, baseSize: 8, spacing: 0.5 };
    const samples = Array.from({ length: 30 }, (_, i) => S(i * 4, Math.sin(i) * 10, 0.7, i * 8));
    const whole = samplesToDabs(spec, samples, false).length;
    const d = new IncrementalDabber(spec);
    let n = 0;
    for (const s of samples) n += d.push(s).length;
    expect(Math.abs(n - whole)).toBeLessThanOrEqual(1);
  });
  it("pressure maps monotonically to size", () => {
    const spec = { ...pen, dynamics: { size: [0.2, 1] as [number, number], opacity: [0.5, 1] as [number, number] } };
    const lo = samplesToDabs(spec, [S(0, 0, 0.1, 0), S(50, 0, 0.1, 10)]);
    const hi = samplesToDabs(spec, [S(0, 0, 1, 0), S(50, 0, 1, 10)]);
    expect(hi[1].radius).toBeGreaterThan(lo[1].radius);
  });
  it("velocity taper shrinks fast strokes", () => {
    const spec = { ...pen, dynamics: { size: [1, 1] as [number, number], opacity: [1, 1] as [number, number], velocityTaper: [2, 0.5] as [number, number] } };
    const slow = samplesToDabs(spec, [S(0, 0, 1, 0), S(10, 0, 1, 25)]); // 0.4 px/ms
    const fast = samplesToDabs(spec, [S(0, 0, 1, 0), S(200, 0, 1, 25)]); // 8 px/ms
    expect(fast[fast.length - 1].radius).toBeLessThan(slow[slow.length - 1].radius);
  });
});

describe("stabilizer", () => {
  it("amount 0 passes through", () => {
    const out = stabilizeSamples([S(0, 0), S(100, 50), S(200, 100)], 0);
    expect(out[2].x).toBe(200);
  });
  it("high smoothing damps wobble on slow strokes", () => {
    const wob = [0, 10, 0, 10, 0, 10, 0, 10].map((x, i) => S(x, 50, 0.8, i * 8));
    const out = stabilizeSamples(wob, 0.9);
    const late = out.slice(4).map((s) => s.x);
    const spread = Math.max(...late) - Math.min(...late);
    expect(spread).toBeLessThan(10); // wobble attenuated
    expect(spread).toBeGreaterThan(0);
  });
});

describe("undo history", () => {
  it("stroke -> undo -> redo round-trips pixels", () => {
    const page = new Page({ width: 64, height: 64, tileSize: 32 });
    page.beginStroke(S(10, 10, 1));
    page.appendStroke(Array.from({ length: 20 }, (_, i) => S(10 + i * 2, 10, 1, i)));
    page.endStroke();
    const inked = page.grid.getPixel(20, 10)![3];
    expect(inked).toBeGreaterThan(0);
    expect(page.history.canUndo).toBe(true);

    expect(page.undo().length).toBeGreaterThan(0);
    expect(page.grid.getPixel(20, 10)![3]).toBe(0);

    const redoKeys = page.redo();
    expect(redoKeys.length).toBeGreaterThan(0); // compositor must be told what changed
    expect(page.grid.getPixel(20, 10)![3]).toBeCloseTo(inked, 0);
  });
  it("new push clears redo branch", () => {
    const page = new Page({ width: 32, height: 32, tileSize: 32 });
    page.beginStroke(S(5, 5, 1)); page.appendStroke([S(6, 5, 1, 1)]); page.endStroke();
    page.undo();
    expect(page.history.canRedo).toBe(true);
    page.beginStroke(S(20, 20, 1)); page.appendStroke([S(21, 20, 1, 1)]); page.endStroke();
    expect(page.history.canRedo).toBe(false);
  });
  it("cap evicts oldest commands", () => {
    const h = new History(3);
    const g = new TileGrid({ width: 8, height: 8 }, 4);
    for (let i = 0; i < 5; i++) {
      g.beginBatch();
      g.setPixel(i % 8, 0, 1, 2, 3, 255);
      const cmd = makeStrokeCommand(g, "t", () => {});
      if (cmd) h.push(cmd);
    }
    expect(h.depth).toBe(3);
  });
  it("eraser stroke is undoable", () => {
    const page = new Page({ width: 48, height: 48, tileSize: 16 });
    page.beginStroke(S(5, 24, 1)); page.appendStroke(Array.from({ length: 15 }, (_, i) => S(5 + i * 2, 24, 1, i))); page.endStroke();
    page.setTool("core.eraser");
    page.beginStroke(S(10, 24, 1)); page.appendStroke([S(12, 24, 1, 1)]); page.endStroke();
    page.undo(); // undo eraser
    expect(page.grid.getPixel(11, 24)![3]).toBeGreaterThan(0);
  });
  it("fill stroke is undoable", () => {
    const page = new Page({ width: 32, height: 32, tileSize: 16 });
    page.setTool("core.fill");
    page.beginStroke(S(16, 16, 1));
    page.endStroke();
    expect(page.grid.getPixel(16, 16)![3]).toBe(255);
    page.undo();
    expect(page.grid.getPixel(16, 16)![3]).toBe(0);
  });
});

describe("autosave persistence (memory store)", () => {
  it("save -> load reproduces pixels", async () => {
    const store = new MemoryStore();
    const codec = new RawTileCodec();
    let persist: PagePersistence | null = null;
    const page = new Page({ width: 100, height: 64, tileSize: 32 },
      { onDirty: (k) => persist?.markDirty(k) }); // app wiring: dirty -> autosave
    page.beginStroke(S(10, 10, 1));
    page.appendStroke(Array.from({ length: 25 }, (_, i) => S(10 + i * 3, 10 + (i % 3), 1, i)));
    page.endStroke();

    persist = new PagePersistence(() => ({ docId: "m1", grid: page.grid }), store, codec, { debounceMs: 5 });
    page.grid.markAllDirty(); // simulate first full save
    persist.markDirty(page.grid.takeDirty());
    await persist.saveNow();
    expect(store.size).toBeGreaterThan(1); // tiles + meta

    const loaded = await PagePersistence.load("m1", store, codec);
    expect(loaded).not.toBeNull();
    expect(loaded!.meta.width).toBe(100);
    expect(loaded!.grid.getPixel(20, 10)).toEqual(page.grid.getPixel(20, 10));
    // incremental: mark nothing => no-op
    expect(await persist.saveNow()).toBe(true);
  });
  it("debounced save fires once with status transitions", async () => {
    const store = new MemoryStore();
    const statuses: string[] = [];
    const page = new Page({ width: 32, height: 32, tileSize: 32 });
    const p = new PagePersistence(() => ({ docId: "d", grid: page.grid }), store, new RawTileCodec(),
      { debounceMs: 10, onStatus: (s) => statuses.push(s) });
    page.grid.setPixel(1, 1, 9, 9, 9, 255);
    p.markDirty(["0,0"]);
    expect(p.lastStatus).toBe("pending");
    await new Promise((r) => setTimeout(r, 30));
    expect(statuses).toContain("saved");
    expect(await store.read("docs/d/meta.json")).not.toBeNull();
  });
  it("queued tiles are snapshotted at markDirty time (not save time)", async () => {
    const store = new MemoryStore();
    const codec = new RawTileCodec();
    const { TileGrid } = await import("@gutterpen/engine");
    const grid = new TileGrid({ width: 32, height: 32, }, 32);
    const p = new PagePersistence(() => ({ docId: "v", grid }), store, codec, { debounceMs: 1000 });
    grid.setPixel(5, 5, 111, 22, 33, 255);
    p.markDirty(["0,0"]);          // snapshot now...
    grid.getTile(0, 0).fill(0);    // ...then the buffer is reused/cleared
    await p.saveNow();
    const loaded = await PagePersistence.load("v", store, codec);
    expect(loaded!.grid.getPixel(5, 5)).toEqual([111, 22, 33, 255]); // saved version = queued version
  });
});

describe("Page live drawing", () => {
  it("live append renders incrementally and reports dirty tiles", () => {
    const dirty: string[][] = [];
    const page = new Page({ width: 128, height: 64, tileSize: 32 }, { onDirty: (k) => dirty.push(k) });
    page.beginStroke(S(8, 32, 1));
    expect(dirty.length).toBeGreaterThan(0);
    page.appendStroke(Array.from({ length: 30 }, (_, i) => S(8 + i * 4, 32, 1, i))); // crosses tiles
    expect(dirty.flat()).toContain("1,1");
    expect(dirty.flat()).toContain("2,1");
    page.endStroke();
    expect(page.history.depth).toBe(1);
  });
  it("nested beginStroke closes the previous one", () => {
    const page = new Page({ width: 32, height: 32, tileSize: 32 });
    page.beginStroke(S(5, 5, 1));
    page.beginStroke(S(20, 20, 1));
    page.endStroke();
    expect(page.history.depth).toBe(2);
  });
});

describe("PagePersistence.load — tile enumeration", () => {
  it("skips meta keys with no tile file (list-based fast path)", async () => {
    const store = new MemoryStore();
    const codec = new RawTileCodec();
    const grid = new TileGrid({ width: 512, height: 512 }, 256);
    stampDab(grid, 100, 100, 10, { r: 0, g: 0, b: 0, a: 1 }, 1);
    const persist = new PagePersistence(() => ({ docId: "d1", grid }), store, codec, { debounceMs: 10 });
    persist.markDirty(grid.takeDirty());
    await persist.saveNow();
    // simulate a meta that lists keys with no files (the historical format quirk)
    const metaRaw = await store.read("docs/d1/meta.json");
    const meta = JSON.parse(new TextDecoder().decode(metaRaw!));
    meta.tileKeys = [...meta.tileKeys, "9,9", "8,8"];
    await store.write("docs/d1/meta.json", new TextEncoder().encode(JSON.stringify(meta)));
    const loaded = await PagePersistence.load("d1", store, codec);
    expect(loaded).not.toBeNull();
    expect(loaded!.grid.getPixel(100, 100)![3]).toBeGreaterThan(0); // ink survived
    expect(loaded!.grid.getPixel(400, 400)).toEqual([0, 0, 0, 0]); // untouched stays empty
  });
});
