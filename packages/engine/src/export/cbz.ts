/**
 * CBZ export (DESIGN.md §5.4): the comic-archive standard = a zip of page
 * images named in reading order. Deterministic entry order like .gpen.
 */
import { zipSync } from "fflate";

export interface CbzPage {
  /** entry name; default `page-NNN.png` by index */
  name?: string;
  png: Uint8Array;
}

export class CbzError extends Error {}

export function makeCbz(pages: CbzPage[]): Uint8Array {
  if (!pages.length) throw new CbzError("cbz: no pages");
  const entries: Record<string, Uint8Array> = {};
  pages.forEach((p, i) => {
    const name = p.name && p.name.trim() ? p.name : `page-${String(i + 1).padStart(3, "0")}.png`;
    if (entries[name]) throw new CbzError(`cbz: duplicate entry "${name}"`);
    entries[name] = p.png;
  });
  return zipSync(entries, { level: 6 });
}