import { describe, expect, it } from "vitest";
import {
  TileGrid, sprayDab, ribbonDab, stampImageDab, stampDab, renderStrokeDabs,
  getCoreTool, CORE_PACK, registry, compilePack, exportGtoolkit, importGtoolkit,
  manifestFromSpecs, specToManifest, PackError, ToolRegistry,
  StampStore, MemoryStore, Page,
  type StampMask, type StylusSample, type ToolSpec, type ToolPackManifest,
  boundedUnzip,
} from "@gutterpen/engine";
import { zipSync, strToU8 } from "fflate";

const sample = (x: number, y: number, t: number, pressure = 0.7): StylusSample => ({
  x, y, t, pressure, tiltX: 0, tiltY: 0, pointerType: "pen", buttons: 1, isPrimary: true,
});
const strokeSamples = (x0: number, y0: number, x1: number, y1: number, n = 8): StylusSample[] =>
  Array.from({ length: n + 1 }, (_, i) =>
    sample(x0 + ((x1 - x0) * i) / n, y0 + ((y1 - y0) * i) / n, i * 16));

const alphaCount = (grid: TileGrid, w: number, h: number, x0: number, y0: number, x1: number, y1: number): number => {
  const buf = new Uint8ClampedArray(w * h * 4);
  grid.copyTilesInto(buf, w);
  let n = 0;
  for (let y = y0; y < y1; y++) for (let x = x0; x < x1; x++)
    if (buf[(y * w + x) * 4 + 3] > 0) n++;
  return n;
};

describe("sprayDab (airbrush)", () => {
  it("deposits ink inside the disk and nothing outside", () => {
    const grid = new TileGrid({ width: 100, height: 100 }, 64);
    sprayDab(grid, 50, 50, 12, { r: 0, g: 0, b: 0, a: 1 }, 1, 7, 0.5, 60);
    expect(alphaCount(grid, 100, 100, 0, 0, 100, 100)).toBeGreaterThan(20);
    expect(alphaCount(grid, 100, 100, 0, 0, 30, 100)).toBe(0);   // far corner clear
    expect(alphaCount(grid, 100, 100, 70, 0, 100, 100)).toBe(0);
  });
  it("is deterministic for the same position+seed", () => {
    const snap = (seed: number) => {
      const grid = new TileGrid({ width: 64, height: 64 }, 64);
      sprayDab(grid, 32, 32, 10, { r: 255, g: 0, b: 0, a: 1 }, 1, seed, 0.4, 40);
      const buf = new Uint8ClampedArray(64 * 64 * 4);
      grid.copyTilesInto(buf, 64);
      return buf.join(",");
    };
    expect(snap(11)).toBe(snap(11));
    expect(snap(11)).not.toBe(snap(12));
  });
  it("deposits more ink per area near the center than at the rim", () => {
    const grid = new TileGrid({ width: 100, height: 100 }, 64);
    sprayDab(grid, 50, 50, 20, { r: 0, g: 0, b: 0, a: 1 }, 1, 3, 0.8, 800);
    const buf = new Uint8ClampedArray(100 * 100 * 4);
    grid.copyTilesInto(buf, 100);
    // points are uniform over the disk; the falloff is in deposited alpha
    const alphaPerArea = (r0: number, r1: number) => {
      let sum = 0, n = 0;
      for (let y = 0; y < 100; y++) for (let x = 0; x < 100; x++) {
        const d = Math.hypot(x + 0.5 - 50, y + 0.5 - 50);
        if (d >= r0 && d < r1) { sum += buf[(y * 100 + x) * 4 + 3]; n++; }
      }
      return sum / n;
    };
    expect(alphaPerArea(0, 7)).toBeGreaterThan(alphaPerArea(14, 20));
  });
});

