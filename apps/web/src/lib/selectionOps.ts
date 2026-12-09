/**
 * Selection effects (§6.38, user request 2026-12-08): the operations the
 * selection toolbar applies to the content-aware magic-select mask — grow,
 * shrink, recolor, invert, flip, rotate, stretch — plus Delete/clear. Each
 * op mutates the surface grid through the engine mask functions, marks the
 * tiles dirty, and swaps in the updated mask (null when the object is gone).
 */
import {
  growMask, shrinkMask, recolorMask, invertMask,
  flipMask, rotateMask, stretchMask, eraseMask,
  type SelMask, type Rgb,
} from "@gutterpen/engine";
import type { BookEditor } from "./editor";

function commit(editor: BookEditor, next: SelMask | null): boolean {
  editor.selectionMask = next;
  editor.noteDirty(editor.surface.docId, editor.surface.page.grid.takeDirty());
  return next !== null;
}

/** Dilate the selection by r px (the toolbar's ⤢). */
export function growSelection(editor: BookEditor, r = 4): boolean {
  const m = editor.selectionMask;
  return m ? commit(editor, growMask(m, r)) : false;
}

/** Erode the selection by r px (the toolbar's ⤡). */
export function shrinkSelection(editor: BookEditor, r = 4): boolean {
  const m = editor.selectionMask;
  return m ? commit(editor, shrinkMask(m, r)) : false;
}

/** Paint the selected ink with a flat colour, keeping soft edges. */
export function recolorSelection(editor: BookEditor, rgb: Rgb): boolean {
  const m = editor.selectionMask;
  if (!m) return false;
  const n = recolorMask(editor.surface.page.grid, m, rgb);
  editor.noteDirty(editor.surface.docId, editor.surface.page.grid.takeDirty());
  return n > 0;
}

/** Invert the RGB of the selected ink. */
export function invertSelection(editor: BookEditor): boolean {
  const m = editor.selectionMask;
  if (!m) return false;
  const n = invertMask(editor.surface.page.grid, m);
  editor.noteDirty(editor.surface.docId, editor.surface.page.grid.takeDirty());
  return n > 0;
}

/** Mirror the selected object across its bbox centre. */
export function flipSelection(editor: BookEditor, axis: "h" | "v"): boolean {
  const m = editor.selectionMask;
  return m ? commit(editor, flipMask(editor.surface.page.grid, m, axis)) : false;
}

/** Rotate the selected object 90/180/270° clockwise. */
export function rotateSelection(editor: BookEditor, deg: 90 | 180 | 270): boolean {
  const m = editor.selectionMask;
  return m ? commit(editor, rotateMask(editor.surface.page.grid, m, deg)) : false;
}

/** Stretch the selected object by (fx, fy). */
export function stretchSelection(editor: BookEditor, fx: number, fy: number): boolean {
  const m = editor.selectionMask;
  return m ? commit(editor, stretchMask(editor.surface.page.grid, m, fx, fy)) : false;
}

/** Delete the selected ink (keeps the mask so effects stay available). */
export function eraseSelection(editor: BookEditor): boolean {
  const m = editor.selectionMask;
  if (!m) return false;
  eraseMask(editor.surface.page.grid, m);
  editor.noteDirty(editor.surface.docId, editor.surface.page.grid.takeDirty());
  return true;
}

export function clearSelection(editor: BookEditor): void {
  editor.selectionMask = null;
}