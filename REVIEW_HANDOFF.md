# GutterPen — Code Review Handoff & Remediation Spec (Round 3 Re-Review)

- **Original baseline commit:** `e48ed9629db7a9e54364b397828fc481230cd039` (197 unit · 6/6 builds · 302 E2E)
- **Round-1 re-review commit:** `28abf5e` (221 unit · 6/6 builds [858 kB warning] · 303 E2E)
- **Round-3 re-reviewed HEAD (`review_handoff` branch):** `0f976e3` (`27255d8`..`0f976e3`, 6 new commits)
- **Verified gates at `0f976e3`:**
  - `pnpm test` → **233 passed** (15 test files)
  - `pnpm build` → **6 packages/apps Done, 0 chunk warnings** (`apps/web` main chunk dropped from **857.95 kB → 430.00 kB** / gzip **137.69 kB**, `pdf-lib` split into lazy `434.89 kB` chunk)
  - `pnpm test:e2e` → **325 PASS** across 16 E2E specs (`e2e/rotation.mjs` +2, new `e2e/r2-lock.mjs` +20)

---

## Round 3 Re-Review Summary & Scorecard

Major progress in this pass — **24 / 33 items are now 100% verified fixed & regression-tested** (up from 12 / 33), including **all 5 Security items (`SEC-01`..`SEC-05`)**, all Round-1 regressions (`NEW-01`/`BUG-18` PNG hardening + fallback, `BUG-11` `growMask` shift-clip + bounds), `BUG-01` rotated modal coords + E2E, `BUG-07`, `BUG-08`, `BUG-09` undo mask sync, `BUG-12`, `BUG-15`, `BUG-17`, `BUG-19.1`–`19.7`, and `PERF-05` (`pdf-lib` code-split). Good discipline leaving partially tested items unchecked instead of claiming false completion.

### What Remains to Finish (100% Completion Checklist)
1. **4 small issues introduced in the Round-2/3 commits (`NEW-02` – `NEW-05`):**
   - `NEW-02`: A stray 0-byte file named `}]` was accidentally committed at the repo root in `6e38971` (`git rm '}]'`).
   - `NEW-03`: The new "Save as template" `<input>` (`Editor.tsx:605`) is missing `type="text"` (so `index.html`'s dark theme and `@media (pointer: coarse)` `16px` / `44px` touch rules don't match it) and missing `aria-label="Template name"` (a11y violation).
   - `NEW-04`: Pressing `Escape` while `SidePanel`'s `PageTemplatePopup` (`tplFor`) is open fires *both* `SidePanel`'s `Escape` listener and `Editor`'s `escRef` on the same event, inadvertently clearing `selectionMask`/`selectedCellId` or exiting an open cell canvas.
   - `NEW-05`: `Editor` unmount fires `void editor.saveAll()` asynchronously without awaiting; if `BookEditor.open()` runs immediately (hash exit → immediate reopen), `load` races the in-flight unmount save. (Also `decodePngStraight` can pre-bound `unzlibSync(comp, { out: new Uint8Array(height * (1 + stride)) })` and reject `IDAT` before `IHDR`.)
2. **Remaining regression test locks (`BUG-03b`, `BUG-05`, `BUG-14` delete, `BUG-16` remount):** Exact causes for the 3 Round-4 test snags are diagnosed below so they can be closed in minutes.
3. **4 remaining Performance items (`PERF-01` – `PERF-04`):** `PageThumb` disk-reload storm, demand-driven `CanvasView` rAF loop + balloon text cache, `BookEditor.surfaces` + `OffscreenCanvas` LRU memory caps, and flat integer-indexed zero-alloc `TileGrid`.
4. **2 Architecture & Docs items (`IMP-01`, `IMP-04`):** Split `Editor.tsx` (currently 1,807 lines) + share tool SVG glyphs, and fix `HANDOVER.md` gate count mismatch (`231` vs `233` + add `R2Lock 20` to the spec sum).

---

## Instructions for the Implementing Model (Final Pass)

1. **Follow `AGENTS.md` strictly** (update `DESIGN.md` and `HANDOVER.md` in the same commit as code changes; verify `git status` before committing so no stray scratch files like `}]` enter git).
2. **Complete every `[ ]` item below** in order (Batches 1 → 4), check off `- [x]` with commit hash + test location, and run `pnpm test`, `pnpm build`, and `pnpm test:e2e` before each commit. Do **not** delete `REVIEW_HANDOFF.md`.

