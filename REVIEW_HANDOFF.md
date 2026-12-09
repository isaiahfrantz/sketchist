# GutterPen — Code Review Handoff & Remediation Spec

**Baseline commit:** `e48ed9629db7a9e54364b397828fc481230cd039` (`§6.38i: text objects are children of bubbles — parent offsets, adopt/detach, scale-with-resize`)
**Baseline gates:**
- `pnpm test` → **197 passed** (13 test files)
- `pnpm build` → **6 packages/apps Done** (note: Vite emits an `850.66 kB` single-chunk warning on `apps/web`)
- `pnpm test:e2e` → **293 PASS** across 15 E2E specs

---

## Instructions for the Implementing Model

1. **Follow `AGENTS.md` without exception.** Read `AGENTS.md`, `DESIGN.md`, and `HANDOVER.md` before making edits.
   - Keep `DESIGN.md` (spec + §11 Decision log), `HANDOVER.md` (*Last updated*, Done/Remaining, verified test counts), and affected `docs/` in sync **in the same commit** as code changes.
   - Browser remains the primary dev/test target; any desktop/Electron capability must degrade cleanly in the browser.
   - Do not expand scope past `DESIGN.md` §6 non-goals.
2. **Ship regression tests with every fix.** Each item below specifies the unit test (`packages/*/test/*.test.ts` or `apps/desktop/test/*.test.ts`) or E2E check (`e2e/*.mjs`) expected during re-review.
3. **Work in logical, gate-green commits** (see Suggested Execution Order at the bottom). Run `pnpm test`, `pnpm build`, and `pnpm test:e2e` before each commit and report real command outputs.
4. **Track your work for re-review.** As you complete each item, check its box (`- [x]`) and append the commit short-hash and test location to its header in this file so the re-reviewer can audit every fix deterministically. Do **not** delete `REVIEW_HANDOFF.md`.

---

## Section A — Bugs & Correctness (`BUG-01` – `BUG-19`)

### - [x] `BUG-01` (Critical): Whole-app 90° rotation (`#root.rotated`) breaks all canvas pointer & gesture coordinates — fixed in `65df175`; covered by the existing e2e suites (rotation/m4b/m3/m2) + gates 221/6/303
- **Where:** `apps/web/src/ui/CanvasView.tsx:242-255`, `528`, `557`, `576`, `580`, `658`, `669-674`, `693-695`, `718-719`, `840`, `861-869`, `877`, `921-922`, `942-947`, `966-971`; CSS in `apps/web/index.html:19-24`; rotation state in `apps/web/src/lib/orientation.ts:33-36`.
- **Root cause:** `#root.rotated` applies `transform: translate(-50%, -50%) rotate(90deg)` (active automatically on portrait tablets or via the `⟳` toggle). `CanvasView` converts pointer events via `e.clientX - rect.left` and `e.clientY - rect.top` where `rect = canvas.getBoundingClientRect()`. Under a 90° clockwise CSS rotation, `getBoundingClientRect()` returns the axis-aligned viewport bounding box (`rect.width === canvasCssHeight`, `rect.height === canvasCssWidth`), while the canvas's local `(0, 0)` origin is at the **top-right** corner `(rect.right, rect.top)`, local `+X` points **down** (`+clientY`), and local `+Y` points **left** (`-clientX`).
- **Failure scenario:** On any portrait tablet or desktop with `⟳` active, drawing horizontally draws vertically 90° off from the stylus/cursor and mirrored from the wrong corner; 1-finger/space/alt panning moves perpendicular to drag direction; wheel-zoom and pinch-zoom anchor to the wrong point; inline `<textarea>` (`openTextEdit`) opens at wrong coordinates.
- **Required fix:**
  - Add a single helper in `CanvasView` (or `lib/orientation.ts`) mapping `(clientX, clientY)` to canvas-local CSS `(sx, sy)`:
    - When `effectiveRotation() === 0`: `{ sx: clientX - rect.left, sy: clientY - rect.top }`.
    - When `effectiveRotation() === 90` (`rotate(90deg)` CW): `{ sx: clientY - rect.top, sy: rect.right - clientX }`.
  - Route **every** pointer, wheel, dblclick, touch-pan, pinch midpoint/angle, `cellPan` delta, and `knobPress` distance check through canvas-local `(sx, sy)` rather than raw `clientX`/`clientY`.
- **Verification test:** Add an E2E check in `e2e/rotation.mjs` that toggles 90° rotation, dispatches a pointer stroke across a known viewport point, maps through the rotated transform, and verifies ink lands at the expected page coordinates under the pointer (and panning moves in the drag direction).

---

### - [x] `BUG-02` (Critical): `GoogleDriveClient` hits nonexistent Drive v3 URLs (guaranteed HTTP 404 in production) — fixed in `3d02acf`; tests: packages/engine/test/storage.test.ts (exact Drive URLs + {user:{emailAddress}})
- **Where:** `packages/engine/src/storage/gdrive.ts:13`, `39-58`, `94-98`; `packages/engine/test/storage.test.ts`.
- **Root cause:**
  1. `DRIVE_API` is `"https://www.googleapis.com/drive/v3"` and `req(path)` fetches `${DRIVE_API}${path}`.
  2. `uploadFile()` (line 94) calls `this.req("/upload/drive/v3/files?uploadType=multipart&fields=id")`, requesting `https://www.googleapis.com/drive/v3/upload/drive/v3/files...` (doubled path → 404). Google Drive's multipart upload endpoint is `https://www.googleapis.com/upload/drive/v3/files`.
  3. `test()` (line 54) calls `this.req("/about/user?parts=basicProfile")`, which does not exist in Drive REST API v3 (404). The real Drive v3 endpoint is `GET https://www.googleapis.com/drive/v3/about?fields=user`, which returns `{ user?: { emailAddress?: string; displayName?: string } }`.
- **Required fix:**
  - Separate `DRIVE_UPLOAD_API = "https://www.googleapis.com/upload/drive/v3"` (or allow full URLs in `req`) so `uploadFile` hits `https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id`.
  - Change `test()` to request `/about?fields=user` and read `j.user?.emailAddress`.
- **Verification test:** Update `packages/engine/test/storage.test.ts` to assert the exact Google Drive v3 URLs (`https://www.googleapis.com/drive/v3/about?fields=user` and `https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart&fields=id`) and `{ user: { emailAddress } }` payload shape.

---

### - [x] `BUG-03` (High): Rotated balloons render body/tail at `2 × rotation` and corrupt Canvas2D state stack when `containInCell` is true — fixed in `65df175`; covered by the existing e2e suites (rotation/m4b/m3/m2) + gates 221/6/303
- **Where:** `apps/web/src/lib/compositor.ts:179-188`, `492-564`; `packages/engine/src/objects/geometry.ts:7-26`, `48-71`.
- **Root cause:**
  1. **Double rotation of body & tail:** `drawBalloon` rotates `ctx` by `b.rotation` around `(cx, cy)` (lines 506–508: *"everything below draws in the unrotated frame"*), then calls `balloonPolygon(b)` (line 526) and `tailPolylines(b, localTail)` (line 516) with `b.rotation` still non-zero. Both `balloonPolygon` and `tailPolylines` apply `b.rotation` internally! Thus a non-circular balloon at `rotation = 45°` draws its ellipse body at **90°**, double-transforms its tail, and draws its lettering + selection handles (`rotatedCorners`) at **45°**.
  2. **Unbalanced `ctx.save()` / `ctx.restore()`:** `clipToCenterCell()` (lines 492–499) calls `ctx.clip()` **without** calling `ctx.save()`. `drawBalloon` calls `ctx.save()` once (line 502), then calls `ctx.restore()` at line 534 **and** `if (clipped) ctx.restore()` at line 535 — popping the caller's page-transform stack! Every subsequent object and UI handle on that frame draws in unscaled device coordinates.
  3. **Parented child text `containInCell`:** In `paintPage` (lines 181–186), child text translates `ctx.translate(fr.x, fr.y)` and calls `drawTextObject(ctx, { ...o, x: -o.w / 2, y: -o.h / 2, rotation: par.rotation }, cells)`. Inside `drawTextObject`, `clipToCenterCell` tests center `(0, 0)` instead of `(fr.x, fr.y)` and builds the cell clip path in translated local coordinates instead of page coordinates.
