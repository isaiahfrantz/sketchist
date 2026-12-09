/**
 * Tool packs (DESIGN.md §4.2): a pack is a declarative manifest (+ optional
 * PNG assets) — shipped tools are data, third-party packs use the same schema.
 * No third-party JS execution in v1; packs compile to ToolSpec and render
 * through the engine's dab renderers.
 *
 * `.gtoolkit` file = zip: `manifest.json` + `assets/<assetId>.png` (optional).
 */
import { zipSync, unzipSync } from "fflate";
import type { DabRenderer, DynamicsMapping, ToolSpec } from "../raster/toolSpec.js";

export class PackError extends Error {}

export interface ToolManifest {
  id: string;
  name: string;
  /** "dabRenderer" in the DESIGN §4.2 wording; the engine field is `renderer` */
  renderer: DabRenderer;
  color?: { r: number; g: number; b: number };
  baseSize?: number;
  spacing?: number;
  textureJitter?: number;
  smoothing?: number;
  dynamics?: {
    size?: [number, number];
    opacity?: [number, number];
    velocityTaper?: [number, number];
  };
  spray?: { flow?: number; density?: number };
  ribbon?: { ratio?: number };
  /** stamp brush: PNG asset id inside the pack (resolved by the app at use time) */
  stamp?: { assetId?: string };
  fill?: { tolerance?: number; contiguous?: boolean };
  /** reserved for future dynamic sources (tilt/azimuth/time); ignored in v1 */
  dynamicsSource?: string[];
}

export interface ToolPackManifest {
  id: string;
  name: string;
  version: number;
  tools: ToolManifest[];
}

const RENDERERS: readonly DabRenderer[] =
  ["solid", "textured", "eraser", "fill", "spray", "ribbon", "stamp", "smudge"];

function num(v: unknown, fallback: number, min: number, max: number, what: string): number {
  if (v === undefined) return fallback;
  if (typeof v !== "number" || !Number.isFinite(v) || v < min || v > max)
    throw new PackError(`${what}: expected number in [${min}, ${max}], got ${JSON.stringify(v)}`);
  return v;
}

function range(v: unknown, fallback: [number, number], what: string): [number, number] {
  if (v === undefined) return fallback;
  if (!Array.isArray(v) || v.length !== 2 ||
      typeof v[0] !== "number" || typeof v[1] !== "number" ||
      !Number.isFinite(v[0]) || !Number.isFinite(v[1]) || v[0] > v[1])
    throw new PackError(`${what}: expected [min, max] with min <= max, got ${JSON.stringify(v)}`);
  return [v[0], v[1]];
}

/** velocityTaper is [startPxMs, minMultiplier] — NOT an ordered pair. */
function taperPair(v: unknown, what: string): [number, number] {
  if (!Array.isArray(v) || v.length !== 2 || typeof v[0] !== "number" || typeof v[1] !== "number" ||
      !Number.isFinite(v[0]) || !Number.isFinite(v[1]) ||
      v[0] <= 0 || v[1] < 0 || v[1] > 1)
    throw new PackError(`${what}: expected [startPxMs > 0, minMultiplier 0..1], got ${JSON.stringify(v)}`);
  return [v[0], v[1]];
}

/** SEC-04: bounded unzip — cap entry count and total expanded bytes before
 *  allocating (zip-bomb DoS guard). fflate consults `filter` per entry from
 *  the central directory, so throwing there happens before decompression. */
export function boundedUnzip(
  bytes: Uint8Array, maxBytes: number, maxEntries: number, what: string,
): Record<string, Uint8Array> {
  let entries = 0;
  let total = 0;
  try {
    return unzipSync(bytes, {
      filter: (f) => {
        if (++entries > maxEntries) throw new PackError(`${what}: zip has more than ${maxEntries} entries`);
        total += f.originalSize ?? 0;
        if (total > maxBytes) throw new PackError(`${what}: zip expands beyond ${maxBytes} bytes`);
        return true;
      },
    });
  } catch (e) {
    if (e instanceof PackError) throw e;
    throw new PackError(`${what}: corrupt zip: ${(e as Error).message}`);
  }
}

/** SEC-04: asset ids and stamp refs are plain file-safe tokens. */
const SAFE_ASSET_ID = /^[A-Za-z0-9_.-]+$/;
const RESERVED_KEYS = new Set(["__proto__", "constructor", "prototype"]);