---

## Open Items to Complete

### Batch 1 — Polish Round-2 Nits & Lock Remaining 4 Phase-3 Tests

#### - [x] `NEW-02`, `NEW-03`, `NEW-04`, `NEW-05` (Low/Medium): Clean up Round-2 regressions & races — fixed (see DESIGN §11 round 5); locks in e2e/r2-lock.mjs
1. **`NEW-02` (Repo hygiene):** Run `git rm '}]'` to remove the 0-byte `}]` file committed in `6e38971`.
2. **`NEW-03` (`BUG-17` modal input styling & a11y — `apps/web/src/ui/Editor.tsx:605`):** Add `type="text" aria-label="Template name"` (and `style={{ width: "100%" }}`) to the `<input ref={tplNameRef} ...>` inside the "Save as template" dialog so it gets dark-theme CSS, 16 px touch font sizing (no iOS focus zoom), and an accessible name. Add an accessible-name assertion on that open dialog in `e2e/r2-lock.mjs`.
3. **`NEW-04` (`BUG-12` `PageTemplatePopup` Escape double-fire — `apps/web/src/ui/Editor.tsx:130-143`, `1562-1566`):** When `[data-page-template-popup]` is open in `SidePanel`, pressing `Escape` closes `tplFor` *and* runs `escRef.current()`, which falls through and clears `selectionMask` / `selectedCellId` or exits a cell canvas. Fix by lifting `tplFor` state into `Editor` (putting `else if (tplFor) setTplFor(null)` in `escRef`), OR checking `if (document.querySelector("[data-page-template-popup]")) return;` at the top of `escRef.current` (after `SidePanel` closes it). Add a check in `e2e/r2-lock.mjs` verifying `Escape` on `[data-page-template-popup]` preserves `editor.selectedCellId`.
4. **`NEW-05` (`BUG-16` unmount-save vs reopen race + `pngStraight` pre-bounded inflate):**
   - In `apps/web/src/lib/editor.ts`, track a module-scoped `let lastFlush: Promise<unknown> = Promise.resolve();` updated whenever `saveAll()` runs (`lastFlush = this.runSaveAll()`), and `await lastFlush` at the start of `BookEditor.open()` (`editor.ts:122`). That guarantees an unmount `void editor.saveAll()` always finishes writing to OPFS/IDB before a subsequent `BookEditor.open()` reads!
   - In `packages/engine/src/raster/pngStraight.ts:89-99`: throw `"IDAT before IHDR"` if `type === "IDAT" && !sawIhdr`, and pass `{ out: new Uint8Array(height * (1 + stride)) }` (or cap inflated output) so a crafted `4096×4096` zlib bomb cannot inflate 2 GB before the `raw.length` check.

---