describe("ribbonDab (flat brush)", () => {
  it("stretches along the angle", () => {
    const grid = new TileGrid({ width: 200, height: 200 }, 64);
    ribbonDab(grid, 100, 100, 8, 0, { r: 0, g: 0, b: 0, a: 1 }, 1, 3); // horizontal
    const extent = (horizontal: boolean) => {
      const buf = new Uint8ClampedArray(200 * 200 * 4);
      grid.copyTilesInto(buf, 200);
      let lo = 1e9, hi = -1;
      for (let y = 0; y < 200; y++) for (let x = 0; x < 200; x++) {
        if (buf[(y * 200 + x) * 4 + 3] === 0) continue;
        const c = horizontal ? x : y;
        lo = Math.min(lo, c); hi = Math.max(hi, c);
      }
      return hi - lo;
    };
    expect(extent(true)).toBeGreaterThan(extent(false) * 2); // ~3x longer horizontally
  });
  it("follows a rotated angle", () => {
    const grid = new TileGrid({ width: 200, height: 200 }, 64);
    ribbonDab(grid, 100, 100, 6, Math.PI / 2, { r: 0, g: 0, b: 0, a: 1 }, 1, 3); // vertical
    const buf = new Uint8ClampedArray(200 * 200 * 4);
    grid.copyTilesInto(buf, 200);
    let lo = 1e9, hi = -1;
    for (let y = 0; y < 200; y++) for (let x = 0; x < 200; x++) {
      if (buf[(y * 200 + x) * 4 + 3] === 0) continue;
      lo = Math.min(lo, y); hi = Math.max(hi, y);
    }
    expect(hi - lo).toBeGreaterThan(30); // stretched vertically
  });
});

describe("stampImageDab (stamp brush)", () => {
  const solidMask = (w: number, h: number, rgba: [number, number, number, number]): StampMask => {
    const data = new Uint8ClampedArray(w * h * 4);
    for (let i = 0; i < w * h; i++) data.set(rgba, i * 4);
    return { width: w, height: h, data };
  };
  it("blits mask colors scaled to the dab size", () => {
    const grid = new TileGrid({ width: 100, height: 100 }, 64);
    stampImageDab(grid, 50, 50, 10, solidMask(8, 8, [255, 0, 0, 255]), 1);
    const p = grid.getPixel(50, 50)!;
    expect(p[0]).toBeGreaterThan(200); // red dominant at center
    expect(p[3]).toBeGreaterThan(200);
    expect(alphaCount(grid, 100, 100, 0, 0, 30, 100)).toBe(0); // bounded by 2*radius
  });
  it("transparent mask regions deposit nothing", () => {
    const grid = new TileGrid({ width: 100, height: 100 }, 64);
    const mask: StampMask = { width: 4, height: 4, data: new Uint8ClampedArray(4 * 4 * 4) }; // all zero
    stampImageDab(grid, 50, 50, 10, mask, 1);
    expect(alphaCount(grid, 100, 100, 0, 0, 100, 100)).toBe(0);
  });
  it("opacity scales the deposit", () => {
    const grid = new TileGrid({ width: 100, height: 100 }, 64);
    stampImageDab(grid, 50, 50, 8, solidMask(4, 4, [0, 0, 0, 255]), 0.3);
    expect(grid.getPixel(50, 50)![3]).toBeLessThan(120);
  });
});

