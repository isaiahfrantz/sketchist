import type { TileGrid } from "./tileGrid.js";
import { stampDab, sprayDab, ribbonDab, stampImageDab, smudgeDab, floodFill, Rgba, type StampMask } from "./dab.js";
import { spacingFor, sizeFor, opacityFor, type ToolSpec } from "./toolSpec.js";
import type { StylusSample } from "../input/types.js";

/** Interpolated dab along a stroke, carrying dynamics at its position. */
export interface Dab { x: number; y: number; radius: number; opacity: number; angle?: number; }

/** Segment interpolation shared by full-stroke and incremental modes. */
class DabWalk {
  last: StylusSample | null = null;
  carry = 0;

  /** Emit dabs covered by advancing from last sample to s. */
  segment(s: StylusSample, out: Dab[], spec: ToolSpec, velocityOf: (p: StylusSample | null, s: StylusSample) => number): void {
    const spacing = spacingFor(spec);
    const angle = Math.atan2(s.y - (this.last?.y ?? s.y), s.x - (this.last?.x ?? s.x));
    const push = (x: number, y: number, p: number, vel: number) =>
      out.push({ x, y, radius: spec.baseSize * sizeFor(spec, p, vel), opacity: opacityFor(spec, p), angle });
    const prev = this.last;
    if (!prev) { this.last = s; return; }
    const vel = velocityOf(prev, s);
    const segLen = Math.hypot(s.x - prev.x, s.y - prev.y);
    if (segLen > 0) {
      let dist = this.carry, t = 0;
      while (dist + spacing <= segLen) {
        t += spacing / segLen;
        const f = Math.min(1, t);
        push(prev.x + (s.x - prev.x) * f, prev.y + (s.y - prev.y) * f,
          prev.pressure + (s.pressure - prev.pressure) * f, vel);
        dist += spacing;
      }
      this.carry = dist - segLen;
    }
    this.last = s;
  }
}

const velocityOf = (p: StylusSample | null, s: StylusSample): number =>
  p && s.t > p.t ? Math.hypot(s.x - p.x, s.y - p.y) / (s.t - p.t) : 0;

/**
 * Live drawing: push raw (stabilized) samples as they arrive; get back the
 * dabs newly covered. Spacing debt carries across events so dab rhythm is
 * identical regardless of event batching.
 */
export class IncrementalDabber {
  private walk = new DabWalk();
  constructor(private spec: ToolSpec) {}
  push(s: StylusSample): Dab[] {
    const out: Dab[] = [];
    if (!this.walk.last) {
      out.push({ x: s.x, y: s.y, radius: specRadius(this.spec, s.pressure, 0), opacity: opacityFor(this.spec, s.pressure) });
    }
    this.walk.segment(s, out, this.spec, velocityOf);
    return out;
  }
}

function specRadius(spec: ToolSpec, p: number, vel: number): number {
  return spec.baseSize * sizeFor(spec, p, vel);
}

/**
 * Pure function: samples (already stabilized, page coords, t in ms) -> dabs.
 * Distance-based spacing along segments; pressure/velocity mapped per tool.
 * Testable without any grid. `final` adds the closing tip dab so strokes
 * aren't clipped at the last spacing boundary.
 */
export function samplesToDabs(spec: ToolSpec, samples: StylusSample[], final = true): Dab[] {
  const dabs: Dab[] = [];
  if (samples.length === 0) return dabs;
  // BUG-19.5: dab 0 carries NO angle — IncrementalDabber (live) cannot know
  // the next sample either, so a leading angle here made redo differ from
  // live for angle-dependent brushes (ribbon/smudge). Both paths now agree.
  dabs.push({ x: samples[0].x, y: samples[0].y, radius: specRadius(spec, samples[0].pressure, 0), opacity: opacityFor(spec, samples[0].pressure) });
  const walk = new DabWalk();
  for (const s of samples) walk.segment(s, dabs, spec, velocityOf);
  if (final) {
    const s = samples[samples.length - 1];
    const prev = samples[samples.length - 2];
    const lastAngle = prev ? Math.atan2(s.y - prev.y, s.x - prev.x) : 0;
    dabs.push({ x: s.x, y: s.y, radius: specRadius(spec, s.pressure, velocityOf(prev ?? null, s)), opacity: opacityFor(spec, s.pressure), angle: lastAngle });
  }
  return dabs;
}