/** Validate + fill defaults. Throws PackError on anything malformed. */
export function compilePack(manifest: ToolPackManifest): ToolSpec[] {
  if (!manifest || typeof manifest.id !== "string" || !manifest.id)
    throw new PackError("pack requires a non-empty id");
  if (!Array.isArray(manifest.tools) || manifest.tools.length === 0)
    throw new PackError(`pack "${manifest.id}": requires at least one tool`);
  const seen = new Set<string>();
  return manifest.tools.map((t, i) => {
    const where = `pack "${manifest.id}" tool #${i}${t?.id ? ` ("${t.id}")` : ""}`;
    if (!t || typeof t.id !== "string" || !t.id) throw new PackError(`${where}: requires an id`);
    if (seen.has(t.id)) throw new PackError(`${where}: duplicate tool id`);
    seen.add(t.id);
    if (!RENDERERS.includes(t.renderer))
      throw new PackError(`${where}: unknown renderer ${JSON.stringify(t.renderer)}`);
    const dyn: DynamicsMapping = {
      size: range(t.dynamics?.size, [0.3, 1], `${where} dynamics.size`),
      opacity: range(t.dynamics?.opacity, [0.5, 1], `${where} dynamics.opacity`),
      ...(t.dynamics?.velocityTaper ? { velocityTaper: taperPair(t.dynamics.velocityTaper, `${where} dynamics.velocityTaper`) } : {}),
    };
    const color = t.color ?? { r: 16, g: 16, b: 20 };
    for (const [k, v] of Object.entries(color)) {
      // SEC-04: NaN passes typeof + < / > checks, so require finiteness
      if (typeof v !== "number" || !Number.isFinite(v) || v < 0 || v > 255)
        throw new PackError(`${where} color.${k}: expected 0..255`);
    }
    if (t.stamp?.assetId !== undefined &&
        (!SAFE_ASSET_ID.test(t.stamp.assetId) || RESERVED_KEYS.has(t.stamp.assetId)))
      throw new PackError(`${where} stamp.assetId: unsafe id ${JSON.stringify(t.stamp.assetId)}`);
    const spec: ToolSpec = {
      id: t.id,
      name: typeof t.name === "string" && t.name ? t.name : t.id,
      pack: manifest.id,
      renderer: t.renderer,
      color: { r: color.r, g: color.g, b: color.b },
      baseSize: num(t.baseSize, 8, t.renderer === "fill" ? 0 : 0.5, 512, `${where} baseSize`),
      spacing: num(t.spacing, 0.15, 0.01, 64, `${where} spacing`),
      dynamics: dyn,
      ...(t.textureJitter !== undefined
        ? { textureJitter: num(t.textureJitter, 0, 0, 0.95, `${where} textureJitter`) } : {}),
      ...(t.smoothing !== undefined
        ? { smoothing: num(t.smoothing, 0, 0, 0.95, `${where} smoothing`) } : {}),
      ...(t.fill ? {
        fillTolerance: num(t.fill.tolerance, 32, 0, 255, `${where} fill.tolerance`),
        fillContiguous: t.fill.contiguous !== false,
      } : {}),
      ...(t.spray ? {
        spray: {
          flow: num(t.spray.flow, 0.3, 0.01, 1, `${where} spray.flow`),
          density: num(t.spray.density, 24, 1, 512, `${where} spray.density`),
        },
      } : {}),
      ...(t.ribbon ? { ribbon: { ratio: num(t.ribbon.ratio, 2.5, 1, 12, `${where} ribbon.ratio`) } } : {}),
      ...(t.stamp ? { stamp: { ...(t.stamp.assetId ? { assetId: t.stamp.assetId } : {}) } } : {}),
    };
    return spec;
  });
}

/** In-memory tool registry: core pack ships compiled; packs register/import at runtime. */
export class ToolRegistry {
  private byId = new Map<string, ToolSpec>();
  private packs = new Map<string, ToolSpec[]>();

  register(specs: ToolSpec[]): void {
    if (!specs.length) throw new PackError("cannot register an empty pack");
    const packId = specs[0].pack;
    this.removePack(packId); // re-import replaces
    for (const s of specs) {
      if (this.byId.has(s.id)) throw new PackError(`tool id already registered: ${s.id}`);
      this.byId.set(s.id, s);
    }
    this.packs.set(packId, specs);
  }
  get(id: string): ToolSpec | undefined { return this.byId.get(id); }
  require(id: string): ToolSpec {
    const s = this.byId.get(id);
    if (!s) throw new PackError(`unknown tool: ${id}`);
    return s;
  }
  list(): ToolSpec[] { return [...this.byId.values()]; }
  listPack(packId: string): ToolSpec[] { return this.packs.get(packId) ?? []; }
  packIds(): string[] { return [...this.packs.keys()]; }
  removePack(packId: string): boolean {
    const specs = this.packs.get(packId);
    if (!specs) return false;
    for (const s of specs) this.byId.delete(s.id);
    this.packs.delete(packId);
    return true;
  }
}

// ---------- .gtoolkit file I/O (zip; deterministic entry order like .gpen) ----------

const MANIFEST_FILE = "manifest.json";
const ASSET_PREFIX = "assets/";

export interface GtoolkitFile {
  manifest: ToolPackManifest;
  /** assetId -> PNG bytes (keyed without the "assets/" prefix) */
  assets: Record<string, Uint8Array>;
}

