# Plans for remaining items (recorded 2026-12-18)

Companion to HANDOVER Remaining #11–#13. Design proposals only — no code yet.

## 1. Unified undo/redo journal (HANDOVER #12)

**Problem.** Three parallel histories with no chronological order:
`_objUndo/_objRedo` (Dart, deletion snapshots ONLY), per-surface raster tile
history (Rust `gpen-ffi::stroke`), `_viewUndo/_viewRedo` (page rotations, this
week). `_undo()` pops object → view → raster regardless of what actually
happened last; cell moves and balloon/text adds record nothing at all.

**Proposed design.**
- Single in-memory op journal per editor session: `List<UndoOp>` where
  `UndoOp = { kind, pageId, before(), after() }` covering: object add/delete/
  move/resize/style, cell add/move/vertex/restyle, raster stroke (delegate:
  store surface id + call Rust history pop, keep Rust as the pixel-pair
  store — do NOT duplicate tiles in Dart), page rotation, selection pixel ops.
- `_undo/_redo` walk ONE stack newest-first; each op knows how to invert
  itself. Raster entries still bounded by Rust's stack persistence
  (`docs/{doc_id}/history.json`).
- Migration: wrap existing three stacks as op kinds (adapter pattern), then
  delete their ad-hoc priority chain in `_undo()`. Ship behind widget tests
  that interleave all op kinds; extend the user-reported scenario
  (two cells + stamps + bubble + text + accidental cell move) as the golden
  test.

## 2. Object rotation (HANDOVER #13)

Rotate tool exists (page only). Object rotation needs, in order:
1. Format: optional `rotation` (radians, default 0) on cell/balloon/text JSON
   (`sketchist-format`/storage + `lettering_*_json` round-trip tests).
2. Engine: Rust balloon polygon/wrap/hit-test take a rotation param
   (rotate about centre; lettering layout unchanged, paint transform only).
3. Flutter: paint transforms + gizmo handle for rotate (reuse corner-hit math
   with an angle badge); Rotate tool's inert selected-object branch becomes
   drag-to-rotate-about-centre (same maths as the page path, per-object).
4. Journal (#1) records it; undo restores previous angle.
Land 1→4; each step keeps gates green. Est. size: M.

## 3. App settings surface (`doubleTapMs` slider, HANDOVER #11 tail)

No general settings dialog exists (shortcuts persisted without UI). Plan:
a small `SettingsDialog` opened from the editor topbar gear — first section
"Interaction": double-tap speed slider (150–1200 ms, live
`appSettingsWrite('doubleTapMs')`, applies to `_dblPress.window` immediately);
future sections can host shortcuts editing and accessibility options. Widget
test: slider persists key and changes tracker window.