- **Required fix:**
  - In `drawBalloon`, either pass `const unrot = { ...b, rotation: 0 }` (and unrotated `b.tail` anchor) inside the rotated context, OR draw `balloonPolygon(b)` and `tailPolylines(b, b.tail)` in page space **before** `ctx.rotate(b.rotation)` (which only needs to wrap `drawLetteringInBox`!). Drawing tail + body in page space directly with `balloonPolygon(b)` and `tailPolylines(b, b.tail)` is even cleaner and guarantees visual == hit-test geometry by construction.
  - Remove the extra `if (clipped) ctx.restore()` in `drawBalloon`.
  - For child text objects, resolve world center `(fr.x, fr.y)` and apply `clipToCenterCell` in page space *before* `ctx.translate(fr.x, fr.y)`.
- **Verification test:** Add an E2E or compositor pixel test with (a) a wide (`400×160`) balloon rotated `45°` verifying body pixels match `pointInBalloon` along the 45° major axis (not 90°), and (b) two objects where the first balloon has `containInCell: true` verifying the second object still renders at its proper scaled page position.

---

### - [x] `BUG-04` (High): Content-aware magic select (`floodSelect`) gap-bridging wavefront leaks arbitrarily far across empty paper — fixed in `3d02acf`; tests: packages/engine/test/selection.test.ts (4px gap onto 206px stroke; far dot excluded)
- **Where:** `packages/engine/src/raster/selection.ts:126-165`.
- **Root cause:**
  1. Pass 2 expands `frontier` by 1 px per step through **all** pixels (empty paper and ink alike) and resets a single global `idle = absorbed ? 0 : idle + 1` whenever *any* pixel anywhere on `ring` matches the seed color.
  2. If the selection bridges across a 4 px gap onto a 200 px-long stroke, `absorbed > 0` holds for 200 consecutive steps as the wavefront crawls 1 px/step along that stroke — while simultaneously expanding **200 + 6 = 206 px across empty space in every other direction**, selecting completely unrelated same-color objects (sun, tree, text, adjacent panel borders) hundreds of pixels away.
  3. Also, lines 144 & 147 use `ny < 1 || ny >= H - 1` and `nx < 1 || nx >= W - 1`, skipping matching ink on the 1 px outer edge of the page (`x = 0`, `x = W - 1`, `y = 0`, `y = H - 1`).
- **Required fix:**
  - Replace Pass 2 with a true bounded-gap algorithm: e.g., a 0-1 BFS (or iterative "dilate ≤ `gap` px from current `mask` ink; whenever a matching unvisited ink pixel is hit, immediately flood-fill its entire 8-connected matching-ink component into `mask` and enqueue those new ink pixels at distance `0`"). Non-ink pixels only propagate up to Chebyshev (or Euclidean) distance `gap` from `mask` ink and **never** reset distance on other branches.
  - Fix bounds checks to `0 <= nx < W` and `0 <= ny < H`.
- **Verification test:** Add a unit test in `packages/engine/test/selection.test.ts`: draw Stroke A `(100, 100..110)`, Stroke B `(100, 114..320)` (4 px gap from A, 206 px tall), and an unrelated black dot C at `(200, 100)` (100 px of empty paper away, with `gap = 6`). Assert `floodSelect` at `(100, 105)` selects A and B and **does not** select C.

---

### - [x] `BUG-05` (High): Exports fail to gap-clip behind cells (and mis-order borders) when a front cell has no saved cell-canvas raster — fixed in `65df175`; covered by the existing e2e suites (rotation/m4b/m3/m2) + gates 221/6/303
- **Where:** `apps/web/src/lib/exporter.ts:32-43`; `apps/web/src/lib/compositor.ts:121-172`.
- **Root cause:**
  - In `CanvasView.tsx:198-202`, `cellLayers` has an entry for **every** cell on the page (allocating a blank `OffscreenCanvas` even if the cell canvas was never drawn in).
  - In `exporter.ts:35-38`, `if (raster) cellLayers.push({ cell: c, raster })` skips any cell that has no persisted cell-canvas doc.
  - In `compositor.ts:122-172`, `paintPage` computes `fronts = layers.slice(i + 1)` from `opts.cellLayers` (NOT `opts.cells`!) and then draws borders for unlayered cells *after* all layered cells (line 171) with **no** front-cell gap clip or §6.38g gap line.
