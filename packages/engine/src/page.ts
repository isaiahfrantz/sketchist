import { TileGrid } from "./raster/tileGrid.js";
import { renderStrokeDabs, fillAt, IncrementalDabber, stampDabFor, type Dab } from "./raster/stroke.js";
import { type Rgba, type StampMask } from "./raster/dab.js";
import { stabilizeSamples, Stabilizer } from "./input/stabilizer.js";
import { History, makeStrokeCommand } from "./undo/history.js";
import { getCoreTool, type ToolSpec } from "./raster/toolSpec.js";
import type { StylusSample } from "./input/types.js";

/**
 * The drawing page: grid + tool + history + live stroke session.
 * DOM-free — the app converts screen coords to page coords and supplies the
 * compositor. All coordinates here are PAGE pixels.
 */
export interface PageCallbacks {
  onDirty?(tileKeys: string[]): void;
  onStrokeEnd?(info: { tool: string; dabCount: number; undoDepth: number }): void;
}

export class Page {
  readonly grid: TileGrid;
  readonly history = new History();
  tool: ToolSpec;
  smoothing: number | null = null; // null => tool default
  /** mask for the stamp renderer (app loads it from the stamp library) */
  stampMask: StampMask | null = null;
  /**
   * Optional clip region for the fill renderer (page fills stay inside the
   * clicked cell — user request 2026-12-08). App-supplied predicate in page
   * coords; null = whole page. Captured per-stroke at endStroke so redo
   * replays the exact clip.
   */
  fillRegion: ((x: number, y: number) => boolean) | null = null;

  private session: {
    dabber: IncrementalDabber;
    stab: Stabilizer;
    samples: StylusSample[];
    isFill: boolean;
  } | null = null;

  constructor(opts: { width: number; height: number; tileSize?: number; tool?: string }, private cb?: PageCallbacks) {
    this.grid = new TileGrid({ width: opts.width, height: opts.height }, opts.tileSize ?? 256);
    this.tool = opts.tool ? getCoreTool(opts.tool) : getCoreTool("core.pen");
  }

  setTool(id: string): void { this.tool = getCoreTool(id); }
  /** Use any compiled ToolSpec (registry/imported packs included). */
  useTool(spec: ToolSpec): void { this.tool = spec; }
  setStampMask(mask: StampMask | null): void { this.stampMask = mask; }

  private effSmoothing(): number { return this.smoothing ?? this.tool.smoothing ?? 0; }

  /** pointerdown (page coords). */
  beginStroke(s: StylusSample): void {
    this.endStroke(); // safety: never nest
    this.grid.beginBatch();
    const isFill = this.tool.renderer === "fill";
    if (isFill) {
      fillAt(this.grid, this.tool, s, this.fillRegion);
      this.session = { dabber: new IncrementalDabber(this.tool), stab: new Stabilizer(0), samples: [s], isFill };
      this.cb?.onDirty?.(this.grid.takeDirty());
    } else {
      const stab = new Stabilizer(this.effSmoothing());
      this.session = { dabber: new IncrementalDabber(this.tool), stab, samples: [], isFill };
      this.appendStroke([s]);
    }
  }

  /** raw (stabilized-by-this-class) samples arrive; renders new dabs immediately. */
  appendStroke(samples: StylusSample[]): void {
    const sess = this.session;
    if (!sess || sess.isFill) return;
    const newKeys = new Set<string>();
    for (const s of samples) {
      const p = sess.stab.apply(s.x, s.y);
      const sm = { ...s, x: p.x, y: p.y };
      sess.samples.push(sm);
      for (const d of sess.dabber.push(sm)) {
        this.dab(d);
      }
    }
    for (const k of this.grid.takeDirty()) newKeys.add(k);
    if (newKeys.size) this.cb?.onDirty?.([...newKeys]);
  }

  private dab(d: Dab): void {
    const spec = this.tool;
    const color: Rgba = { ...spec.color, a: 1 };
    const mode = spec.renderer === "eraser" ? "eraser" : "paint";
    stampDabFor(this.grid, spec, d, color, mode,
      spec.textureJitter ?? 0, spec.id.length * 7919, this.stampMask);
  }

  /** pointerup: freeze the stroke into an undo command. */
  endStroke(): void {
    const sess = this.session;
    this.session = null;
    if (!sess) return;
    const spec = this.tool;
    const samples = sess.samples;
    const mask = this.stampMask; // captured: redo replays THIS stroke's stamp
    const region = this.fillRegion; // captured: redo replays THIS fill's clip
    const redoApply = (grid: TileGrid) => {
      if (sess.isFill) fillAt(grid, spec, samples[0], region);
      // final=false: redo must reproduce EXACTLY what the live path drew
      // (samplesToDabs' closing tip dab was never stamped live).
      else renderStrokeDabs(grid, spec, samples, mask, false); // must NOT drain dirty — History.redo collects keys after
    };
    const cmd = makeStrokeCommand(this.grid, spec.id, redoApply);
    if (cmd) {
      this.history.push(cmd);
      this.cb?.onStrokeEnd?.({ tool: spec.id, dabCount: samples.length, undoDepth: this.history.depth });
    }
  }

  undo(): string[] { const k = this.history.undo(this.grid); if (k.length) this.cb?.onDirty?.(k); return k; }
  redo(): string[] { const k = this.history.redo(this.grid); if (k.length) this.cb?.onDirty?.(k); return k; }

  /** Full re-render determinism check helper (M1 tests): clear + reapply nothing — v1 history-only. */
  stabilizeWhole(samples: StylusSample[]): StylusSample[] {
    return stabilizeSamples(samples, this.effSmoothing());
  }
}
