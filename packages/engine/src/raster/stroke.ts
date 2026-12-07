import type { TileGrid } from "./tileGrid.js";
import { stampDab, floodFill, Rgba } from "./dab.js";
import { spacingFor, sizeFor, opacityFor, type ToolSpec } from "./toolSpec.js";
import type { StylusSample } from "../input/types.js";

/** Interpolated dab along a stroke, carrying dynamics at its position. */
export interface Dab { x: number; y: number; radius: number; opacity: number; }

/** Segment interpolation shared by full-stroke and incremental modes. */
class DabWalk {
  last: StylusSample | null = null;
  carry = 0;

  /** Emit dabs covered by advancing from last sample to s. */
  segment(s: StylusSample, out: Dab[], spec: ToolSpec, velocityOf: (p: StylusSample | null, s: StylusSample) => number): void {
    const spacing = spacingFor(spec);
    const push = (x: number, y: number, p: number, vel: number) =>
      out.push({ x, y, radius: spec.baseSize * sizeFor(spec, p, vel), opacity: opacityFor(spec, p) });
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
  dabs.push({ x: samples[0].x, y: samples[0].y, radius: specRadius(spec, samples[0].pressure, 0), opacity: opacityFor(spec, samples[0].pressure) });
  const walk = new DabWalk();
  for (const s of samples) walk.segment(s, dabs, spec, velocityOf);
  if (final) {
    const s = samples[samples.length - 1];
    dabs.push({ x: s.x, y: s.y, radius: specRadius(spec, s.pressure, velocityOf(samples[samples.length - 2] ?? null, s)), opacity: opacityFor(spec, s.pressure) });
  }
  return dabs;
}

export interface StrokeResult { dabCount: number; tileKeys: string[]; }

/** Render stroke dabs into the grid WITHOUT draining the dirty set (composers/undo can collect keys). */
export function renderStrokeDabs(grid: TileGrid, spec: ToolSpec, samples: StylusSample[]): number {
  const dabs = samplesToDabs(spec, samples);
  const color: Rgba = { ...spec.color, a: 1 };
  const jitter = spec.textureJitter ?? 0;
  const mode = spec.renderer === "eraser" ? "eraser" : "paint";
  for (const d of dabs) {
    stampDab(grid, d.x, d.y, d.radius, color, d.opacity, mode, jitter, spec.id.length * 7919);
  }
  return dabs.length;
}

/** Apply a completed sample list to the grid (paint/eraser strokes); drains the dirty set. */
export function renderStroke(grid: TileGrid, spec: ToolSpec, samples: StylusSample[]): StrokeResult {
  if (spec.renderer === "fill") {
    // fill is single-point: handled by fillAt
    const r = fillAt(grid, spec, samples[0]);
    return { dabCount: r, tileKeys: grid.takeDirty() };
  }
  const dabCount = renderStrokeDabs(grid, spec, samples);
  return { dabCount, tileKeys: grid.takeDirty() };
}

export function fillAt(grid: TileGrid, spec: ToolSpec, at: StylusSample | undefined): number {
  if (!at || spec.renderer !== "fill") return 0;
  return floodFill(grid, at.x, at.y, { ...spec.color, a: 1 },
    spec.fillTolerance ?? 32, spec.fillContiguous ?? true);
}