export interface StrokeResult { dabCount: number; tileKeys: string[]; }

/**
 * Renderer dispatch shared by live drawing (Page.dab) and full-stroke
 * rendering. `stampMask` feeds the stamp renderer (null => fallback dot).
 */
export function stampDabFor(
  grid: TileGrid, spec: ToolSpec, d: Dab, color: Rgba, mode: "paint" | "eraser",
  jitter: number, seed: number, stampMask?: StampMask | null,
): void {
  switch (spec.renderer) {
    case "spray":
      sprayDab(grid, d.x, d.y, d.radius, color, d.opacity, seed,
        spec.spray?.flow ?? 0.3, spec.spray?.density ?? 24, mode);
      break;
    case "ribbon":
      ribbonDab(grid, d.x, d.y, d.radius, d.angle ?? 0, color, d.opacity,
        spec.ribbon?.ratio ?? 2.5, mode);
      break;
    case "stamp":
      if (stampMask) stampImageDab(grid, d.x, d.y, d.radius, stampMask, d.opacity, mode);
      else stampDab(grid, d.x, d.y, d.radius, color, d.opacity, mode);
      break;
    case "smudge": {
      // push pixels from behind the dab along the stroke direction (§6.37)
      const a = d.angle ?? 0;
      smudgeDab(grid,
        d.x - Math.cos(a) * d.radius * 1.2, d.y - Math.sin(a) * d.radius * 1.2,
        d.x, d.y, d.radius, d.opacity * 0.9);
      break;
    }
    default:
      stampDab(grid, d.x, d.y, d.radius, color, d.opacity, mode, jitter, seed);
  }
}

/** Render stroke dabs into the grid WITHOUT draining the dirty set (composers/undo can collect keys).
 *  `final=false` reproduces exactly what the live path drew (no closing tip dab) — used by redo. */
export function renderStrokeDabs(
  grid: TileGrid, spec: ToolSpec, samples: StylusSample[], stampMask?: StampMask | null, final = true,
): number {
  const dabs = samplesToDabs(spec, samples, final);
  const color: Rgba = { ...spec.color, a: 1 };
  const jitter = spec.textureJitter ?? 0;
  const mode = spec.renderer === "eraser" ? "eraser" : "paint";
  const seed = spec.id.length * 7919;
  for (const d of dabs) {
    stampDabFor(grid, spec, d, color, mode, jitter, seed, stampMask);
  }
  return dabs.length;
}

/** Apply a completed sample list to the grid (paint/eraser strokes); drains the dirty set. */
export function renderStroke(grid: TileGrid, spec: ToolSpec, samples: StylusSample[], region?: ((x: number, y: number) => boolean) | null): StrokeResult {
  if (spec.renderer === "fill") {
    // fill is single-point: handled by fillAt
    const r = fillAt(grid, spec, samples[0], region);
    return { dabCount: r, tileKeys: grid.takeDirty() };
  }
  const dabCount = renderStrokeDabs(grid, spec, samples);
  return { dabCount, tileKeys: grid.takeDirty() };
}

export function fillAt(grid: TileGrid, spec: ToolSpec, at: StylusSample | undefined, region?: ((x: number, y: number) => boolean) | null): number {
  if (!at || spec.renderer !== "fill") return 0;
  return floodFill(grid, at.x, at.y, { ...spec.color, a: 1 },
    spec.fillTolerance ?? 32, spec.fillContiguous ?? true, region);
}