describe("renderStrokeDabs dispatch (M3 renderers through the stroke pipeline)", () => {
  it("airbrush spec sprays along the stroke", () => {
    const grid = new TileGrid({ width: 200, height: 200 }, 64);
    const n = renderStrokeDabs(grid, getCoreTool("core.airbrush"), strokeSamples(40, 100, 160, 100));
    expect(n).toBeGreaterThan(3);
    expect(alphaCount(grid, 200, 200, 0, 60, 200, 140)).toBeGreaterThan(50);
  });
  it("flat brush spec lays ribbon dabs", () => {
    const grid = new TileGrid({ width: 200, height: 200 }, 64);
    renderStrokeDabs(grid, getCoreTool("core.flatbrush"), strokeSamples(40, 100, 160, 100));
    expect(alphaCount(grid, 200, 200, 0, 60, 200, 140)).toBeGreaterThan(50);
  });
  it("stamp spec uses the provided mask", () => {
    const grid = new TileGrid({ width: 200, height: 200 }, 64);
    const mask: StampMask = { width: 8, height: 8, data: new Uint8ClampedArray(8 * 8 * 4).fill(255) };
    renderStrokeDabs(grid, getCoreTool("core.stamp"), strokeSamples(40, 100, 160, 100), mask);
    expect(alphaCount(grid, 200, 200, 0, 60, 200, 140)).toBeGreaterThan(50);
  });
  it("every core tool renders something (smoke)", () => {
    for (const t of CORE_PACK) {
      if (t.renderer === "fill" || t.renderer === "eraser") continue; // covered separately
      const grid = new TileGrid({ width: 200, height: 200 }, 64);
      // smudge pushes EXISTING ink — an empty grid has nothing to move
      if (t.renderer === "smudge") stampDab(grid, 120, 100, 24, { r: 0, g: 0, b: 0, a: 1 }, 1);
      const mask: StampMask = { width: 4, height: 4, data: new Uint8ClampedArray(4 * 4 * 4).fill(200) };
      renderStrokeDabs(grid, t, strokeSamples(40, 100, 160, 100), mask);
      expect(alphaCount(grid, 200, 200, 0, 0, 200, 200), t.id).toBeGreaterThan(0);
    }
  });
  it("smudge pushes ink along the stroke (centroid shifts with the drag)", () => {
    const grid = new TileGrid({ width: 300, height: 200 }, 64);
    stampDab(grid, 100, 100, 20, { r: 0, g: 0, b: 0, a: 1 }, 1); // dense blob on the left
    const centroidX = () => {
      let n = 0, sx = 0;
      for (let y = 0; y < grid.size.height; y++) {
        for (let x = 0; x < grid.size.width; x++) {
          const p = grid.getPixel(x, y);
          if (p && p[3] > 40) { n++; sx += x; }
        }
      }
      return n ? sx / n : 0;
    };
    const before = centroidX();
    // drag rightwards through the blob
    renderStrokeDabs(grid, getCoreTool("core.smudge"), strokeSamples(80, 100, 160, 100, 60));
    expect(centroidX()).toBeGreaterThan(before + 3);
  });
  it("eraser removes ink from a painted area (destination-out)", () => {
    const grid = new TileGrid({ width: 200, height: 200 }, 64);
    stampDab(grid, 100, 100, 20, { r: 0, g: 0, b: 0, a: 1 }, 1); // base coat
    const before = alphaCount(grid, 200, 200, 0, 0, 200, 200);
    renderStrokeDabs(grid, getCoreTool("core.eraser"), strokeSamples(40, 100, 160, 100));
    const after = alphaCount(grid, 200, 200, 0, 0, 200, 200);
    expect(after).toBeLessThan(before);
  });
  it("core pack has the full M3 set", () => {
    const ids = CORE_PACK.map((t) => t.id);
    for (const id of ["core.pen", "core.pencil", "core.brush", "core.eraser", "core.fill",
      "core.pastel", "core.chalk", "core.flatbrush", "core.airbrush", "core.stamp"])
      expect(ids, id).toContain(id);
  });
});

describe("Page + stamp tool", () => {
  it("strokes with a stamp mask and undoes cleanly", () => {
    const page = new Page({ width: 200, height: 200, tileSize: 64 });
    const mask: StampMask = { width: 8, height: 8, data: new Uint8ClampedArray(8 * 8 * 4).fill(255) };
    page.setStampMask(mask);
    page.useTool(getCoreTool("core.stamp"));
    page.beginStroke(sample(50, 100, 0));
    page.appendStroke(strokeSamples(60, 100, 150, 100).slice(1));
    page.endStroke();
    const before = alphaCount(page.grid, 200, 200, 0, 0, 200, 200);
    expect(before).toBeGreaterThan(50);
    page.undo();
    expect(alphaCount(page.grid, 200, 200, 0, 0, 200, 200)).toBe(0);
    page.redo();
    expect(alphaCount(page.grid, 200, 200, 0, 0, 200, 200)).toBe(before);
  });
});

