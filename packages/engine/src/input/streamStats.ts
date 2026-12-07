/** Small running-stat helpers for the lab readouts (sample Hz, lag p50/p95, batch sizes). */
export class Quantile {
  private values: number[] = [];
  push(v: number): void {
    this.values.push(v);
    if (this.values.length > 5000) this.values.splice(0, 2500);
  }
  get count(): number { return this.values.length; }
  at(q: number): number | null {
    if (!this.values.length) return null;
    const s = [...this.values].sort((a, b) => a - b);
    return s[Math.min(s.length - 1, Math.floor(q * s.length))];
  }
}

export class RateCounter {
  private marks: number[] = [];
  tick(nowMs: number): void {
    this.marks.push(nowMs);
  }
  /** events/sec over the trailing window */
  rate(nowMs: number, windowMs = 1000): number {
    const cutoff = nowMs - windowMs;
    this.marks = this.marks.filter((m) => m >= cutoff);
    return (this.marks.length * 1000) / windowMs;
  }
}