/** Serialize a pack (+ optional PNG assets) to .gtoolkit bytes. */
export function exportGtoolkit(manifest: ToolPackManifest, assets: Record<string, Uint8Array> = {}): Uint8Array {
  if (!manifest || !manifest.id) throw new PackError("manifest requires an id");
  const entries: Record<string, Uint8Array> = {
    [MANIFEST_FILE]: new TextEncoder().encode(JSON.stringify(manifest)),
  };
  for (const [assetId, bytes] of Object.entries(assets)) {
    if (!/^[A-Za-z0-9_.-]+$/.test(assetId)) throw new PackError(`bad asset id: ${assetId}`);
    entries[ASSET_PREFIX + assetId + ".png"] = bytes;
  }
  const sorted: Record<string, Uint8Array> = {};
  for (const k of Object.keys(entries).sort()) sorted[k] = entries[k];
  return zipSync(sorted, { level: 6 });
}

/** Parse .gtoolkit bytes. Throws PackError on any structural problem. */
export function importGtoolkit(bytes: Uint8Array): GtoolkitFile {
  if (bytes.length < 4 || bytes[0] !== 0x50 || bytes[1] !== 0x4b)
    throw new PackError("not a .gtoolkit file (bad zip magic)");
  let files: Record<string, Uint8Array>;
  try {
    // SEC-04: bounded unzip (32 MB expanded, 500 entries) before allocating
    files = boundedUnzip(bytes, 32 * 1024 * 1024, 500, "gtoolkit");
  } catch (e) {
    throw new PackError(`corrupt zip: ${(e as Error).message}`);
  }
  const raw = files[MANIFEST_FILE];
  if (!raw) throw new PackError(`missing required file "${MANIFEST_FILE}"`);
  let manifest: ToolPackManifest;
  try {
    manifest = JSON.parse(new TextDecoder().decode(raw)) as ToolPackManifest;
  } catch (e) {
    throw new PackError(`invalid manifest JSON: ${(e as Error).message}`);
  }
  // SEC-04: "core" and the "core." tool prefix belong to the built-in seed
  if (manifest.id === "core")
    throw new PackError("external packs may not use the reserved pack id \"core\"");
  if (Array.isArray(manifest.tools) &&
      manifest.tools.some((t) => typeof t?.id === "string" && t.id.startsWith("core.")))
    throw new PackError("external packs may not define tools with the reserved \"core.\" prefix");
  // compile once here so import fails fast on bad manifests
  compilePack(manifest);
  const assets: Record<string, Uint8Array> = Object.create(null); // proto-safe
  for (const [name, data] of Object.entries(files)) {
    if (!name.startsWith(ASSET_PREFIX)) continue;
    if (!name.endsWith(".png")) throw new PackError(`bad asset entry (not .png): ${name}`);
    const id = name.slice(ASSET_PREFIX.length, -4); // strip "assets/" + ".png"
    if (!id || id.includes("/") || !SAFE_ASSET_ID.test(id) || RESERVED_KEYS.has(id))
      throw new PackError(`bad asset entry: ${name}`);
    assets[id] = data;
  }
  return { manifest, assets };
}

// ---------- the shipped core pack, as a registry seed + exportable manifest ----------

import { CORE_PACK } from "../raster/toolSpec.js";

/** Tool registry seeded with the core pack; apps register imported packs here. */
export const registry = new ToolRegistry();
registry.register(CORE_PACK);

/** Spec -> manifest entry (round-trips through compilePack; used for export). */
export function specToManifest(s: ToolSpec): ToolManifest {
  return {
    id: s.id,
    name: s.name,
    renderer: s.renderer,
    color: { ...s.color },
    baseSize: s.baseSize,
    spacing: s.spacing,
    ...(s.textureJitter !== undefined ? { textureJitter: s.textureJitter } : {}),
    ...(s.smoothing !== undefined ? { smoothing: s.smoothing } : {}),
    dynamics: {
      size: [...s.dynamics.size] as [number, number],
      opacity: [...s.dynamics.opacity] as [number, number],
      ...(s.dynamics.velocityTaper ? { velocityTaper: [...s.dynamics.velocityTaper] as [number, number] } : {}),
    },
    ...(s.spray ? { spray: { ...s.spray } } : {}),
    ...(s.ribbon ? { ribbon: { ...s.ribbon } } : {}),
    ...(s.stamp ? { stamp: { ...s.stamp } } : {}),
    ...(s.fillTolerance !== undefined
      ? { fill: { tolerance: s.fillTolerance, contiguous: s.fillContiguous !== false } } : {}),
  };
}

/** Manifest for a set of specs from one pack (export helper; version 1). */
export function manifestFromSpecs(specs: ToolSpec[]): ToolPackManifest {
  if (!specs.length) throw new PackError("no specs to export");
  return { id: specs[0].pack, name: specs[0].pack, version: 1, tools: specs.map(specToManifest) };
}