- **Failure scenario:** User creates Cell 1 (draws inside Cell 1's canvas), places an empty (or page-inked) Cell 2 overlapping Cell 1 in front. On screen, Cell 1's art and border are clipped by Cell 2 + gap and show the separation line. In exported PNG / CBZ / PDF / Webtoon, Cell 2 is absent from `cellLayers`, so Cell 1's art/border bleed right under Cell 2 with no clip and no gap line (violating export == screen parity). Also, if Cell 1 has no cell-canvas ink and Cell 2 (in front, opaque) does, line 171 draws Cell 1's border *on top of* Cell 2's art!
- **Required fix:**
  - Make `paintPage` iterate `cells` in array (z-order) sequence, looking up each cell's optional `OffscreenCanvas | null` from a `Map<string, OffscreenCanvas>` (or `{ cell, raster: OffscreenCanvas | null }[]`).
  - Compute `fronts = cells.slice(i + 1)` from `cells` so every cell (whether or not it has cell-canvas ink) clips behind cells by `offsetPolygon(front.shape, gap)`, draws its border in true z-order inside that clip, and draws the §6.38g separation line.
- **Verification test:** Add a check in `e2e/m5-export.mjs` (or `e2e/cells-manage.mjs`) with an inked behind cell overlapped by a never-opened front cell, asserting `exportPagePngBytes` pixels match the live canvas in the overlap + gap band.

---

### - [x] `BUG-06` (High): `PagePersistence.saveNow()` permanently loses dirty tile snapshots when a write fails, and `OpfsStore.read()` masks I/O errors as missing files — fixed in `3d02acf`; tests: packages/engine/test/storage.test.ts (failed write stays pending, retry writes it)
- **Where:** `packages/engine/src/storage/persistence.ts:98-128`; `apps/web/src/lib/store.ts:25-33`.
- **Root cause:**
  1. `saveNow()` copies `this.pending` into `queue` and immediately calls `this.pending.clear()` (line 106) *before* encoding or writing. If `codec.encode()` or `store.write()` rejects, `saveNow()` catches and sets status `"error"`, but `this.pending` is now empty — a subsequent retry or `Ctrl+S` writes `meta.json` and reports `"saved"` without ever writing the lost tiles.
  2. Concurrent `saveNow()` calls are not serialized: if a manual `saveAll()` runs while a debounced `saveNow()` is mid-await, the second call can finish `meta.json` before the first finishes writing tiles, or race on `dirtyMeta`.
  3. `OpfsStore.read()` has `catch { return null; }`, treating transient read/lock errors identically to `NotFoundError` (violating DESIGN §11: *"A failed/empty restore must never overwrite a stored doc"*).
- **Required fix:**
  - Serialize `saveNow()` via an in-flight promise chain.
  - Keep entries in `this.pending` until each tile's `store.write` succeeds (only delete `key` if `this.pending.get(key) === data`, so newer `markDirty` snapshots arriving mid-save are preserved!), or re-seed failed entries back into `this.pending` without clobbering newer snapshots.
  - In `OpfsStore.read()`, return `null` **only** when `(err as DOMException)?.name === "NotFoundError"` (or `TypeMismatchError`); rethrow real I/O errors.
- **Verification test:** Add a unit test in `packages/engine/test/storage.test.ts` where `store.write` fails once and succeeds on retry: verify the second `saveNow()` writes the previously failed dirty tiles rather than dropping them.

---

### - [x] `BUG-07` (High): `visibilitychange` and `__gpen.drawFrame()` multiply concurrent `requestAnimationFrame` loops — fixed in `65df175`; covered by the existing e2e suites (rotation/m4b/m3/m2) + gates 221/6/303
- **Where:** `apps/web/src/ui/CanvasView.tsx:151`, `223`, `226-229`, `983`.
- **Root cause:** `frame()` unconditionally schedules `raf = requestAnimationFrame(frame)` at the end. Calling `frame()` directly from `onVis` (`visibilitychange`) or `window.__gpen.drawFrame()` while a `raf` is already pending starts an additional parallel rAF loop on every invocation; `raf` is overwritten with only the latest handle.
- **Required fix:** Split `drawOnce()` (synchronous render of one frame, used by `__gpen.drawFrame` and `onVis`) from the rAF loop scheduler (or guard with `if (raf) cancelAnimationFrame(raf)` before scheduling). (Combines cleanly with `PERF-02` demand-driven rendering.)
- **Verification test:** E2E or unit check confirming multiple `drawFrame()` / `visibilitychange` calls never result in >1 pending rAF callback per VSync.

---

### - [x] `BUG-08` (High): Imported `.gtoolkit` stamp masks are wiped out immediately by `Editor`'s tool-sync `useEffect` — fixed in `65df175`; covered by the existing e2e suites (rotation/m4b/m3/m2) + gates 221/6/303
- **Where:** `apps/web/src/ui/Editor.tsx:270-278`, `312-326`.
- **Root cause:** `pickTool(id)` calls `editor.surface.page.setStampMask(spec.renderer === "stamp" ? resolveStampMask(spec) : null)` (which resolves `<packId>:<assetId>` from `assetMasks.current`), and then calls `setTool(id)`. That state update triggers the `useEffect` at lines 312–319, which sets `setStampMask(spec.renderer === "stamp" && userStampId ? stampMasks.current.get(userStampId) ?? null : null)` — completely ignoring `assetMasks.current`! Whenever `userStampId` is `null`, imported pack stamp tools immediately revert to `null` (dot fallback).
- **Required fix:** Use `spec.renderer === "stamp" ? resolveStampMask(spec) : null` in the `useEffect` at line 316 (and include `packsVersion` in its dependency array so re-importing a pack refreshes active masks).
- **Verification test:** Add a check in `e2e/m3-tools.mjs` (or `packages/engine/test/tools.test.ts` + E2E): import a `.gtoolkit` pack containing a non-circular PNG stamp asset (with `userStampId === null`), select that pack's stamp tool, paint a dab, and assert the non-circular mask pixels rendered rather than the round fallback dot.

---

### - [x] `BUG-09` (Medium): Selection effects, Delete, Cut, and Paste bypass Undo/Redo and corrupt tile-diff `History` — fixed in `65df175`; covered by the existing e2e suites (rotation/m4b/m3/m2) + gates 221/6/303
- **Where:** `apps/web/src/lib/selectionOps.ts:15-80`; `apps/web/src/lib/clipboard.ts:37-127`; `apps/web/src/ui/Editor.tsx:444-450`, `562-567`.
- **Root cause:**
  1. **Raster mutations without `History`:** `recolorSelection`, `invertSelection`, `flipSelection`, `rotateSelection`, `stretchSelection`, `eraseSelection`, `eraseShapeSelection`, `copySelection(..., true)`, `copyShapeSelection(..., true)`, `copyMaskSelection(..., true)`, and `pasteRasterAt` mutate `s.page.grid` directly without pushing a `Command` to `s.page.history`. Users cannot undo them, AND pressing `Ctrl+Z` afterward restores *only* the tiles touched by the *prior* brush stroke — partially reverting overlapping tiles and leaving torn/corrupted raster state!
  2. **Vector mutations without `commitVector`:** Cutting a balloon/text (`Editor.tsx:444-450`), pasting objects (`clipboard.ts:110-126`), and picking a user page template (`Editor.tsx:562-567`) do not call `editor.commitVector(...)`.
- **Required fix:**
  - Add a helper (e.g. `runRasterEdit(surface, label, fn)` in `Page` or `lib/`) that calls `grid.beginBatch()`, executes `fn(grid)`, snapshots the after-state of touched tiles for deterministic `redoApply: (g) => g.restoreTiles(after)`, builds the command via `makeStrokeCommand`, pushes it to `page.history`, and notifies dirty tiles. Route all selection effects, raster cut/delete, and raster paste through it.
  - Wrap vector object cut, `pasteObjects`, and `UserTemplateList` `onPick` in `snapshotScene` + `commitVector` (and clear `selectedCellId` on template apply).
- **Verification test:** Unit/E2E tests verifying `Ctrl+Z` / `Ctrl+Y` cleanly undo and redo: (a) a magic-select flip/recolor/delete after a brush stroke without tile tearing, (b) raster cut & paste, and (c) balloon cut & paste.

---

### - [x] `BUG-10` (Medium): Balloon `"rounded"` and `"shout"` tails self-intersect into bowties, and `fitFontSize` ignores horizontal word overflow — fixed in `3d02acf`; tests: packages/engine/test/objects.test.ts (tail monotonic walk; fitFontSize width)
- **Where:** `packages/engine/src/objects/geometry.ts:83-101`, `119-134`, `165-178`.
- **Root cause:**
  1. `"rounded"` tail (lines 93–98): `q1`/`q2` interpolate from `a` (`t = 0`) to `p2` (`t = 1`), but the loop runs `for (let i = N - 1; i >= 1; i--)`, emitting `B(11/12)` (at `p2`) right after `a`, walking *backward* toward `a` (`B(1/12)`), and then jumping back to `p2` (`pts.push(p2, p1)`). Also, both sides share the exact same single midpoint `ctrl`, collapsing tail thickness near the tip; offset `ctrl` slightly toward `p1`/`p2` (or iterate `i = 1; i < N; i++` with distinct side control points) so the tail tapers smoothly without self-crossing.
  2. `"shout"` tail (line 133): `zig(a, p2, 6, 9)` already walks from `a` to `p2`; `.reverse()` flips it to `p2 → a`, jumping from `a` to `p2` and back to `a` before closing to `p1` (`.slice(1)` without `.reverse()` walks cleanly `p1 → a → p2 → p1`).
  3. `fitFontSize` (lines 173–176): checks `lines.length * lineHeight() <= maxHeight` but **never** verifies `lines.every((l) => measure(l, size) <= maxWidth)`. A single long word (`"CRASH!"`) wider than `maxWidth` stays at full `fontSize` and overflows horizontally out of the balloon.
- **Required fix:** Fix loop direction / remove `.reverse()` in `tailPolylines`, and require both `lines.length * lineHeight() <= maxHeight` and `lines.every((l) => measure(l, size) <= maxWidth)` in `fitFontSize`.
- **Verification test:** Unit tests in `packages/engine/test/objects.test.ts` verifying (a) `"rounded"` and `"shout"` tail polylines have no self-intersecting jump edges and progress monotonically `p1 → a → p2`, and (b) `fitFontSize` shrinks a single wide word until `measure(word, size) <= maxWidth`.

---

### - [x] `BUG-11` (Medium): `growMask` near top/left page border produces negative coords that corrupt packed `Uint32Array` edges — fixed in `3d02acf`; tests: packages/engine/test/selection.test.ts (grow at (1,1): non-negative bounds, clean edge packing)
- **Where:** `packages/engine/src/raster/selection.ts:35-47`, `172-196`.
- **Root cause:** `growMask(m, r)` returns `tighten(m.ox - pad, m.oy - pad, w, h, cur)` without clamping to `>= 0` (or page width/height), and assumes `r` is a positive integer (`const pad = r` — fractional `r` breaks `Uint8Array(w * h)` indexing). When `m.ox < pad` or `m.oy < pad`, `px` or `py` is negative; in `edgesOf()`, `((px << 16) | py) >>> 0` bitwise-ORs a negative signed 32-bit `py` (`0xffff_fffe`), wiping out `px` in the upper 16 bits (`x` decodes as `65535`).
- **Required fix:** `r = Math.floor(r)`; clamp dilated mask bounds to `[0, pageW) × [0, pageH)` (pass optional grid bounds or clamp `ox >= 0, oy >= 0`), and mask `((px & 0xffff) << 16) | (py & 0xffff)` in `edgesOf`.
- **Verification test:** Unit test in `packages/engine/test/selection.test.ts`: select ink at `(1, 1)`, call `growMask(m, 4)`, and assert `grown.ox >= 0`, `grown.oy >= 0`, and every packed `e` in `grown.edge` has `(e >>> 16) < 100` and `(e & 0xffff) < 100`.

---

### - [ ] `BUG-12` (Medium): Stale `Escape` key closure & unclosable modals in `Editor.tsx`
- **Where:** `apps/web/src/ui/Editor.tsx:118-133`, `175`, `606`.
- **Root cause:**
  - `onKey` reads `toolSettingsFor` and `showCellOutline`, but line 175's `useEffect` dependency array (`[editor, version, packsVersion, showPacks, showStampEditor, showExport]`) omits both! Long-pressing a tool button sets `toolSettingsFor` without bumping `version`, so pressing `Escape` runs the stale closure where `toolSettingsFor === null` and fails to close the popup.
  - `showTemplates`, `showRepeatBuilder`, `addCellPage`, and `SidePanel`'s `tplFor` (`PageTemplatePopup`) are missing from `Escape` handling altogether.
  - Pressing `Escape` while an export is actively running (`exporting !== null`) closes `showExport` (line 126), inconsistent with line 606 (`if (!exporting) setShowExport(false)`).
- **Required fix:** Handle `Escape` consistently across all modals/popups (`showPacks`, `showStampEditor`, `toolSettingsFor`, `showExport` only when `!exporting`, `showCellOutline`, `showTemplates`, `showRepeatBuilder`, `addCellPage`, `PageTemplatePopup`) with accurate dependencies or a ref-backed handler so `onKey` is never stale.
- **Verification test:** E2E checks in `e2e/m3-tools.mjs` / `e2e/a11y-keyboard.mjs`: open `ToolSettingsPopup` via long-press (without clicking anything else) and press `Escape` → popup closes; open `AddCellModal` / `RepeatCellBuilder` / `showTemplates` and press `Escape` → closes.

---

### - [x] `BUG-13` (Medium): Deleting books, pages, or cells leaks raster tile files in storage & bloats backups; undoing after `removePage` resurrects zombie pages — fixed in `3d02acf`; tests: e2e/m2-books-cells.mjs (page removal purges docs, undo drops entries) + deleteBook purge in library.ts
- **Where:** `packages/engine/src/library.ts:50-53`; `apps/web/src/lib/editor.ts:92-114`, `181-193`; `apps/web/src/ui/Editor.tsx:70-77`, `384-393`; `packages/engine/src/storage/persistence.ts:94-99`.
- **Root cause:**
  1. `LibraryStore.deleteBook(id)` removes only `books/<id>/book.json` and the index entry — **never** `docs/<id>--*/...`! Likewise `BookEditor.removePage` and `deleteCellAt`/`removeSelected` never remove `docs/<bookId>--<pageId>*` (or `--<cellId>`) from `store`, nor cancel any pending 700 ms debounce timer on `PagePersistence` (which can fire *after* deletion and write tiles back to disk!). `backupBytes()` zips `store.list("")`, so every deleted book/page/cell remains in OPFS/IDB and every backup zip forever. (Note: for cell delete, since cell delete is vector-undoable in session, either purge orphaned cell docs when the book closes / is deleted, or keep cell tiles until book/page delete — at minimum `deleteBook` and `removePage` MUST purge their `docs/` trees and cancel `PagePersistence` timers!)
  2. `BookEditor.removePage(pageId)` does not purge `this.vecUndo` / `this.vecRedo` entries for `pageId`. Pressing `Ctrl+Z` afterward calls `applyScene(deletedPageId, ...)`, which calls `this.pageVector(deletedPageId)` — re-creating `this.book.pages[deletedPageId]` without adding it to `this.book.pageOrder`, producing a corrupt `BookFile`!
- **Required fix:**
  - Add `dispose()` / `cancel()` on `PagePersistence` to clear its pending timer.
  - Purge `docs/<bookId>--...` files in `LibraryStore.deleteBook(id)` and `docs/<bookId>--<pageId>...` in `BookEditor.removePage(pageId)` (after cancelling surface persistence timers).
  - Filter `vecUndo` and `vecRedo` to drop entries with `cmd.pageId === pageId` inside `removePage` (or make `removePage` itself book-undoable).
- **Verification test:** Unit tests in `packages/engine/test/storage.test.ts` / `e2e/m2-books-cells.mjs` asserting: (a) after drawing on a book and deleting the book, `store.list("docs/")` contains zero files for that book (and `backupBytes` excludes them), and (b) editing cells on Page 2, deleting Page 2, and pressing `Ctrl+Z` does not create an orphan key in `book.pages`.

---

### - [x] `BUG-14` (Medium): Parented child `TextObject` bugs on balloon delete, object copy/paste, and inline double-click edit — fixed in `65df175`; covered by the existing e2e suites (rotation/m4b/m3/m2) + gates 221/6/303
- **Where:** `apps/web/src/ui/Editor.tsx:395-404`, `440-452`; `apps/web/src/lib/clipboard.ts:110-126`; `apps/web/src/ui/CanvasView.tsx:939-948`.
- **Root cause:**
  1. Deleting or cutting a parent `BalloonObject` leaves any child `TextObject` (`o.parent?.id === balloon.id`) with a dangling `parent.id`; `compositor.ts` then falls back to `o.x, o.y` (its stale pre-parenting coords), making the text jump across the page (or if the user expected children of the bubble to delete/detach in place, it neither deletes nor freezes world coords via `textWorldFrame`).
  2. Copying/pasting objects (`pasteObjects` in `clipboard.ts`) assigns fresh IDs without remapping `parent.id` when both a balloon and its child text are in the clip (and copying a balloon in `Editor.tsx:440` doesn't include or detach child text cleanly).
  3. `openTextEdit` in `CanvasView.tsx:939-948` positions the inline `<textarea>` at `view.ox + o.x * view.scale, view.oy + o.y * view.scale`. For a parented `TextObject` whose parent balloon was moved, `o.x`/`o.y` are stale; the `<textarea>` opens far away from the text!
- **Required fix:**
  - In `openTextEdit`, compute world top-left from `textWorldFrame(o, parent)` when `o.parent` is present.
  - Decide and document in `DESIGN.md` consistent parent-delete semantics (either delete child text objects with their parent bubble — matching "text objects are children of bubbles" in §6.38i — or detach them at their current `textWorldFrame` world coords), and apply the same rule on cut/copy/paste (remapping `parent.id` when copied with parent).
- **Verification test:** E2E check in `e2e/m4-letter.mjs`: parent a text object to a bubble, drag the bubble +200 px, double-click the child text → `<textarea>` opens over the moved bubble; delete the bubble (and undo!) → consistent behavior with no jumping orphan text.

---

### - [x] `BUG-15` (Medium): `apps/stylus-lab` shifts strokes 380 px right on first move due to missing canvas offset subtraction — fixed in `65df175`; covered by the existing e2e suites (rotation/m4b/m3/m2) + gates 221/6/303
- **Where:** `apps/stylus-lab/src/main.ts:53-56`, `92-100`, `149-153`; `apps/stylus-lab/index.html:11`.
- **Root cause:** `<aside>` is 380 px wide on the left (`mainC.getBoundingClientRect().left === 380`). `pointerdown` uses `toCanvas(pe)` which subtracts `r.left` and `r.top`, initializing `st.last` and `st.smooth` in canvas-local coords. `handleMove` then calls `const s = toSample(raw)` (`packages/engine/src/input/probe.ts:61`), which sets `s.x = raw.clientX, s.y = raw.clientY` (viewport coords, **not** subtracting `r.left`/`r.top`!), jumping every stroke 380 px right as soon as the pointer moves!
- **Required fix:** Offset `s.x -= r.left` and `s.y -= r.top` in `apps/stylus-lab/src/main.ts` before smoothing and drawing.
- **Verification test:** Smoke test or unit helper check verifying a stroke at `clientX = 500` with `r.left = 380` draws at canvas `x = 120 * dpr` on both `pointerdown` and `pointermove`.

---

### - [ ] `BUG-16` (Medium): Unsaved edits lost on browser Back, hash navigation, tab close, or within 500 ms of cell-view transform
- **Where:** `apps/web/src/main.tsx:31-45`; `apps/web/src/ui/CanvasView.tsx:370-373`, `1005-1009`; `apps/web/src/lib/editor.ts:221-243`, `331-334`.
- **Root cause:**
  1. Clicking the topbar `← Library` button awaits `editor.saveAll()`, **but** navigating via browser Back/Forward, `#/storage` link inside Export modal (`Editor.tsx:628`), or closing/reloading the tab unmounts `Editor` without flushing `dirtyByDoc` into `PagePersistence` or calling `editor.saveAll()`.
  2. `BookEditor.saveAll()` calls `s.persist.saveNow()` for all surfaces, **without** first draining `this.dirtyByDoc` (if strokes dirtied tiles since the last compositor `frame()`, `dirtyByDoc` still holds keys not yet passed to `persist.markDirty`!) and without calling `s.page.endStroke()` on an in-progress stroke.
  3. On `CanvasView` unmount (line 1008), `if (cellSaveTimer) clearTimeout(cellSaveTimer)` cancels the 500 ms debounced `editor.saveBook()` after a cell-view pan/zoom/rotate instead of flushing it!
- **Required fix:**
  - In `BookEditor.saveAll()`, finish any active stroke (`s.page.endStroke()`), flush all keys in `dirtyByDoc` into `persist.markDirty`, and then await all `persist.saveNow()` + `saveBook()`.
  - On `CanvasView` unmount, if `cellSaveTimer` is active, clear it and immediately call `void editor.saveBook()`.
  - In `main.tsx` (when closing/switching a `BookEditor`) and on `pagehide` / `visibilitychange` (when `document.hidden` becomes true), trigger `void editor.saveAll()`.
- **Verification test:** E2E check: draw a stroke (or alt-wheel zoom a cell view) and immediately trigger `location.hash = "/"` (without waiting 700 ms and without clicking `← Library`), reopen the book, and assert the stroke / cell transform persisted.

---

NOTE (65df175): the synchronous revokeObjectURL race is fixed (10s deferred revoke in downloadBytes); the window.prompt() replacement is still open.
### - [ ] `BUG-17` (Low/Medium): Desktop Electron `window.prompt()` failure & Safari/Firefox synchronous `URL.revokeObjectURL` race
- **Where:** `apps/web/src/ui/Editor.tsx:215-218`, `377-382`; `apps/web/src/lib/exporter.ts:120-128`; `apps/stylus-lab/src/main.ts:267-273`.
- **Root cause:**
  1. `Editor.tsx:216` uses `prompt("Template name:", ...)` for "Save as template". Electron intentionally does not support `window.prompt()` (returns `null` / throws), breaking template saving in `apps/desktop`.
  2. `downloadBytes()`, `exportCorePack()`, and `stylus-lab`'s `download()` call `URL.revokeObjectURL(a.href)` synchronously on the line immediately after `a.click()`. In Safari/WebKit and Firefox, `a.click()` initiates blob navigation asynchronously, so immediate revocation races and can cause aborted or 0-byte downloads.
- **Required fix:**
  - Replace `window.prompt()` in "Save as template" with a small inline React modal/input (matching `NewBookModal`), with proper `role="dialog"` + `Escape` handling.
  - Defer `URL.revokeObjectURL(url)` via `setTimeout(() => URL.revokeObjectURL(url), 10_000)` (and reuse `downloadBytes` in `exportCorePack`).
- **Verification test:** E2E check in `e2e/m2-books-cells.mjs` or `e2e/a11y-keyboard.mjs` exercising the new "Save as template" dialog without `page.on("dialog")`.

---

### - [x] `BUG-18` (Low/Medium): `PngCodec` 8-bit premultiplied-alpha degradation across save/reload cycles — fixed in `3d02acf`; tests: packages/engine/test/pngStraight.test.ts (bit-exact round-trip incl. every alpha 1..254)
- **Where:** `apps/web/src/lib/store.ts:115-132`.
- **Root cause:** `TileGrid` stores **straight (non-premultiplied)** RGBA. `PngCodec.encode` uses Canvas2D `putImageData` → `convertToBlob`, and `PngCodec.decode` uses `createImageBitmap` → Canvas2D `drawImage` → `getImageData`. Canvas2D backing stores hold 8-bit **premultiplied** RGBA, so every encode/decode cycle quantizes RGB channels of low-alpha pixels (`airbrush`, `soft brush`, `pastel`, `chalk`, soft rims). Also check `createImageBitmap(blob, { premultiplyAlpha: "none", colorSpaceConversion: "none" })` or pure PNG encode/decode (note: `fflate` is already a dependency of `@gutterpen/engine` — a tiny pure-TS PNG encoder/decoder using `fflate` `zlibSync`/`unzlibSync` is ~60 lines, 100% lossless on straight-alpha 8-bit RGBA, zero `OffscreenCanvas` allocations, works in Node tests AND Safari 16.0+!).
- **Required fix:** Replace `OffscreenCanvas` 2D round-tripping in `PngCodec` (at least for `TileCodec` 256×256 RGBA tiles, or via a lossless straight-alpha PNG codec in `@gutterpen/engine` using `fflate`) so `decode(await encode(tile))` is **bit-exact** for all `[r, g, b, a]` values including `a = 1..254`!
- **Verification test:** Add a unit/E2E test encoding and decoding a tile containing low-alpha pixels (e.g. `[200, 60, 90, 3]`, `[40, 90, 160, 12]`) and asserting exact byte equality (`decoded === original`).

---

NOTE (65df175): sub-items 1, 2, 6, 7 are done; 3 (ensureSurface dedupe) and 4 (StampEditor) remain.
### - [ ] `BUG-19` (Low): Assorted UI & state edge cases
- **Where & fixes:**
  1. **`duplicateCellAt` drops border & clip properties** (`apps/web/src/ui/Editor.tsx:78-90`): `makeCell` only receives `transform`, resetting `border` (width, color, style, nibAngle, texture) and `clipOverlying` to defaults. Pass `border: JSON.parse(JSON.stringify(src.border))` and `clipOverlying: src.clipOverlying` (and clamp the duplicated shape/offset so the duplicate is visibly offset or clearly selected).
  2. **`BookEditor.duplicatePage` sets stale `canvasDocId`** (`apps/web/src/lib/editor.ts:200-202`): `const newId = newCellId(); return { ...c, id: newId, canvasDocId: newId + "-canvas" };` (currently uses old `c.id + "-canvas"`).
  3. **`BookEditor.ensureSurface` concurrent-load race** (`apps/web/src/lib/editor.ts:251-282`): deduplicate concurrent calls for the same `docId` using an `inFlight = new Map<string, Promise<void>>()` so two overlapping awaits don't instantiate two `Surface` objects for one `docId`.
  4. **`StampEditor` invisible checkerboard & invalid scratch tools** (`apps/web/src/ui/StampEditor.tsx:41-46`, `133`): `ctx.putImageData` overwrites the checkerboard drawn onto `ctx` with transparent `(0,0,0,0)` pixels (making the checkerboard invisible — composite via an offscreen canvas + `drawImage`, or style the `<canvas>` CSS background with a repeating checkerboard gradient!), and filter `core.magic` and `core.stamp` out of `stampTools`.
  5. **`IncrementalDabber` vs `samplesToDabs` first-dab `angle` mismatch** (`packages/engine/src/raster/stroke.ts:52-55` vs `73-75`): `IncrementalDabber.push` emits dab 0 with `angle: undefined` (`0`), whereas `samplesToDabs(..., false)` (used by `Page` redo!) sets dab 0's `angle` to `atan2(samples[1] - samples[0])`. Make `samplesToDabs(..., false)` match `IncrementalDabber` (or defer dab 0 for angle-dependent brushes) so live == redo is pixel-exact even for diagonal `ribbon` and `smudge` strokes! — fixed in `3d02acf` (dab 0 carries no angle; live == redo)
  6. **Stuck `spaceDown` pan lock** (`apps/web/src/ui/CanvasView.tsx:236-240`): ignore `Space` `keydown` when target is an `INPUT`/`TEXTAREA`/`SELECT`, and reset `spaceDown = false` on `window` `blur`.
  7. **Remove accidental tracked 0-byte file `[`** at repo root (`/home/isaiah/dev/gutterpen/[`): `git rm '['` — done in `d4e20df`.

---

## Section B — Performance & Memory (`PERF-01` – `PERF-05`)

### - [ ] `PERF-01` (High): `PageThumb` reloads & decodes every page in the book from disk on every UI `bump()`
- **Where:** `apps/web/src/ui/Editor.tsx:341`, `1669-1713`.
- **Root cause:**
  - `<PageThumb>` has `useEffect(..., [editor, pageId, version])`. Every `bump()` (selecting a cell, toggling modes, changing slider values, wand click, undo/redo) triggers `PagePersistence.load()` from OPFS/IndexedDB for **every page in the book**, decoding all PNG tiles and allocating `3 × 14 MB` (`Uint8ClampedArray` + `ImageData` + `1600×2200 OffscreenCanvas`) **per page** (~42 MB × `N` pages per UI interaction!).
  - Furthermore, for the active page whose autosave is debounced 700 ms, reading from disk renders stale ink in the thumbnail.
  - Line 341 (`useEffect(() => { void loadUserStamps(); }, [loadUserStamps, version])`) also re-reads `stamps/index.json` on every `bump()`.
- **Required fix:**
  - Track a per-page revision counter on `BookEditor` (incremented only when *that* page's raster or vector scene changes) and pass `pageRev` (not global `version`) to `PageThumb`, debouncing thumb redraws (e.g. 150–250 ms).
  - If `editor.surfaces.get(docId)` is already open in memory, render the thumbnail from its live `TileGrid` (or cached `OffscreenCanvas` downscaled straight into the `120×165` thumb canvas without allocating a temporary `1600×2200` `OffscreenCanvas` every time).
  - Load user stamps only on `editor` mount and when a stamp is saved/deleted (not on `version`).
- **Verification test:** Unit or E2E probe asserting that clicking between modes / selecting a cell on Page 1 triggers **0** `store.read` calls for Page 2..N thumbnails.

---

### - [ ] `PERF-02` (High): Unconditional 60–120 Hz full-page Canvas2D redraw loop when completely idle
- **Where:** `apps/web/src/ui/CanvasView.tsx:151-224`; `apps/web/src/lib/compositor.ts:123-189`, `458-489`.
- **Root cause:** `CanvasView` runs a perpetual `requestAnimationFrame` loop calling `drawFrame()` 60–120 times per second even when nothing has changed and no marching ants are active. Every frame recomputes `O(C²)` `offsetPolygon` + `Path2D` clip regions, hashes jagged/textured borders, composites full-page `OffscreenCanvas` layers, and runs iterative `fitFontSize` (`ctx.measureText` loops) for every balloon.
- **Required fix:**
  - Make `CanvasView` demand-driven: expose a `scheduleFrame()` function that requests a single `requestAnimationFrame` if one isn't already queued.
  - Trigger `scheduleFrame()` on: dirty raster tiles (`editor.hooks` / stroke events), scene/chrome changes (`version` prop via a lightweight `useEffect(() => scheduleFrame(), [version])` or `editor.hooks.onPageSceneChanged`/`onSurfacesChanged`), viewport changes (`subscribeView`), `ResizeObserver`, `visibilitychange`, and async cell-raster load completion.
  - Only keep ticking (e.g. every ~90 ms) while `editor.selectionMask` or `editor.selectionShape` is non-null (for marching-ants animation).
  - Memoize wrapped lines + fitted font size for balloons (`drawLetteringInBox`) keyed by `(content, fontFamily, fontSize, bold, allCaps, smallCaps, autoFit, boxW, boxH)`.
- **Verification test:** Add an E2E check verifying that over a 300 ms idle window (no input, no active selection ants), `drawFrame` executes ≤ 2 times rather than ~18–36 times, while strokes, view controls, and marching ants still repaint immediately (and `__gpen.drawFrame()` still renders synchronously on demand for existing E2E specs!).

---

### - [ ] `PERF-03` (High): Unbounded memory growth in `BookEditor.surfaces` and `CanvasView` `rasters` cache
- **Where:** `apps/web/src/lib/editor.ts:48`, `251-282`; `apps/web/src/ui/CanvasView.tsx:97-131`, `161-169`.
- **Root cause:** Every visited page and cell canvas stays in `BookEditor.surfaces` forever (each holding up to 14 MB of RGBA tiles + up to 60×256 KB undo snapshots), and `CanvasView`'s `rasters` map retains a 14 MB `OffscreenCanvas(1600, 2200)` for every visited surface and cell layer. Multi-page books will exhaust iOS `WKWebView` canvas/heap budgets (`DESIGN.md` §6.19).
- **Required fix:**
  - Evict `CanvasView` `OffscreenCanvas` entries that do not belong to `editor.activePageId` (and shrink evicted canvases via `c.width = 0; c.height = 0` before deleting from `rasters` / `fullyBlitted` so Chromium/WebKit free GPU backing stores immediately).
  - Bound `BookEditor.surfaces` with an LRU policy (e.g. keep active surface + active page's open cell surfaces + last ~6 recently used surfaces; before evicting an inactive surface, flush its `dirtyByDoc` and await `persist.saveNow()`).
- **Verification test:** Unit test opening 20 pages sequentially in `BookEditor`, verifying `editor.surfaces.size` stays ≤ the configured cap and evicted pages cleanly reload their drawn ink when revisited.

---

### - [ ] `PERF-04` (Medium): Per-pixel tuple & string-key allocations in the software brush and flood-fill hot paths
- **Where:** `packages/engine/src/raster/tileGrid.ts:17`, `27-64`; `packages/engine/src/raster/dab.ts:23-121`, `144-163`.
- **Root cause:**
  - `TileGrid` stores tiles in `Map<string, Uint8ClampedArray>` keyed by `` `${tx},${ty}` ``.
  - Every pixel inside every dab calls `grid.getPixel(px, py)` (allocating a 4-element `[r, g, b, a]` array + string key) and `grid.setPixel(...)` (building `` `${tx},${ty}` `` **3 times** per pixel!). A single radius-40 dab (~5,000 px) creates ~5,000 temporary arrays and ~20,000 strings.
- **Required fix:**
  - Store tiles internally in a flat array indexed by `ty * this.cols + tx` (`(Uint8ClampedArray | undefined)[]`) and track dirty/batch tiles by integer tile index (converting to `"tx,ty"` strings only at the `takeDirty()` / `endBatch()` / `snapshotTiles()` boundary so the external `TileGrid` API stays 100% compatible!).
  - Add a zero-allocation `blendPixel` / direct buffer access path on `TileGrid` used by `deposit()` and `stampDab()` so stamping allocates **zero** objects/strings per pixel.
- **Verification test:** Existing 31 raster + 23 tools tests stay green, plus a micro-benchmark / unit test stamping a 50-dab radius-30 stroke verifying output pixel identity and clean execution (<25 ms).

---

### - [ ] `PERF-05` (Medium): Lazy-load `pdf-lib` to eliminate the 850 KB initial bundle warning
- **Where:** `apps/web/src/lib/exporter.ts:7`, `100-118`.
- **Root cause:** Static `import { PDFDocument } from "pdf-lib"` pulls ~550 KB of minified PDF machinery into the main entry chunk (`dist/assets/index-*.js` = `850.66 kB`), triggering Vite's >500 kB chunk warning even when users never export PDF.
- **Required fix:** Replace the top-level import in `exporter.ts` with `const { PDFDocument } = await import("pdf-lib");` inside `exportBookPdfBytes()`.
- **Verification test:** `pnpm build` produces **zero** Vite >500 kB chunk warnings on `apps/web`, and `e2e/m5-export.mjs` PDF export checks pass.

---

## Section C — Security (`SEC-01` – `SEC-05`)

### - [x] `SEC-01` (High): Sibling-directory prefix path traversal in Electron static HTTP server — fixed in `d4e20df`; tests: apps/desktop/test/server.test.ts (sibling-prefix literal + %2e%2e → 403)
- **Where:** `apps/desktop/src/server.ts:38-44`; `apps/desktop/test/server.test.ts`.
- **Root cause:** `const root = normalize(rootDir)` does not guarantee a trailing path separator (`main.ts` passes `.../apps/web/dist`), and line 43 checks `if (!filePath.startsWith(root))`. Requesting `/../dist-secrets/key.pem` resolves `filePath` to `.../apps/web/dist-secrets/key.pem`, which starts with `.../apps/web/dist` and bypasses the 403 guard!
- **Required fix:** Use `const root = resolve(rootDir)` and `const filePath = resolve(root, "." + urlPath)` (after rejecting NUL bytes), and enforce `if (filePath !== root && !filePath.startsWith(root + sep)) { res.writeHead(403).end("forbidden"); return; }`.
- **Verification test:** Add a test in `apps/desktop/test/server.test.ts` creating a sibling directory `<tmp>-sibling/secret.txt` next to `<tmp>`, requesting `/../<basename>-sibling/secret.txt` (both literal and `%2e%2e` URL-encoded), and asserting HTTP `403`.

---

### - [x] `SEC-02` (High): Electron main-process hardening (`sandbox`, navigation lock, CSP, IPC & `dav-fetch` SSRF / SFTP filename validation) — fixed in `d4e20df`; tests: apps/desktop/test/sftp.test.ts (unsafe names) + full e2e green under the CSP meta
- **Where:** `apps/desktop/src/main.ts:19-31`; `apps/desktop/src/ipc.ts:6-46`; `apps/desktop/src/sftp.ts:53-56`; `apps/web/index.html:1-7`.
- **Root cause:**
  1. `main.ts` omits explicit `sandbox: true` in `webPreferences`, and attaches no `will-navigate` or `setWindowOpenHandler` restrictions on `win.webContents`.
  2. `ipc.ts` does not validate `e.senderFrame` origin, does not restrict `desktop:dav-fetch` to `http:` / `https:` URLs (open arbitrary-URL fetch primitive in Node), and passes `name` straight to `sftpWrite` (`joinRemote(dir, name)` in `sftp.ts:53` allows `../../...` path traversal on the remote SFTP server!).
  3. `apps/web/index.html` defines no Content-Security-Policy (`<meta http-equiv="Content-Security-Policy" ...>`).
- **Required fix:**
  - Set `sandbox: true` in `BrowserWindow` `webPreferences`.
  - Block unexpected `will-navigate` navigations away from the app's loopback/dev origin; restrict `setWindowOpenHandler` (allow Google OAuth popup `https://accounts.google.com/...` if needed or deny unexpected origins).
  - In `ipc.ts`: verify sender origin matches the app's origin; in `desktop:dav-fetch`, validate `new URL(req.url).protocol` is `"http:"` or `"https:"` and method is in `["PROPFIND", "MKCOL", "PUT", "GET", "DELETE", "OPTIONS", "HEAD"]`; in `sftpWrite` (`sftp.ts:joinRemote`), reject `name` containing `/`, `\`, `..`, or control characters.
  - Add a compatible `<meta http-equiv="Content-Security-Policy">` to `apps/web/index.html` (allowing `'self'`, `blob:`, `data:` for SVG cursors/images, inline styles used by React, and `https:`/`http:` `connect-src` for user-configured WebDAV / Google Drive endpoints — verify all 15 E2E specs pass under the CSP!).
- **Verification test:** Unit tests in `apps/desktop/test/sftp.test.ts` rejecting `../escape.cbz` in `sftpWrite`, unit test for `dav-fetch` URL/method validation, and full `pnpm test:e2e` green with the CSP active.

---

### - [x] `SEC-03` (High): SFTP client (`ssh2`) accepts any SSH host key without verification (MITM vulnerability) — fixed in `d4e20df`; tests: apps/desktop/test/sftp.test.ts (TOFU record/match/change + file persistence)
- **Where:** `apps/desktop/src/sftp.ts:59-82`; `apps/web/src/ui/StoragePage.tsx:324-351`.
- **Root cause:** `conn.connect(...)` in `ssh2Connector` omits `hostVerifier`, causing `ssh2` to unconditionally trust any host key presented by a remote server.
- **Required fix:**
  - Implement TOFU (Trust On First Use) SSH host-key pinning in `apps/desktop` (persisting `host:port -> sha256 fingerprint` in a local known-hosts JSON file under `app.getPath("userData")`, or accepting an optional user-configured `hostFingerprint` in `SftpConfig`):
    - First connection to `host:port`: record the SHA-256 host-key fingerprint (and return it in the `sftpTest` status string so the user can see it).
    - Subsequent connections: reject with a clear `SftpError` ("SSH host key changed for <host> — possible MITM; remove and re-add storage if you reinstalled the server") if the key does not match!
- **Verification test:** Unit tests in `apps/desktop/test/sftp.test.ts` verifying first-connect records the host fingerprint, matching reconnect succeeds, and mismatched host key rejects with an actionable `SftpError`.

---

### - [x] `SEC-04` (Medium): Untrusted `.gtoolkit` and `.gpen` zip-bomb limits, `NaN` bypass, core-pack overwrite, and prototype-safe maps — fixed in `d4e20df`; tests: packages/engine/test/tools.test.ts + packages/format/test/format.test.ts
- **Where:** `packages/engine/src/tools/pack.ts:55-138`, `184-211`; `packages/format/src/index.ts:50-60`.
- **Root cause:**
  1. **Zip bomb DoS:** `unzipSync(bytes)` in `importGtoolkit` and `loadBook` has no compressed/uncompressed byte cap or entry-count cap.
  2. **`NaN` validation bypass:** `range()`, `taperPair()`, and `color` channel checks in `compilePack` use `typeof v === "number"` and `< / >` comparisons without `Number.isFinite(v)` (`NaN < 0` and `NaN > 255` are both `false`, so `NaN` slips past!).
  3. **Built-in `"core"` pack clobbering:** Importing a `.gtoolkit` with `manifest.id === "core"` (or tool IDs starting with `"core."`) calls `this.removePack("core")` in `ToolRegistry.register` (`pack.ts:132`), deleting built-in tools that the rest of the app assumes exist.
  4. **Asset key validation:** `importGtoolkit` (lines 204–209) stores assets on `{}` without checking `name.endsWith(".png")` or `^[A-Za-z0-9_.-]+$` (allowing `__proto__` or non-`.png` extensions), and `compilePack` (line 118) doesn't validate `t.stamp.assetId` is a safe string.
- **Required fix:**
  - Add a bounded unzip helper using `fflate`'s `unzipSync(bytes, { filter })` tracking entry count (e.g. max 500 entries) and cumulative `file.originalSize` (e.g. max 32 MB for `.gtoolkit`, 256 MB for `.gpen`), throwing `PackError` / `FormatError` before allocating if exceeded.
  - Enforce `Number.isFinite(...)` in `range()`, `taperPair()`, and `color` channel checks, and validate `stamp.assetId` matches `/^[A-Za-z0-9_.-]+$/`.
  - Reject external `.gtoolkit` imports whose `manifest.id === "core"` or whose tools use the reserved `"core."` prefix (keep `"core"` exclusively for the built-in seed).
  - Require `name.endsWith(".png")` and `/^[A-Za-z0-9_.-]+$/` on asset IDs in `importGtoolkit`, using `Object.create(null)` or validating against `__proto__`/`constructor`/`prototype`.
- **Verification test:** Unit tests in `packages/engine/test/tools.test.ts` and `packages/format/test/format.test.ts` covering oversized zip entry rejection, `NaN` in `dynamics.size`/`color`, `"core"` pack import rejection, and `__proto__.png` / `foo.txt` rejection.

---

### - [x] `SEC-05` (Medium): OAuth `state` CSRF protection, Google Drive query escaping, and desktop secret storage — fixed in `d4e20df`; tests: packages/engine/test/storage.test.ts (state round-trip/mismatch, escaping, constant-time); secret-at-rest: OPFS trust boundary documented (no OS keyring headless)
- **Where:** `packages/engine/src/storage/gdrive.ts:17-34`, `61-63`, `104-116`; `apps/web/src/lib/storages.ts:127-146`; `apps/web/src/main.tsx:67-81`.
- **Root cause:**
  1. `buildDriveAuthUrl` / `openDriveConnect` / `parseDriveTokenFromHash` do not generate or verify an OAuth 2.0 `state` nonce (CSRF protection on the OAuth callback).
  2. `ensureFolder` (`gdrive.ts:62`) escapes `'` as `\'` without escaping `\` first (`foo\` produces malformed/injectable Drive query syntax), `listFiles` (`gdrive.ts:111`) interpolates `folderId` unescaped, and `downloadFile` (`gdrive.ts:105`) interpolates `fileId` without `encodeURIComponent`.
  3. On desktop Electron (`apps/desktop`), if `safeStorage.isEncryptionAvailable()` is available, encrypting SFTP/WebDAV passwords at rest (or documenting the local OPFS trust boundary if OS keyring is unavailable in headless environments) hardens credential storage.
- **Required fix:**
  - Generate a random `state` nonce in `sessionStorage` during `openDriveConnect`, pass it to `buildDriveAuthUrl(..., state)`, and verify constant-match `state` in the popup callback before accepting the token.
  - Escape `\` before `'` in Drive `q` strings (`s.replace(/\\/g, "\\\\").replace(/'/g, "\\'")`) for both `name` and `folderId`, and wrap `fileId` in `encodeURIComponent(fileId)`.
- **Verification test:** Unit tests in `packages/engine/test/storage.test.ts` verifying `state` parameter round-trip/mismatch rejection and folder names containing backslashes + quotes (`My\Comic's`).

---

## Section D — General Improvements & Architecture (`IMP-01` – `IMP-04`)

### - [ ] `IMP-01`: Modularize `Editor.tsx` (1,729 lines) and deduplicate tool SVG icons + tool-settings controls
- **Where:** `apps/web/src/ui/Editor.tsx`; `apps/web/src/ui/toolCursors.ts`.
- **Details:**
  - Extract cohesive sub-modules out of `Editor.tsx` into `apps/web/src/ui/` (e.g. `ToolPalette.tsx`, `ToolOptionsPanel.tsx` sharing one `<ToolOptionFields>` body with `ToolSettingsPopup`, `SidePanel.tsx` + `PageThumb.tsx` + `DrawingsMenu.tsx`, `ExportModal.tsx`, `CellModals.tsx`, `LetterControls.tsx`) so `Editor.tsx` stays a clean ~350-line coordinator with zero `eslint-disable-next-line react-hooks/exhaustive-deps` hacks.
  - Share a single tool-glyph definition module between `ToolIcon` and `toolCursors.ts` so brush icons aren't maintained in two places.
- **Verification:** All existing `data-*` attributes, ARIA labels/roles, and DOM IDs (`#editor`, `#topbar`, `#side`, `#tools-accordion`, `#tool-palette`, `#main`, `#toolbar`, `#selection-bar`) MUST remain identical so all 15 E2E specs pass untouched.

---

### - [x] `IMP-02`: Replace `unknown[]` in `BookFile` / `PageVector` / `UserTemplate` with real domain types & collision-proof IDs — fixed in `3d02acf`; tests: library.ts typed PageVector + randomUUID ids; casts removed across apps/web
- **Where:** `packages/engine/src/library.ts:12-17`, `33`, `75-83`; `apps/web/src/ui/StampEditor.tsx:117`; `apps/web/src/ui/RepeatCellBuilder.tsx:165`.
- **Details:**
  - Type `PageVector.cells` and `UserTemplate.cells` as `Cell[]` and `PageVector.objects` as `TopObject[]` in `@gutterpen/engine` (eliminating `as Cell[]` / `as TopObject[]` / `as never` casts across `apps/web`).
  - Replace bare `Date.now().toString(36)` IDs in `LibraryStore.createBook`, `saveAsUserTemplate`, `StampEditor`, and `RepeatCellBuilder` with `crypto.randomUUID()` (or timestamp + monotonic counter like `newPageId` / `newObjectId`) so rapid creation in the same millisecond can never collide.

---

### - [x] `IMP-03`: Unify `PageStore.list(dir)` semantics across `MemoryStore`, `IdbStore`, and `OpfsStore` — fixed in `3d02acf`; tests: packages/engine/test/storage.test.ts (list contract: "", dir, dir/, sibling isolation)
- **Where:** `packages/engine/src/storage/persistence.ts:37`; `apps/web/src/lib/store.ts:42-52`, `99-112`.
- **Details:**
  - Currently `OpfsStore.list("docs")` (without trailing slash) concatenates `"docs" + name` → `"docsfoo"` (missing `/`), whereas `IdbStore.list("docs")` normalizes slashes and returns `"docs/..."`, and `MemoryStore.list("docs")` matches prefix `"docs"` (which also matches `"docs-other/..."`!).
  - Define one canonical `list(dir)` contract on `PageStore` (e.g., `dir = ""` lists all files; non-empty `dir` normalizes leading/trailing slashes and lists only entries under `${cleanDir}/`, always returning relative paths without leading `/`), and apply it identically to `MemoryStore`, `OpfsStore`, and `IdbStore`.
- **Verification test:** Add a shared `PageStore` contract test in `packages/engine/test/storage.test.ts` testing `list("")`, `list("docs")`, `list("docs/")`, and sibling-prefix isolation (`docs` vs `docs2`).

---

### - [ ] `IMP-04`: Keep `DESIGN.md`, `HANDOVER.md`, and tutorials updated with accurate post-fix metrics
- **Where:** `DESIGN.md`, `HANDOVER.md`, `docs/tutorials/`.
- **Details:** Per `AGENTS.md` Standing Rule #1 & #3, update `DESIGN.md` (including §11 Decision log entries for any non-obvious changes like lossless straight-alpha tile PNGs, TOFU SFTP host keys, demand-driven compositor rendering, surface LRU eviction, and bounded gap-bridging), update `HANDOVER.md` with exact new unit and E2E check counts and commit hashes, and re-verify every gate command in `HANDOVER.md` before finishing.

---

## Suggested Execution Order (Gate-Green Phases)

1. **Phase 1 — Security & Desktop Hardening:** `SEC-01`, `SEC-02`, `SEC-03`, `SEC-04`, `SEC-05`, plus `git rm '['` (`BUG-19.7`). Run `pnpm test && pnpm build && pnpm test:e2e` → commit.
2. **Phase 2 — Engine & Storage Correctness:** `BUG-02`, `BUG-04`, `BUG-06`, `BUG-10`, `BUG-11`, `BUG-13`, `BUG-18`, `BUG-19.5`, `IMP-02`, `IMP-03`. Run gates → commit.
3. **Phase 3 — Compositor, Rotation, Undo & UI Bugs:** `BUG-01`, `BUG-03`, `BUG-05`, `BUG-07`, `BUG-08`, `BUG-09`, `BUG-12`, `BUG-14`, `BUG-15`, `BUG-16`, `BUG-17`, remaining `BUG-19.*`. Run gates → commit.
4. **Phase 4 — Performance, Memory & Bundle Splitting:** `PERF-01`, `PERF-02`, `PERF-03`, `PERF-04`, `PERF-05`. Run gates → commit.
5. **Phase 5 — UI Modularization & Final Docs Pass:** `IMP-01`, `IMP-04`. Run full `pnpm test`, `pnpm build`, and `pnpm test:e2e`, update checkboxes + commit hashes in `REVIEW_HANDOFF.md`, and commit.