#### - [x] `BUG-03b`, `BUG-05`, `BUG-14`, `BUG-16` (Medium): Finish the 4 remaining regression test locks — locked in e2e/r2-lock.mjs (+8 checks)
Here are the exact root causes of the Round-4 test snags and how to write each cleanly in `e2e/r2-lock.mjs`:
1. **`BUG-03b` (`containInCell` stack balance):** Add a second balloon `b2` (opaque dark fill, `containInCell: false`) after a `containInCell: true` balloon `b1` (whose center sits inside the template's single cell), call `drawFrame()`, and assert `canvasRGB` at `b2`'s center is dark (proving `b1` did not pop the caller's page-space `ctx` transform).
2. **`BUG-05` (Export vs screen parity with an un-opened overlapping front cell):**
   - *Why Round-4's attempt missed:* `Cell.canvasDocId` (`"<cellId>-canvas"`) is legacy metadata; persistence and the exporter use `cellDocId(bookId, pageId, cell.id)` = `"<bookId>--<pageId>--<cell.id>"`.
   - *Clean test:* Use `const pid = await ed.addPage("single"); await ed.openPage(pid);`, grab `c1 = ed.cellsOf(pid)[0]`, call `await ed.openCellCanvas(pid, c1.id)`, paint a thick dark stroke across `(600, 600) → (1000, 600)`, return via `await ed.openPage(pid)`, add a second `rect` cell `c2` (`[750, 500]` to `[1100, 700]`) in front of `c1` **without** ever calling `openCellCanvas(pid, c2.id)`, call `drawFrame()`, export PNG via `await window.__gpen.exportPagePngBytes(pid)`, decode the exported PNG in the browser (`createImageBitmap(new Blob([png]))`), and assert exported pixels inside `c1` `(650, 600)` are dark while pixels inside `c2` `(850, 600)` and in `c2`'s 10 px gap band `(745, 600)` are paper-light (clipped identically to screen).
3. **`BUG-14` (Deleting a parent bubble deletes its child text, and `Ctrl+Z` restores both):**
   - *Why Round-4's attempt missed:* In `r2-lock.mjs:289`, raw object literal `b1` omitted `shape: "ellipse"`, and `Ctrl+V` had just pasted an overlapping clone at `(+40, +40)` so clicking hit the wrong object or missed.
   - *Clean test:* On a clean page (or after clearing objects), click `💬 Letter` (`[data-letter-mode]`), click `[data-add-balloon]` (creates & selects a valid balloon), click `[data-add-text]` (creates & auto-parents a child text onto that balloon!), select the balloon (`editor.selectedObjectId = balloonId`), press `Delete` → assert `editor.objectsOf(pid).length === 0` (both parent and child removed!); press `Control+z` → assert `editor.objectsOf(pid).length === 2` (both restored!).
4. **`BUG-16` (Immediate hash navigation flushes unsaved stroke without waiting 700 ms):**
   - *Why Round-4's attempt missed:* `BUG-19.3` (`r2-lock.mjs:279`) called `ed.addPage("blank")` + `ed.openPage(target)`, leaving the editor on **Page 2**, whereas reopening `#/b/<bookId>` opens **`pageOrder[0]` (Page 1)**! And without `NEW-05`'s `await lastFlush` in `BookEditor.open`, immediate reopen raced the unmount save.
   - *Clean test:* First switch to `pageOrder[0]` (`await ed.openPage(ed.book.pageOrder[0])`, Draw mode, `core.pen`), draw a stroke at `(500, 1200) → (650, 1200)`, verify `gridAlpha(550, 1200) > 0`, **immediately** evaluate `location.hash = "/"` (no 700 ms wait, no `← Library` click), wait for `#shelf h1`, navigate back `location.hash = "/b/" + bookId`, wait for `#editor` + `__gpen`, and assert `gridAlpha(550, 1200) > 0`!

---

### Batch 2 — Performance & Memory Budgets (`PERF-01` – `PERF-04`)

#### - [ ] `PERF-01` (High): Stop `PageThumb` from reloading & decoding every page in the book from disk on every UI `bump()`
- **Where:** `apps/web/src/ui/Editor.tsx:383`, `1738-1782`.
- **Root cause:**
  - `<PageThumb>` depends on `[editor, pageId, version]`. Every `bump()` (mode toggle, cell click, slider move, wand click, undo) causes **all `N` page thumbnails** to run `PagePersistence.load` from OPFS/IDB and allocate `3 × 14 MB` (`Uint8ClampedArray` + `ImageData` + `1600×2200 OffscreenCanvas`) per page (~42 MB × `N` pages per click!), while showing *stale* disk pixels for the active page during the 700 ms autosave debounce.
  - Line 383 (`useEffect(() => { void loadUserStamps(); }, [loadUserStamps, version])`) also re-reads `stamps/index.json` on every `bump()`.
- **Required fix:**
  - Maintain a per-page revision counter `pageRev(pageId)` on `BookEditor` (bumped only when *that* page's vector scene or raster tiles change: `setCells`, `setObjects`, `applyScene`, `onDirty`) and pass `rev={editor.pageRev(pid)}` to `PageThumb` instead of global `version`, debouncing thumbnail redraws (~150 ms).
  - When `editor.surfaces.get(docId)` is open in memory, downsample directly from its live `TileGrid` into the `120×165` thumbnail `ImageData` (zero 14 MB temporary `OffscreenCanvas` allocation, and live unsaved ink appears in the thumb!).
  - Remove `version` from `loadUserStamps`'s `useEffect` dependencies (load on mount and after saving/removing a stamp).
- **Verification test:** E2E check in `e2e/r2-lock.mjs` (or unit test): in a 3-page book, wrap `editor.store.read` to count reads, toggle modes / select cells / draw on Page 1, and assert **0** `store.read` calls occur for Page 2 or Page 3 (and **0** `stamps/index.json` reads).

---

#### - [ ] `PERF-02` (High): Switch `CanvasView` from a perpetual 60–120 Hz loop to demand-driven rendering + cache balloon text layout
- **Where:** `apps/web/src/ui/CanvasView.tsx:152-248`; `apps/web/src/lib/compositor.ts:469-500`.
- **Root cause:** `loop()` runs `drawOnce()` every rAF forever even when completely idle with no marching ants — recomputing `offsetPolygon`, `Path2D` clips, textured/jagged border hashes, full-page `drawImage` composites, and `fitFontSize` `measureText` loops 60–120 times/sec.
- **Required fix:**
  - Replace perpetual `loop()` with `scheduleFrame()` (requests at most one rAF when `!rafPending`).
  - Call `scheduleFrame()` on: pointer/wheel/key events in `CanvasView`, `editor` dirty/scene/surface notifications (add an listener set or hook on `BookEditor` so `onDirty`, `setCells`, `setObjects`, `openPage`, `openCellCanvas` trigger `scheduleFrame()`), `version` prop changes (`useEffect(() => { scheduleRef.current?.(); }, [version])`), `subscribeView`, `subscribeRotation`, `ResizeObserver`, `visibilitychange`, and `ensureCellRaster` load completion.
  - When `editor.selectionMask` or `editor.selectionShape` is non-null at the end of `drawOnce()`, schedule a `90 ms` timer (`antsTimer`) to call `scheduleFrame()` so marching ants keep animating smoothly; stop when selection clears.
  - Keep `__gpen.drawFrame` pointing to synchronous `drawOnce` so all 16 E2E specs remain 100% deterministic.
  - Memoize `{ lines, size }` in `drawLetteringInBox` (bounded LRU Map of ~128 entries keyed by `${style.content}\0${style.fontFamily}\0${style.fontSize}\0${style.bold}\0${style.allCaps}\0${style.smallCaps}\0${style.autoFit}\0${box.w}\0${box.h}`).
- **Verification test:** E2E check in `e2e/r2-lock.mjs`: over a 350 ms idle window with no selection ants, `__gpen.frameCount()` increases by **≤ 2** (update the `BUG-07` check's `rate1 > 0` expectation accordingly: trigger one view/draw action to confirm repaint works, then assert idle `frameCount` delta is ≤ 2 both before and after 10 `drawFrame()` + `visibilitychange` calls!). Also verify marching ants still advance `frameCount` when `selectionMask` is active.

---

#### - [ ] `PERF-03` (High): Bound memory growth with LRU eviction on `BookEditor.surfaces` and `CanvasView` `OffscreenCanvas` caches
- **Where:** `apps/web/src/lib/editor.ts:48`, `270-318`; `apps/web/src/ui/CanvasView.tsx:99-133`, `163-172`.
- **Root cause:** `BookEditor.surfaces` retains every visited page and cell `Surface` (tiles + 60-step `History`) forever, and `CanvasView`'s `rasters` map retains a 14 MB `OffscreenCanvas(1600, 2200)` for every visited surface/cell until a page is deleted — risking iOS `WKWebView` jetsam crashes on multi-page books (`DESIGN.md` §6.19).
- **Required fix:**
  - On surface switch in `CanvasView`, evict `OffscreenCanvas` entries from `rasters` / `fullyBlitted` whose page ID is not `editor.activePageId` (zeroing `c.width = 0; c.height = 0` before deleting to release GPU backing store immediately).
  - Add an LRU cap on `BookEditor.surfaces` (e.g. `maxSurfaces = 8`, always exempting `activeDocId` and cells belonging to `activePageId`; before evicting the oldest inactive surface, flush its `dirtyByDoc` keys into `s.persist.markDirty` and await `s.persist.saveNow()`).
- **Verification test:** Unit test (or E2E check) creating/opening 15 pages with drawn ink in `BookEditor`, asserting `editor.surfaces.size <= 8` and reopening Page 1 restores its drawn pixels losslessly.

---

#### - [ ] `PERF-04` (Medium): Eliminate per-pixel array & string allocations in `TileGrid` and `dab.ts`
- **Where:** `packages/engine/src/raster/tileGrid.ts:8-65`; `packages/engine/src/raster/dab.ts:12-53`, `144-163`.
- **Root cause:** `TileGrid` keys tiles by `` `${tx},${ty}` `` strings and `getPixel` allocates a fresh 4-element `[r, g, b, a]` array per pixel while `setPixel` formats `` `${tx},${ty}` `` 3 times per pixel (~5,000 arrays + ~20,000 strings per radius-40 dab).
- **Required fix:**
  - Store tiles internally in a flat `(Uint8ClampedArray | undefined)[]` array of size `cols * rows` (`idx = ty * cols + tx`) with integer dirty/batch tracking (`Uint8Array` or `Map<number, Uint8ClampedArray>`), converting to `"tx,ty"` strings only at `takeDirty()` / `endBatch()` / `snapshotTiles()` so the external `TileGrid` API stays 100% unchanged.
  - Add a zero-allocation `blendPixel(x, y, r, g, b, a, eraser)` method on `TileGrid` and use it in `deposit()` and `stampDab()` so brush stamping allocates zero temporary arrays or strings per pixel.
- **Verification test:** All 31 `raster.test.ts` + 28 `tools.test.ts` pass, plus a unit test verifying bit-identical output across tile seams for paint and eraser modes.

---

### Batch 3 — Modularize `Editor.tsx` & Final Documentation Sync (`IMP-01`, `IMP-04`)

#### - [ ] `IMP-01`: Modularize `Editor.tsx` (1,807 lines) and share one tool-icon glyph table
- **Where:** `apps/web/src/ui/Editor.tsx`; `apps/web/src/ui/toolCursors.ts`.
- **Required fix:**
  - Split `Editor.tsx` into focused files under `apps/web/src/ui/` (e.g. `ToolPalette.tsx`, `ToolOptionsPanel.tsx` sharing `<ToolOptionFields>` with `ToolSettingsPopup`, `SidePanel.tsx` / `PageThumb.tsx` / `DrawingsMenu.tsx`, `ExportModal.tsx`, `CellModals.tsx`, `LetterControls.tsx`), eliminating the remaining `eslint-disable-next-line react-hooks/exhaustive-deps` in `Editor.tsx`.
  - Deduplicate the 11 SVG brush silhouettes between `ToolIcon` and `toolCursors.ts` into one shared glyph table.
  - Preserve every DOM ID, `data-*` attribute, and ARIA role/label so all 16 E2E specs pass without selector changes.

#### - [ ] `IMP-04`: Final `DESIGN.md` & `HANDOVER.md` sync & gate verification
- **Where:** `DESIGN.md`, `HANDOVER.md`.
- **Required fix:**
  - Fix `HANDOVER.md` line 25 (`expect: 231 passed` → exact `vitest` count) and line 28 (include `R2Lock <N>` in the per-spec breakdown so the listed per-spec numbers actually sum to the reported E2E total!).
  - Log `PERF-01..04` and `IMP-01` decisions in `DESIGN.md` §11 and `HANDOVER.md`, re-run `pnpm test`, `pnpm build`, and `pnpm test:e2e`, and verify zero untracked/stray files in `git status`.

---

## Verified Complete Items (24 / 33 — Keep Green)

- [x] `SEC-01`: Traversal-proof static server + 400 on bad `%`-encoding (`d4e20df`, `27255d8`; `apps/desktop/test/server.test.ts`)
- [x] `SEC-02`: Electron `sandbox: true`, URL-origin `isSameOrigin` guards on `will-navigate`/window-open/IPC, `validateDavFetchRequest`, remote filename guard, CSP meta (`d4e20df`, `27255d8`; `apps/desktop/test/ipc.test.ts`, `sftp.test.ts`)
- [x] `SEC-03`: TOFU SSH host-key pinning with file store under `userData` and in-memory fallback (no `/tmp` file) (`d4e20df`, `27255d8`; `apps/desktop/test/sftp.test.ts`)
- [x] `SEC-04`: `boundedUnzip` zip-bomb filter + `Number.isFinite` + reserved `"core"` pack/tool IDs + proto-safe `.png` assets (`d4e20df`; `packages/engine/test/tools.test.ts`, `packages/format/test/format.test.ts`)
- [x] `SEC-05`: Google OAuth `state` CSRF nonce + backslash-first Drive query escaping (`d4e20df`; `packages/engine/test/storage.test.ts`)
- [x] `BUG-01`: Shared `canvasLocalPoint` under 90° rotation across `CanvasView`, `RepeatCellBuilder`, and `StampEditor` + rotated stroke E2E (`65df175`, `c69dce3`; `e2e/rotation.mjs`)
- [x] `BUG-02`: Google Drive v3 `/upload/drive/v3/files` + `/about?fields=user` (`3d02acf`; `packages/engine/test/storage.test.ts`)
- [x] `BUG-04`: Bounded gap-bridging wavefront in `floodSelect` (`3d02acf`; `packages/engine/test/selection.test.ts`)
- [x] `BUG-06`: Serialized, retry-safe `PagePersistence.saveNow()` + narrow `NotFoundError` catch in `OpfsStore.read` (`3d02acf`; `packages/engine/test/storage.test.ts`)
- [x] `BUG-07`: `drawOnce` separated from rAF scheduler; `drawFrame()`/`visibilitychange` don't multiply loops (`65df175`, `6e38971`; `e2e/r2-lock.mjs`)
- [x] `BUG-08`: Tool-sync effect preserves imported `.gtoolkit` stamp masks (`65df175`, `6e38971`; `e2e/r2-lock.mjs`)
- [x] `BUG-09`: Raster edits + selection effects push to `History` with `onUndo`/`onRedo` `selectionMask` sync; vector cut/paste/template `commitVector` (`65df175`, `c69dce3`, `6e38971`; `e2e/r2-lock.mjs`)
- [x] `BUG-10`: Non-self-intersecting `"rounded"`/`"shout"` tails + horizontal width check in `fitFontSize` (`3d02acf`; `packages/engine/test/objects.test.ts`)
- [x] `BUG-11`: `growMask` explicit shift-clip at both corners (`>= 0` always) + live app passes page bounds (`27255d8`; `packages/engine/test/selection.test.ts`)
- [x] `BUG-12`: Ref-backed `Escape` closes all modals/popups (respecting `exporting`) (`c69dce3`, `6e38971`; `e2e/r2-lock.mjs` — minor `PageTemplatePopup` double-fire polish tracked in `NEW-04`)
- [x] `BUG-13`: `deleteBook` & `removePage` purge `docs/`, cancel/await `PagePersistence`, drop deleted-page undo entries (`3d02acf`; `e2e/m2-books-cells.mjs`)
- [x] `BUG-15`: `canvasLocalSample` subtracts sidebar offset in `stylus-lab` (`65df175`, `6e38971`; `packages/engine/test/probe.test.ts`)
- [x] `BUG-17`: "Save as template" modal replaces `window.prompt()`; 10 s deferred `URL.revokeObjectURL` across all 3 download sites (`65df175`, `c69dce3`, `6e38971`; `e2e/r2-lock.mjs` — input `type`/`aria-label` polish tracked in `NEW-03`)
- [x] `BUG-18` / `NEW-01`: Lossless straight-alpha PNG codec with chunk/IHDR/dimension/filter bounds + browser fallback for RGB/grayscale/palette stamp PNGs (`3d02acf`, `27255d8`; `packages/engine/test/pngStraight.test.ts`)
- [x] `BUG-19` (`19.1`–`19.7`): All 7 sub-items fixed & tested (`d4e20df`, `3d02acf`, `65df175`, `c69dce3`, `6e38971`; `e2e/r2-lock.mjs`)
- [x] `PERF-05`: Dynamic `import("pdf-lib")` splits initial bundle from 858 kB → 430 kB with 0 warnings (`0f976e3`; `pnpm build` + `e2e/m5-export.mjs`)
- [x] `IMP-02`: Strong `Cell[]`/`TopObject[]` types + `crypto.randomUUID()` IDs (`3d02acf`)
- [x] `IMP-03`: Canonical `normalizeListDir` across `MemoryStore`, `OpfsStore`, and `IdbStore` (`3d02acf`; `packages/engine/test/storage.test.ts`)