describe("tool pack manifest + compile", () => {
  const manifest: ToolPackManifest = {
    id: "testpack", name: "Test Pack", version: 1,
    tools: [
      { id: "tp.solid", name: "Solid", renderer: "solid", baseSize: 5, spacing: 0.2 },
      { id: "tp.spray", name: "Spray", renderer: "spray", spray: { flow: 0.2, density: 12 }, dynamics: { size: [0.5, 1], opacity: [0.1, 0.3] } },
      { id: "tp.ribbon", name: "Ribbon", renderer: "ribbon", ribbon: { ratio: 4 } },
      { id: "tp.stamp", name: "Stamp", renderer: "stamp", stamp: { assetId: "leaf" } },
      { id: "tp.fill", name: "Fill", renderer: "fill", fill: { tolerance: 12, contiguous: false } },
    ],
  };
  it("compiles with defaults filled and custom fields preserved", () => {
    const specs = compilePack(manifest);
    expect(specs).toHaveLength(5);
    const solid = specs[0];
    expect(solid.pack).toBe("testpack");
    expect(solid.color).toEqual({ r: 16, g: 16, b: 20 }); // default
    expect(solid.dynamics).toEqual({ size: [0.3, 1], opacity: [0.5, 1] }); // defaults
    expect(specs[1].spray).toEqual({ flow: 0.2, density: 12 });
    expect(specs[1].dynamics.opacity).toEqual([0.1, 0.3]);
    expect(specs[2].ribbon).toEqual({ ratio: 4 });
    expect(specs[3].stamp).toEqual({ assetId: "leaf" });
    expect(specs[4].fillTolerance).toBe(12);
    expect(specs[4].fillContiguous).toBe(false);
  });
  it("rejects malformed manifests", () => {
    expect(() => compilePack({ ...manifest, tools: [] })).toThrow(PackError);
    expect(() => compilePack({ id: "x", name: "x", version: 1, tools: [{ id: "a", name: "a", renderer: "laser" as never }] })).toThrow(/unknown renderer/);
    expect(() => compilePack({ id: "x", name: "x", version: 1, tools: [{ id: "a", name: "a", renderer: "solid" }, { id: "a", name: "b", renderer: "solid" }] })).toThrow(/duplicate/);
    expect(() => compilePack({ id: "x", name: "x", version: 1, tools: [{ id: "a", name: "a", renderer: "solid", baseSize: -3 }] })).toThrow(/baseSize/);
    expect(() => compilePack({ id: "x", name: "x", version: 1, tools: [{ id: "a", name: "a", renderer: "solid", dynamics: { size: [1, 0.5] } }] })).toThrow(/min <= max/);
  });
  it("core specs round-trip through manifest form", () => {
    const m = manifestFromSpecs(CORE_PACK);
    const back = compilePack(m);
    expect(back).toEqual(CORE_PACK);
    expect(specToManifest(getCoreTool("core.airbrush")).spray).toEqual({ flow: 0.3, density: 26 });
  });
});

describe("ToolRegistry", () => {
  it("ships the core pack and manages imported packs", () => {
    expect(registry.packIds()).toContain("core");
    expect(registry.list().length).toBeGreaterThanOrEqual(CORE_PACK.length);
    expect(registry.require("core.pen").renderer).toBe("solid");
    const specs = compilePack({
      id: "p2", name: "P2", version: 1,
      tools: [{ id: "p2.a", name: "A", renderer: "spray" }],
    });
    registry.register(specs);
    expect(registry.get("p2.a")?.pack).toBe("p2");
    expect(registry.packIds()).toContain("p2");
    expect(registry.removePack("p2")).toBe(true);
    expect(registry.get("p2.a")).toBeUndefined();
    // re-import replaces; a collision with an already-registered id throws
    const fresh = new ToolRegistry();
    fresh.register(specs);
    fresh.register(specs); // replace, not duplicate
    expect(fresh.list()).toHaveLength(1);
    expect(() => fresh.register([{ ...specs[0], pack: "p3" }])).toThrow(/already registered/);
  });
});

describe(".gtoolkit file I/O", () => {
  it("round-trips manifest + assets", () => {
    const manifest: ToolPackManifest = {
      id: "rt", name: "RT", version: 1,
      tools: [{ id: "rt.s", name: "S", renderer: "stamp", stamp: { assetId: "leaf" } }],
    };
    const png = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 1, 2, 3]);
    const bytes = exportGtoolkit(manifest, { leaf: png });
    const file = importGtoolkit(bytes);
    expect(file.manifest).toEqual(manifest);
    expect(file.assets.leaf).toEqual(png);
    expect(compilePack(file.manifest)).toHaveLength(1);
  });
  it("rejects bad input", () => {
    expect(() => importGtoolkit(new Uint8Array([1, 2, 3, 4]))).toThrow(/bad zip magic/);
    expect(() => exportGtoolkit({ id: "e", name: "e", version: 1, tools: [{ id: "x", name: "x", renderer: "solid" }] }, { "bad/id": new Uint8Array(1) })).toThrow(PackError);
  });
});

