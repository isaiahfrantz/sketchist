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
import { runGridEdit } from "./selectionOps";
import { textWorldFrame } from "./compositor";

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
  if (cut) runGridEdit(editor, "cut", (g) => { eraseRect(g, sel.x, sel.y, sel.w, sel.h); });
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
  if (cut) runGridEdit(editor, "cut", (g) => { eraseShape(g, poly); });
  return true;
}

/** Delete the pixels inside the magic-select perimeter (GIMP-parity Delete,
 *  §6.37b). Always succeeds — an empty selection is a no-op on the grid. */
export function eraseShapeSelection(editor: BookEditor, shape: CellShape): boolean {
  runGridEdit(editor, "delete", (g) => { eraseShape(g, shapePolygon(shape)); });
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
  if (cut) runGridEdit(editor, "cut", (g) => { eraseMask(g, mask); });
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
  const ok = runGridEdit(editor, "paste", (g) => { blitRaster(g, x, y, clip.data, clip.width, clip.height); });
  return ok;
}

/** Paste vector objects into the active page (offset + fresh ids). */
export function pasteObjects(editor: BookEditor, pageId: string): number {
  const clip = clipboard.get();
  if (!clip || clip.kind !== "objects" || !clip.objects.length) return 0;
  const before = editor.snapshotScene(pageId);
  // BUG-14: remap parent ids when the parent travelled with the clip; a child
  // pasted without its parent detaches (freezing world coords when the parent
  // is on the target page, else keeping the pasted offset)
  const idMap = new Map<string, string>();
  const clones = clip.objects.map((o) => {
    const c = JSON.parse(JSON.stringify(o)) as TopObject;
    const newId = newObjectId(c.kind);
    idMap.set(c.id, newId);
    return {
      ...c,
      id: newId,
      x: c.x + 40, y: c.y + 40,
      ...(c.kind === "balloon" && c.tail
        ? { tail: { ...c.tail, anchor: { x: c.tail.anchor.x + 40, y: c.tail.anchor.y + 40 } } }
        : {}),
    } as TopObject;
  });
  const pasted = clones.map((c) => {
    if (c.kind !== "text" || !c.parent) return c;
    const mapped = idMap.get(c.parent.id);
    if (mapped) return { ...c, parent: { ...c.parent, id: mapped } };
    const par = editor.objectsOf(pageId).find((x) => x.id === c.parent!.id);
    if (par?.kind === "balloon") {
      const fr = textWorldFrame(c, par);
      return { ...c, parent: undefined, x: fr.x - c.w / 2 + 40, y: fr.y - c.h / 2 + 40 };
    }
    return { ...c, parent: undefined };
  });
  editor.setObjects(pageId, [...editor.objectsOf(pageId), ...pasted]);
  editor.commitVector(pageId, "paste", before,
    { cells: editor.cellsOf(pageId), objects: editor.objectsOf(pageId) });
  void editor.saveBook();
  return clones.length;
}
