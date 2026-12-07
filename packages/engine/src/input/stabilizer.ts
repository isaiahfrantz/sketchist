import type { StylusSample } from "./types.js";

/**
 * Streamline stabilizer: exponential smoothing with a speed-adaptive alpha.
 * At amount=0 passes through; at 0.9 heavily straightens fast strokes.
 * One state object per active pointer; pure-ish (mutates own state only).
 */
export class Stabilizer {
  private x = 0;
  private y = 0;
  private started = false;

  constructor(public amount = 0.3) {}

  reset(x?: number, y?: number): void {
    this.started = false;
    if (x !== undefined && y !== undefined) { this.x = x; this.y = y; this.started = true; }
  }

  /** Smooth a raw point; returns the stabilized position. */
  apply(x: number, y: number): { x: number; y: number } {
    if (!this.started) { this.x = x; this.y = y; this.started = true; return { x, y }; }
    if (this.amount <= 0) { this.x = x; this.y = y; return { x, y }; }
    const dx = x - this.x, dy = y - this.y;
    const dist = Math.hypot(dx, dy);
    // fast movement follows closer (lag kills control on quick lines);
    // slow movement gets the full smoothing (wobble removal)
    const follow = Math.min(1, (this.amount >= 1 ? 1 : 1 - this.amount) + dist * 0.02);
    this.x += dx * follow;
    this.y += dy * follow;
    return { x: this.x, y: this.y };
  }
}

/**
 * Stroke buffer: raw/stabilized samples are appended per event; the final
 * smoothed polyline is available at stroke end. Keeps ORIGINAL pressure/t
 * values, replacing only x/y with stabilized coordinates.
 */
export function stabilizeSamples(samples: StylusSample[], amount: number): StylusSample[] {
  const st = new Stabilizer(amount);
  return samples.map((s) => {
    const p = st.apply(s.x, s.y);
    return { ...s, x: p.x, y: p.y };
  });
}
