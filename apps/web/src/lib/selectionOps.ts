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
  type SelMask, type Rgb, type TileGrid,
} from "@gutterpen/engine";
import type { BookEditor } from "./editor";

function commit(editor: BookEditor, next: SelMask | null): boolean {
  editor.selectionMask = next;
  editor.noteDirty(editor.surface.docId, editor.surface.page.grid.takeDirty());
  return next !== null;
}

/** BUG-09: run a grid mutation through the page's undo history with the same
 *  command shape strokes use (before tiles + redoApply restoring the after
 *  tiles), so Ctrl+Z / Ctrl+Y round-trip selection effects without tearing
 *  overlapping tiles. Returns false when the mutation touched nothing. */
export function runGridEdit(
  editor: BookEditor, label: string, fn: (grid: TileGrid) => void,
  hooks?: { onUndo?(): void; onRedo?(): void },
): boolean {
  const grid = editor.surface.page.grid;
  grid.beginBatch();
  fn(grid);
  const batch = grid.endBatch();
  if (!batch || batch.keys.length === 0) return false;
  const after = grid.snapshotTiles(batch.keys);
  editor.surface.page.history.push({
    label,
    tileKeys: batch.keys,
    before: batch.before,
    redoApply: (g) => { g.restoreTiles(after); },
    onUndo: hooks?.onUndo,
    onRedo: hooks?.onRedo,
    bytes: batch.keys.length * 256 * 256 * 4,
  });
  // BUG-09: report the touched tiles like strokes do — without this the
  // compositor's blit cache keeps stale pixels on screen
  editor.noteDirty(editor.surface.docId, grid.takeDirty());
  return true;
}

/** Dilate the selection by r px (the toolbar's ⤢). BUG-11 (round 2): pass the
 *  page bounds so grown masks stay inside the page in the live app too. */
export function growSelection(editor: BookEditor, r = 4): boolean {
  const m = editor.selectionMask;
  if (!m) return false;
  const grid = editor.surface.page.grid;
  return commit(editor, growMask(m, r, { w: grid.size.width, h: grid.size.height }));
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
  // BUG-09: runGridEdit already reports the dirty tiles — no second noteDirty
  return runGridEdit(editor, "recolor", (g) => { recolorMask(g, m, rgb); });
}

/** Invert the RGB of the selected ink. */
export function invertSelection(editor: BookEditor): boolean {
  const m = editor.selectionMask;
  if (!m) return false;
  return runGridEdit(editor, "invert", (g) => { invertMask(g, m); });
}

/** Mirror the selected object across its bbox centre. */
export function flipSelection(editor: BookEditor, axis: "h" | "v"): boolean {
  const m = editor.selectionMask;
  if (!m) return false;
  let next: SelMask | null = null;
  const ok = runGridEdit(editor, "flip", (g) => { next = flipMask(g, m, axis); }, {
    // BUG-09: the ants follow the pixels across undo/redo
    onUndo: () => { editor.selectionMask = m; },
    onRedo: () => { editor.selectionMask = next; },
  });
  return ok ? commit(editor, next) : false;
}

/** Rotate the selected object 90/180/270° clockwise. */
export function rotateSelection(editor: BookEditor, deg: 90 | 180 | 270): boolean {
  const m = editor.selectionMask;
  if (!m) return false;
  let next: SelMask | null = null;
  const ok = runGridEdit(editor, "rotate", (g) => { next = rotateMask(g, m, deg); }, {
    onUndo: () => { editor.selectionMask = m; },
    onRedo: () => { editor.selectionMask = next; },
  });
  return ok ? commit(editor, next) : false;
}

/** Stretch the selected object by (fx, fy). */
export function stretchSelection(editor: BookEditor, fx: number, fy: number): boolean {
  const m = editor.selectionMask;
  if (!m) return false;
  let next: SelMask | null = null;
  const ok = runGridEdit(editor, "stretch", (g) => { next = stretchMask(g, m, fx, fy); }, {
    onUndo: () => { editor.selectionMask = m; },
    onRedo: () => { editor.selectionMask = next; },
  });
  return ok ? commit(editor, next) : false;
}

/** Delete the selected ink (keeps the mask so effects stay available). */
export function eraseSelection(editor: BookEditor): boolean {
  const m = editor.selectionMask;
  if (!m) return false;
  return runGridEdit(editor, "erase", (g) => { eraseMask(g, m); });
}

export function clearSelection(editor: BookEditor): void {
  editor.selectionMask = null;
}