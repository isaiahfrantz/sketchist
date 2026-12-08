import type { StylusSample } from "../input/types.js";

/**
 * Tool pack architecture (DESIGN.md §4.2): a tool is a declarative manifest;
 * the engine has exactly four dab renderers. Shipped tools are data, not code —
 * third-party packs use the same schema.
 */
export type DabRenderer = "solid" | "textured" | "eraser" | "fill" | "spray" | "ribbon" | "stamp" | "smudge";

export interface DynamicsMapping {
  /** value = min + (max-min)*input */
  size: [number, number];        // multiplier on baseSize
  opacity: [number, number];
  /** optional: reduce size at high velocity (fast stroke taper) */
  velocityTaper?: [number, number]; // [px/ms that starts tapering, min multiplier]
}

export interface ToolSpec {
  id: string;
  name: string;
  pack: string;                 // tool-pack id ("core" ships in-app)
  renderer: DabRenderer;
  color: { r: number; g: number; b: number };
  baseSize: number;             // px radius at full pressure
  spacing: number;              // px between dabs (fraction of diameter if < 1)
  textureJitter?: number;       // 0..1 skip-probability of dabs (pencil/pastel grain)
  dynamics: DynamicsMapping;
  smoothing?: number;           // 0..0.95 streamline default
  fillTolerance?: number;
  fillContiguous?: boolean;
  /** spray (airbrush) parameters */
  spray?: { flow: number; density: number };
  /** ribbon (flat brush) parameters */
  ribbon?: { ratio: number };
  /** stamp brush: asset the mask comes from (app resolves + feeds Page.setStampMask) */
  stamp?: { assetId?: string };
}

/** Pressure + (optional) velocity -> size multiplier. */
export function sizeFor(spec: ToolSpec, pressure: number, velocityPxMs: number): number {
  const [smin, smax] = spec.dynamics.size;
  const p = Math.max(0, Math.min(1, pressure === 0.5 ? 0.5 : pressure)); // sentinel passes as mid
  let m = smin + (smax - smin) * p;
  const vt = spec.dynamics.velocityTaper;
  if (vt) {
    const [start, min] = vt;
    if (velocityPxMs > start) {
      const over = Math.min(1, (velocityPxMs - start) / start);
      m = Math.max(min, m * (1 - 0.5 * over));
    }
  }
  return m;
}

export function opacityFor(spec: ToolSpec, pressure: number): number {
  const [omin, omax] = spec.dynamics.opacity;
  return omin + (omax - omin) * Math.max(0, Math.min(1, pressure));
}

/** spacing in px for a dab sequence */
export function spacingFor(spec: ToolSpec): number {
  const diam = spec.baseSize * 2;
  return spec.spacing < 1 ? Math.max(1, diam * spec.spacing) : spec.spacing;
}

// ---------- core pack ----------
const dyn = (smin: number, smax: number, omin: number, omax: number, vt?: [number, number]): DynamicsMapping =>
  ({ size: [smin, smax], opacity: [omin, omax], ...(vt ? { velocityTaper: vt } : {}) });

export const CORE_PACK: ToolSpec[] = [
  {
    id: "core.pen", name: "Ink Pen", pack: "core", renderer: "solid",
    color: { r: 16, g: 16, b: 20 }, baseSize: 7, spacing: 0.18,
    dynamics: dyn(0.15, 1, 0.7, 1, [6, 0.55]), smoothing: 0.35,
  },
  {
    id: "core.pencil", name: "Pencil", pack: "core", renderer: "textured",
    color: { r: 60, g: 58, b: 55 }, baseSize: 4, spacing: 0.35, textureJitter: 0.45,
    dynamics: dyn(0.3, 1, 0.25, 0.75), smoothing: 0.25,
  },
  {
    id: "core.brush", name: "Soft Brush", pack: "core", renderer: "solid",
    color: { r: 210, g: 70, b: 60 }, baseSize: 18, spacing: 0.12,
    dynamics: dyn(0.2, 1, 0.08, 0.4), smoothing: 0.5,
  },
  {
    id: "core.eraser", name: "Eraser", pack: "core", renderer: "eraser",
    color: { r: 0, g: 0, b: 0 }, baseSize: 12, spacing: 0.15,
    dynamics: dyn(0.5, 1, 0.9, 1), smoothing: 0.2,
  },
  {
    id: "core.fill", name: "Fill Bucket", pack: "core", renderer: "fill",
    color: { r: 120, g: 180, b: 230 }, baseSize: 0, spacing: 1,
    dynamics: dyn(1, 1, 1, 1), fillTolerance: 32, fillContiguous: true,
  },
  {
    id: "core.pastel", name: "Pastel", pack: "core", renderer: "textured",
    color: { r: 88, g: 82, b: 96 }, baseSize: 10, spacing: 0.3, textureJitter: 0.55,
    dynamics: dyn(0.35, 1, 0.18, 0.5), smoothing: 0.3,
  },
  {
    id: "core.chalk", name: "Chalk", pack: "core", renderer: "textured",
    color: { r: 235, g: 232, b: 226 }, baseSize: 8, spacing: 0.28, textureJitter: 0.68,
    dynamics: dyn(0.4, 1, 0.22, 0.6, [8, 0.6]), smoothing: 0.25,
  },
  {
    id: "core.flatbrush", name: "Flat Brush", pack: "core", renderer: "ribbon",
    color: { r: 40, g: 90, b: 160 }, baseSize: 9, spacing: 0.14,
    dynamics: dyn(0.3, 1, 0.4, 0.9), smoothing: 0.4, ribbon: { ratio: 2.6 },
  },
  {
    id: "core.airbrush", name: "Airbrush", pack: "core", renderer: "spray",
    color: { r: 200, g: 60, b: 90 }, baseSize: 16, spacing: 0.1,
    dynamics: dyn(0.4, 1, 0.3, 1), smoothing: 0.45, spray: { flow: 0.3, density: 26 },
  },
  {
    id: "core.stamp", name: "Stamp", pack: "core", renderer: "stamp",
    color: { r: 30, g: 30, b: 34 }, baseSize: 14, spacing: 0.9,
    dynamics: dyn(0.6, 1, 0.7, 1), smoothing: 0.1, stamp: {},
  },
  {
    // GIMP's smudge: pushes existing pixels along the stroke (§6.37)
    id: "core.smudge", name: "Smudge", pack: "core", renderer: "smudge",
    color: { r: 30, g: 30, b: 34 }, baseSize: 18, spacing: 0.12,
    dynamics: dyn(0.2, 1, 0.2, 1), smoothing: 0.3,
  },
  {
    // Magic select (GIMP fuzzy select / wand): not a paint tool — CanvasView
    // intercepts its pointerdowns and turns the clicked shape's perimeter into
    // the selection; the renderer never runs (§6.37)
    id: "core.magic", name: "Magic Select", pack: "core", renderer: "solid",
    color: { r: 30, g: 30, b: 34 }, baseSize: 8, spacing: 1,
    dynamics: dyn(0, 1, 0, 1), smoothing: 0,
  },
];

export function getCoreTool(id: string): ToolSpec {
  const t = CORE_PACK.find((t) => t.id === id);
  if (!t) throw new Error(`unknown core tool: ${id}`);
  return t;
}
