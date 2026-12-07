/** Deterministic JSON: object keys sorted, arrays preserved. Spec requires stable ordering (diff/dedupe/sync). */
export function stableStringify(value: unknown): string {
  return JSON.stringify(sortRec(value));
}

function sortRec(v: unknown): unknown {
  if (Array.isArray(v)) return v.map(sortRec);
  if (v && typeof v === "object") {
    const out: Record<string, unknown> = {};
    for (const k of Object.keys(v as Record<string, unknown>).sort()) {
      const val = (v as Record<string, unknown>)[k];
      if (val !== undefined) out[k] = sortRec(val);
    }
    return out;
  }
  return v;
}