describe("StampStore", () => {
  it("saves, lists, reads back and removes stamps", async () => {
    const store = new MemoryStore();
    const stamps = new StampStore(store);
    expect(await stamps.list()).toEqual([]);
    const png = new Uint8Array([9, 8, 7]);
    await stamps.save({ id: "s1", name: "Leaf", width: 16, height: 16, tileable: false, createdAt: "now" }, png);
    await stamps.save({ id: "s2", name: "Star", width: 8, height: 8, tileable: true, createdAt: "now" }, png);
    const list = await stamps.list();
    expect(list.map((s) => s.name)).toEqual(["Star", "Leaf"]); // newest first
    expect(await stamps.readPng("s1")).toEqual(png);
    expect(await stamps.readPng("nope")).toBeNull();
    await stamps.remove("s1");
    expect((await stamps.list()).map((s) => s.id)).toEqual(["s2"]);
    expect(await stamps.readPng("s1")).toBeNull();
  });
});

describe("SEC-04 pack hardening", () => {
  const okManifest = (over: Partial<ToolPackManifest> = {}): ToolPackManifest => ({
    id: "ext", name: "Ext", version: 1,
    tools: [{ id: "ext.dot", name: "Dot", renderer: "solid" }],
    ...over,
  });
  it("rejects NaN in dynamics ranges and color channels", () => {
    expect(() => compilePack(okManifest({
      tools: [{ id: "e.a", renderer: "solid", dynamics: { size: [NaN, 1] as [number, number] } }],
    }))).toThrow(PackError);
    expect(() => compilePack(okManifest({
      tools: [{ id: "e.b", renderer: "solid", color: { r: NaN, g: 10, b: 10 } }],
    }))).toThrow(/color/);
    expect(() => compilePack(okManifest({
      tools: [{ id: "e.c", renderer: "solid", stamp: { assetId: "ok" }, dynamics: { velocityTaper: [NaN, 0.5] as [number, number] } }],
    }))).toThrow(/velocityTaper/);
  });
  it("rejects unsafe stamp asset ids", () => {
    expect(() => compilePack(okManifest({
      tools: [{ id: "e.d", renderer: "solid", stamp: { assetId: "__proto__" } }],
    }))).toThrow(/assetId/);
    expect(() => compilePack(okManifest({
      tools: [{ id: "e.e", renderer: "solid", stamp: { assetId: "a/b" } }],
    }))).toThrow(/assetId/);
  });
  const zipOf = (files: Record<string, Uint8Array>): Uint8Array => zipSync(files);
  it("rejects external packs claiming the core id or core. prefix", () => {
    const mk = (id: string, toolId: string): Uint8Array => zipOf({
      "manifest.json": strToU8(JSON.stringify({ id, name: id, version: 1, tools: [{ id: toolId, renderer: "solid" }] })),
    });
    expect(() => importGtoolkit(mk("core", "core.x"))).toThrow(/reserved pack id/);
    expect(() => importGtoolkit(mk("ext", "core.x"))).toThrow(/core\./);
    expect(() => importGtoolkit(mk("ext", "ext.ok"))).not.toThrow();
  });
  it("rejects proto / non-png asset entries", () => {
    const manifest = strToU8(JSON.stringify({ id: "ext", name: "Ext", version: 1, tools: [{ id: "ext.dot", renderer: "solid" }] }));
    expect(() => importGtoolkit(zipOf({ "manifest.json": manifest, "assets/__proto__.png": strToU8("x") })))
      .toThrow(/bad asset entry/);
    expect(() => importGtoolkit(zipOf({ "manifest.json": manifest, "assets/foo.txt": strToU8("x") })))
      .toThrow(/bad asset entry/);
  });
  it("boundedUnzip caps expanded bytes and entry count", () => {
    const fat = zipOf({ "big.bin": new Uint8Array(200_000) });
    expect(() => boundedUnzip(fat, 1024, 500, "t")).toThrow(/expands beyond/);
    expect(boundedUnzip(fat, 1_000_000, 500, "t")["big.bin"]).toHaveLength(200_000);
    const many: Record<string, Uint8Array> = {};
    for (let i = 0; i < 501; i++) many[`f${i}`] = strToU8("x");
    expect(() => boundedUnzip(zipOf(many), 10_000_000, 500, "t")).toThrow(/more than 500/);
  });
});
