/** Generic deterministic zip (full-book backups; CBZ has its own helper). */
import { zipSync } from "fflate";

export function zipEntries(entries: Record<string, Uint8Array>): Uint8Array {
  const sorted: Record<string, Uint8Array> = {};
  for (const k of Object.keys(entries).sort()) sorted[k] = entries[k];
  return zipSync(sorted, { level: 6 });
}