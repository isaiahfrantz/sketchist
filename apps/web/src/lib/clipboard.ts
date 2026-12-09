/**
 * In-app clipboard (DESIGN.md §3.3): raster selections + vector objects,
 * copyable across any drawing in the book (page canvases, cell canvases).
 * Module-scoped: lives for the session, never persisted.
 */
import {
  extractRect, blitRaster, eraseRect, newObjectId,
  extractShape, eraseShape, shapePolygon,
  extractMask, eraseMask,
  type TopObject, type CellShape, type SelMask,
} from "@gutterpen/engine";
import type { BookEditor } from "./editor";

export interface RasterClip {
  kind: "raster";
  width: number;
  height: number;
  data: Uint8ClampedArray; // straight alpha
  /** page coords the selection started at (paste hint when no cursor) */
  fromX: number;
  fromY: number;
}
export interface ObjectClip { kind: "objects"; objects: TopObject[]; }
export type Clip = RasterClip | ObjectClip;

let current: Clip | null = null;
let cursorHint: { x: number; y: number } | null = null; // last pointer page position

export const clipboard = {
  get(): Clip | null { return current; },
  set(clip: Clip | null): void { current = clip; },
  setCursorHint(p: { x: number; y: number } | null): void { cursorHint = p; },
  getCursorHint(): { x: number; y: number } | null { return cursorHint; },
};

/** Copy (cut=false) or cut (cut=true) the rect selection of the active surface. */
export function copySelection(
  editor: BookEditor, sel: { x: number; y: number; w: number; h: number }, cut: boolean,
): boolean {
  const s = editor.surface;
  const clip = extractRect(s.page.grid, sel.x, sel.y, sel.w, sel.h);
  if (!clip.width || !clip.height) return false;
  clipboard.set({ kind: "raster", ...clip, fromX: sel.x, fromY: sel.y });
  if (cut) {
    eraseRect(s.page.grid, sel.x, sel.y, sel.w, sel.h);
    editor.noteDirty(s.docId, s.page.grid.takeDirty());
  }
  return true;
}

/** Copy (cut=false) or cut (cut=true) the magic-select shape perimeter (§6.37). */
export function copyShapeSelection(editor: BookEditor, shape: CellShape, cut: boolean): boolean {
  const s = editor.surface;
  const poly = shapePolygon(shape);
  const clip = extractShape(s.page.grid, poly);
  if (!clip.width || !clip.height) return false;
  clipboard.set({
    kind: "raster", width: clip.width, height: clip.height,
    data: clip.data, fromX: clip.ox, fromY: clip.oy,
  });
  if (cut) {
    eraseShape(s.page.grid, poly);
    editor.noteDirty(s.docId, s.page.grid.takeDirty());
  }
  return true;
}

/** Delete the pixels inside the magic-select perimeter (GIMP-parity Delete,
 *  §6.37b). Always succeeds — an empty selection is a no-op on the grid. */
export function eraseShapeSelection(editor: BookEditor, shape: CellShape): boolean {
  const s = editor.surface;
  eraseShape(s.page.grid, shapePolygon(shape));
  editor.noteDirty(s.docId, s.page.grid.takeDirty());
  return true;
}

/** Copy (cut=false) or cut (cut=true) the content-aware ink selection (§6.38)
 *  into the raster clipboard; paste works as usual. */
export function copyMaskSelection(editor: BookEditor, mask: SelMask, cut: boolean): boolean {
  const s = editor.surface;
  const clip = extractMask(s.page.grid, mask);
  if (!clip.width || !clip.height) return false;
  clipboard.set({
    kind: "raster", width: clip.width, height: clip.height,
    data: clip.data, fromX: clip.ox, fromY: clip.oy,
  });
  if (cut) {
    eraseMask(s.page.grid, mask);
    editor.noteDirty(s.docId, s.page.grid.takeDirty());
  }
  return true;
}

/** Paste the raster clip centered on `at` (else the cursor hint, else the origin). */
export function pasteRasterAt(
  editor: BookEditor, at?: { x: number; y: number } | null,
): boolean {
  const clip = clipboard.get();
  if (!clip || clip.kind !== "raster") return false;
  const s = editor.surface;
  const pos = at ?? clipboard.getCursorHint() ?? { x: clip.fromX, y: clip.fromY };
  const x = Math.round(pos.x - clip.width / 2);
  const y = Math.round(pos.y - clip.height / 2);
  const n = blitRaster(s.page.grid, x, y, clip.data, clip.width, clip.height);
  editor.noteDirty(s.docId, s.page.grid.takeDirty());
  return n > 0;
}

/** Paste vector objects into the active page (offset + fresh ids). */
export function pasteObjects(editor: BookEditor, pageId: string): number {
  const clip = clipboard.get();
  if (!clip || clip.kind !== "objects" || !clip.objects.length) return 0;
  const clones = clip.objects.map((o) => {
    const c = JSON.parse(JSON.stringify(o)) as TopObject;
    return {
      ...c,
      id: newObjectId(c.kind),
      x: c.x + 40, y: c.y + 40,
      ...(c.kind === "balloon" && c.tail
        ? { tail: { ...c.tail, anchor: { x: c.tail.anchor.x + 40, y: c.tail.anchor.y + 40 } } }
        : {}),
    } as TopObject;
  });
  editor.setObjects(pageId, [...editor.objectsOf(pageId), ...clones]);
  void editor.saveBook();
  return clones.length;
}
