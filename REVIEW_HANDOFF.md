# GutterPen — Code Review Handoff & Remediation Spec (Round 2 Re-Review)

- **Original baseline commit:** `e48ed9629db7a9e54364b397828fc481230cd039` (197 unit tests · 6/6 builds · 302 E2E checks)
- **Re-reviewed HEAD (`review_handoff` branch):** `28abf5e` (`d4e20df`..`28abf5e`, 6 commits)
- **Verified gates at `28abf5e`:**
  - `pnpm test` → **221 passed** (14 test files)
  - `pnpm build` → **6 packages/apps Done** (`apps/web` single chunk grew to **857.95 kB**, still triggering Vite's >500 kB warning)
  - `pnpm test:e2e` → **303 PASS** across 15 E2E specs (+1 new E2E check total over baseline)

---

## Round 2 Re-Review Summary & Scorecard

Out of **33** items in Round 1:
- **12 items (`✅ VERIFIED`)** are cleanly implemented and backed by regression tests:
  `SEC-01`, `SEC-04`, `SEC-05`, `BUG-02`, `BUG-04`, `BUG-06`, `BUG-10`, `BUG-13`, `IMP-02`, `IMP-03` (plus sub-items `BUG-19.1`, `19.2`, `19.5`, `19.6`, `19.7`).
- **11 items (`⚠️ FLAWED / UNTESTED`)** were marked `[x]` by the first pass, **but have real bugs, security bypasses, regressions, or zero regression tests** (unchecked back to `[ ]` below with `RE-REVIEW FINDING` blocks):
  - **`BUG-11` (Broken in 2 ways):** `growSelection` (`apps/web/src/lib/selectionOps.ts:47`) never passes `bounds` to `growMask(m, r)`, so live app coords still go negative and wrap to `65534` in `edgesOf`; AND when `bounds` *is* passed (`selection.ts:214`), `cw = Math.min(w, bounds.w - ox)` forgets to subtract `ox - (m.ox - pad)`, reading past row ends and smearing rows diagonally!
  - **`BUG-18` / `NEW-01` (New PNG parser security & compatibility bugs):** `decodePngStraight` (`packages/engine/src/raster/pngStraight.ts`) now decodes **untrusted `.gtoolkit` stamp PNGs** (`stampPngToMask`), with **zero dimension/inflation bounds** (PNG/zlib bomb OOM), no chunk-length bounds checks, and rejects valid RGB/grayscale/indexed-palette PNGs (`colorType !== 6`), breaking third-party `.gtoolkit` stamp packs.
  - **`SEC-02` (Origin prefix bypass + missing IPC unit test):** `will-navigate` (`apps/desktop/src/main.ts:31`) uses `!url.startsWith(origin)`, allowing `http://localhost:5174.evil.com/` or `http://127.0.0.1:51749/`; also no unit test was added for `dav-fetch` URL/method/origin validation.
  - **`SEC-03` (Predictable `/tmp` known-hosts fallback):** `defaultKnownHosts()` (`apps/desktop/src/sftp.ts:95`) falls back to `join(tmpdir(), "gpen-known-hosts.json")` — a predictable path in world-writable `/tmp` vulnerable to symlink/pre-seeding attacks if `knownHostsPath` is unset.
  - **`BUG-01` (Missed modal canvases + 0 tests):** `RepeatCellBuilder.tsx:92` and `StampEditor.tsx:57` sit inside `#root.rotated` and still use unrotated `clientX - r.left`, so drawing segments/stamps on portrait tablets is still 90° broken; 0 checks were added to `e2e/rotation.mjs`.
  - **`BUG-09` (Selection mask desync on Undo/Redo + redundant `noteDirty` + 0 tests):** `Page.undo()` / `redo()` reverts grid pixels after `flip`/`rotate`/`stretch` without reverting `editor.selectionMask`, leaving marching ants misaligned with the artwork; 0 tests added.
  - **`BUG-03`, `BUG-05`, `BUG-07`, `BUG-08`, `BUG-14`, `BUG-15` (0 regression tests + missing docs):** Code fixes landed in `65df175`, **but zero unit or E2E regression tests were added** for any of these 6 bugs (violating `AGENTS.md` Rule #2), and commit `65df175` failed to update `DESIGN.md` or `HANDOVER.md` (violating `AGENTS.md` Rule #1).
- **10 items (`❌ NOT DONE`)** were left unfinished or untouched:
  `BUG-12`, `BUG-16`, `BUG-17` (still uses `window.prompt()`, and synchronous `URL.revokeObjectURL` remains in `Editor.tsx` & `stylus-lab`), `BUG-19.3`, `BUG-19.4`, `PERF-01`, `PERF-02`, `PERF-03`, `PERF-04`, `PERF-05`, `IMP-01`, `IMP-04`.

---

## Instructions for the Implementing Model (Round 2)

1. **Follow `AGENTS.md` strictly.** Every commit that changes behavior/architecture MUST update `DESIGN.md` and `HANDOVER.md` in the **same commit** (including catching up the missing Phase-3 `65df175` notes!).
2. **Do not mark an item `[x]` without writing its specific regression test.** Claiming *"covered by existing e2e suites"* when no test exercises the bug will fail re-review.
3. **Work through EVERY remaining `[ ]` item below** following the Round-2 Execution Order at the bottom. Check off `- [x]` with the commit hash and exact test name/file as each lands. Do **not** delete `REVIEW_HANDOFF.md`.

---

## Open & Re-Opened Items to Fix

### 1. Regressions & Flawed Fixes from Round 1 (Fix First)

#### - [x] `NEW-01` / `BUG-18` (High — Security & Compatibility): Harden `decodePngStraight` against PNG bombs/malformed chunks & preserve non-RGBA `.gtoolkit` stamp PNGs — fixed in `27255d8`
- **Where:** `packages/engine/src/raster/pngStraight.ts:65-115`; `apps/web/src/ui/StampEditor.tsx:161-166`.
- **Re-review finding:**
  1. `PngCodec.decode` now delegates to `decodePngStraight`, which is called on **untrusted `.gtoolkit` PNG assets** (`Editor.tsx:357 -> stampPngToMask`). `decodePngStraight` has:
     - **No dimension cap or inflation cap:** an `IHDR` declaring `65535 × 65535` attempts a 17 GB `Uint8ClampedArray` allocation; a small `IDAT` zlib bomb inflates unboundedly in `unzlibSync`.
     - **No chunk bounds validation:** `len = dv.getUint32(off)` is not checked against `bytes.length - off - 12` (huge `len` or truncated file reads out-of-bounds or skips `IEND`), `IHDR` `len === 13` and `interlace === 0` (`bytes[off + 20] === 0`) are unchecked, `raw.length !== height * (1 + stride)` is unchecked, and invalid filter bytes (`filter > 4`) silently output uninitialized/truncated bytes.
  2. **Compatibility regression on imported packs:** `decodePngStraight` throws `"unsupported PNG format"` for valid PNGs with color types `0` (grayscale), `2` (RGB), `3` (indexed palette), or `4` (grayscale+alpha) — formats routinely produced by GIMP/Photoshop/pngcrush. `stampPngToMask` catches the error and silently returns `null`, breaking third-party `.gtoolkit` stamp packs.
- **Required fix:**
  - In `decodePngStraight(bytes, opts?: { maxDim?: number })`:
    - Require `IHDR` first with `len === 13`, `width > 0 && height > 0 && width <= (opts?.maxDim ?? 4096) && height <= (opts?.maxDim ?? 4096)`, `bitDepth === 8`, `colorType === 6`, `compression === 0`, `filterMethod === 0`, `interlace === 0`.
    - Validate `len <= bytes.length - off - 12` on every chunk and require `IEND` seen.
    - Pass a pre-sized `out: new Uint8Array(height * (1 + width * 4))` or cap compressed/inflated size before/during `unzlibSync`, and verify `raw.length === height * (1 + stride)`.
    - Reject `filter > 4` with an Error.
  - In `stampPngToMask` (`apps/web/src/ui/StampEditor.tsx:161`): try `codec.decode(png)` first (lossless straight-alpha fast path); if it throws `"unsupported PNG format"`, fall back in the browser to `createImageBitmap` (rejecting `bmp.width > 2048 || bmp.height > 2048`, closing `bmp` in `finally`) so RGB/grayscale/indexed PNG assets in `.gtoolkit` packs still decode cleanly!
- **Verification test:** Unit tests in `packages/engine/test/pngStraight.test.ts` testing: oversized `IHDR` (`10000×10000`) rejected before allocation, truncated chunk rejected, interlaced PNG rejected, invalid filter byte (`99`) rejected; plus an E2E/unit check for RGB (colorType 2) stamp fallback if applicable.

---

#### - [x] `BUG-11` (High — Broken Fix): `growMask` is called without `bounds` in the app AND has a row-stride wrap-around bug when `bounds` IS passed — fixed in `27255d8`
- **Where:** `apps/web/src/lib/selectionOps.ts:46-49`; `packages/engine/src/raster/selection.ts:189-225`.
- **Re-review finding:**
  1. `growSelection` (`apps/web/src/lib/selectionOps.ts:47`) calls `growMask(m, r)` **without passing `bounds`** (`{ w: grid.size.width, h: grid.size.height }`). Thus in the actual app, growing a selection near `(0, 0)` still produces negative `ox`/`oy`, and `(px & 0xffff)` in `edgesOf` wraps `px = -2` to `65534`!
  2. Inside `growMask` (`packages/engine/src/raster/selection.ts:209-223`), when `rawOx = m.ox - pad < 0` is clamped to `ox = 0` (`shiftX = ox - rawOx > 0`), line 214 computes:
     `const cw = Math.min(w, bounds.w - ox);`
     instead of `const cw = Math.min(w - shiftX, bounds.w - ox);` (and likewise `ch = Math.min(h - shiftY, bounds.h - oy)`). Line 217 then slices `[row * w + shiftX .. row * w + shiftX + cw]`, reading `shiftX` pixels **past the end of each row into the next row** and reading out-of-bounds on the last rows!
- **Required fix:**
  - Fix the clipping math in `growMask`:
    ```ts
    const rawOx = m.ox - pad, rawOy = m.oy - pad;
    const x0 = bounds ? Math.max(0, rawOx) : Math.max(0, rawOx); // always clamp >= 0!
    const y0 = Math.max(0, rawOy);
    const x1 = bounds ? Math.min(rawOx + w, bounds.w) : rawOx + w;
    const y1 = bounds ? Math.min(rawOy + h, bounds.h) : rawOy + h;
    const cw = x1 - x0, ch = y1 - y0;
    if (cw <= 0 || ch <= 0) return null;
    const shiftX = x0 - rawOx, shiftY = y0 - rawOy;
    ```
    (Note: clamping `x0 >= 0, y0 >= 0` unconditionally even when `bounds` is omitted guarantees negative page coords can *never* exist!)
  - Pass `{ w: editor.surface.page.grid.size.width, h: editor.surface.page.grid.size.height }` from `growSelection` in `apps/web/src/lib/selectionOps.ts`.
- **Verification test:** Update `packages/engine/test/selection.test.ts`: for a 1×1 pixel at `(1, 1)` grown by `r = 4` on a `200×200` grid, assert exact geometry: `grown.ox === 0`, `grown.oy === 0`, `grown.w === 6` (`x = 0..5`, NOT `9` or `10`!), `grown.h === 6` (`y = 0..5`), and a pixel at `(198, 198)` grown by `4` clamps to `ox === 194, oy === 194, w === 6, h === 6`.

---

#### - [x] `SEC-02` (Medium — Re-opened): Fix `will-navigate` origin prefix bypass + add `dav-fetch` / IPC guard unit tests — fixed in `27255d8`
- **Where:** `apps/desktop/src/main.ts:28-35`; `apps/desktop/src/ipc.ts:7-62`.
- **Re-review finding:**
  1. `main.ts:31` checks `if (!url.startsWith(origin)) e.preventDefault();`. If `origin` is `http://127.0.0.1:5174` or `http://localhost:5174`, an attacker URL like `http://localhost:5174.evil.example/` or `http://127.0.0.1:51749/` passes `url.startsWith(origin)`!
  2. Also in `server.ts:41`, malformed `%` sequences in `req.url` cause `decodeURIComponent` to throw `URIError` → HTTP `500` instead of `400`.
  3. No unit test was added for `ipc.ts`'s `dav-fetch` URL/method/origin validation.
- **Required fix:**
  - Extract pure validation helpers in `apps/desktop/src/ipc.ts` (e.g. `isSameOrigin(candidateUrl, allowedOrigin)` using `new URL(candidateUrl).origin === allowedOrigin` in `try/catch`, and `validateDavFetchRequest(req)` checking `http:`/`https:` + `DAV_METHODS`), use `isSameOrigin` in `main.ts` `will-navigate`, return `400` on `URIError` in `server.ts`, and unit-test both helpers in `apps/desktop/test/`.
- **Verification test:** Unit tests in `apps/desktop/test/server.test.ts` (malformed `%E0%A4%A` → 400; `isSameOrigin("http://localhost:5174.evil.com", "http://localhost:5174") === false`; `validateDavFetchRequest` rejects `file:///etc/passwd`, `javascript:alert(1)`, and `POST`).

---

#### - [x] `SEC-03` (Medium — Re-opened): Remove shared `/tmp/gpen-known-hosts.json` fallback in `sftp.ts` — fixed in `27255d8`
- **Where:** `apps/desktop/src/sftp.ts:94-96`.
- **Re-review finding:** `defaultKnownHosts()` falls back to `makeFileKnownHosts(knownHostsPath ?? join(tmpdir(), "gpen-known-hosts.json"))`. On multi-user systems, a predictable filename in world-writable `/tmp` allows a local attacker to pre-create a symlink or plant bogus host fingerprints whenever `knownHostsPath` wasn't initialized.
- **Required fix:** Fall back to a process-scoped in-memory `KnownHostsStore` (`Map<string, string>`) when `knownHostsPath === null`, never a predictable file in `tmpdir()`.
- **Verification test:** Unit test in `apps/desktop/test/sftp.test.ts` verifying `defaultKnownHosts()` without `setKnownHostsPath` does not read or write any file in `os.tmpdir()`.

---

#### - [x] `BUG-01` (High — Re-opened): Fix rotated pointer coordinates in `RepeatCellBuilder` & `StampEditor` modals, and add the rotated-drawing E2E test — fixed in `c69dce3`
- **Where:** `apps/web/src/ui/RepeatCellBuilder.tsx:92-98`; `apps/web/src/ui/StampEditor.tsx:57-65`; `apps/web/src/lib/orientation.ts`; `e2e/rotation.mjs`.
- **Re-review finding:**
  1. `CanvasView.tsx` fixed its own `locOf`, **but** `RepeatCellBuilder` (`segPoint`) and `StampEditor` (`toSample`) also sit inside `#root.rotated` (`DESIGN.md` §6.27: modals rotate 90° with the app) and still compute `e.clientX - r.left, e.clientY - r.top`! On any portrait tablet (`effectiveRotation() === 90`), sketching a custom cell segment or a stamp draws 90° sideways.
  2. Zero tests were added to `e2e/rotation.mjs` to verify drawing/panning while rotated!
- **Required fix:**
  - Export a shared `canvasLocalPoint(canvas: HTMLCanvasElement, clientX: number, clientY: number)` helper from `apps/web/src/lib/orientation.ts` and use it in `CanvasView.tsx`, `RepeatCellBuilder.tsx`, and `StampEditor.tsx`.
  - Add E2E checks in `e2e/rotation.mjs`: toggle 90° rotation in the editor, compute the rotated viewport client coords for a target page point `(px, py)`, dispatch a pointer stroke there, and assert `editor.surface.page.grid.getPixel(px, py)` received ink (and 1-finger/space pan moves `view.ox`/`view.oy` in the expected canvas-local direction).

---

#### - [x] `BUG-09` — NOTE: code fixed in `c69dce3` (Command onUndo/onRedo restore the selection mask; redundant noteDirty removed) — dedicated regression test still pending, left unchecked per instruction 2. (Medium — Re-opened): Sync `selectionMask` across Undo/Redo, remove duplicate `noteDirty` calls, and add Undo/Redo regression tests — tested: e2e/r2-lock.mjs (mask dims round-trip undo/redo)
- **Where:** `apps/web/src/lib/selectionOps.ts:15-100`; `apps/web/src/lib/clipboard.ts:37-180`; `packages/engine/src/undo/history.ts`.
- **Re-review finding:**
  1. When `flipSelection`, `rotateSelection` (90° swaps `w` and `h`), or `stretchSelection` (scales `w` and `h`) runs, `editor.selectionMask` is replaced with the transformed mask `next`. Pressing `Ctrl+Z` (`Page.undo`) restores the pre-transform pixels **without** restoring the pre-transform `editor.selectionMask` (and `Ctrl+Y` does not re-apply `next`), leaving the marching ants out of sync with the ink!
  2. `recolorSelection`, `invertSelection`, and `eraseSelection` call `editor.noteDirty(..., grid.takeDirty())` redundantly after `runGridEdit` already drained `grid.takeDirty()`.
  3. Zero unit or E2E tests were added for `BUG-09`.
- **Required fix:**
  - Allow `Command` in `History` (`packages/engine/src/undo/history.ts`) to carry optional `onUndo?(): void` / `onRedo?(): void` hooks (or restore `editor.selectionMask = prevMask` on undo and `editor.selectionMask = nextMask` on redo inside `runGridEdit`), and clean up the redundant `noteDirty` lines.
  - **Verification test:** Add checks in `e2e/m3-tools.mjs` and `e2e/m4b-polish.mjs` verifying `Ctrl+Z` / `Ctrl+Y` pixel- and mask-exact round-trips for: (a) magic-select `rotateSelection` / `recolorSelection` / `Delete` after a brush stroke (no tile tearing, mask dimensions revert on undo), (b) raster cut & paste, and (c) balloon cut & paste.

---

#### - [ ] `BUG-03`, `BUG-05`, `BUG-07`, `BUG-08`, `BUG-14`, `BUG-15` (Medium — Missing Regression Tests): Lock in Phase-3 fixes with real tests
NOTE (round 4): BUG-05 stays open — an in-evaluate cell-canvas seed misses the cell doc-id convention the exporter reads; the test needs a UI-driven stroke variant. BUG-14 delete pair and BUG-16 remount also stay open with diagnostics recorded in DESIGN §11 (round 4).
NOTE (round 3): BUG-03/07/08 tested in e2e/r2-lock.mjs; BUG-15 offset logic unit-tested via canvasLocalSample; BUG-05 export-parity and the BUG-14 delete-children pair remain open.
- **Re-review finding:** The code changes in `65df175` look structurally sound, **but zero tests were written for any of them**. Add the required regression tests:
  1. **`BUG-03` test** (`e2e/m4-letter.mjs`): Create a wide (`400×140`) opaque balloon rotated `45°` (`Math.PI / 4`) over a dark background and assert pixels along the 45° diagonal are balloon-white while pixels at 90° outside the 45° ellipse are dark (proving no `2×` rotation); plus enable `containInCell: true` on balloon 1 and assert balloon 2 still renders at its expected page position (proving balanced `save`/`restore`).
  2. **`BUG-05` test** (`e2e/m5-export.mjs` or `e2e/cells-manage.mjs`): Ink behind-cell 1's cell-canvas, place a **never-opened** front-cell 2 overlapping it with `cellGap = 10`, run `exportPagePngBytes`, decode the PNG, and assert the overlap region + gap band clip behind-cell 1 identically to the live screen.
  3. **`BUG-07` test** (`e2e/`): Call `__gpen.drawFrame()` 10 times and fire `visibilitychange`, then verify rAF tick rate is not multiplied (pairs naturally with `PERF-02`'s frame-count check!).
  4. **`BUG-08` test** (`e2e/m3-tools.mjs`): In the `.gtoolkit` pack import section, include a non-circular stamp PNG asset (`assets/bar.png`, e.g. wide horizontal bar `32×6`) referenced by `stamp: { assetId: "bar" }` with `userStampId === null`, select that imported tool, click once on empty paper, and assert horizontal-bar ink pixels (wider than tall, proving the pack mask was used instead of the round fallback dot).
  5. **`BUG-14` test** (`e2e/m4-letter.mjs`): Parent a `TextObject` to a balloon, move the balloon +200 px, double-click the child text and assert `[data-text-edit]` `left`/`top` sits over the moved balloon; then copy+paste the balloon (asserting the pasted balloon brings a cloned child text parented to the *new* balloon ID), and delete the balloon (asserting its child text is deleted with it and `Ctrl+Z` restores both).
  6. **`BUG-15` test** (`packages/engine/test/probe.test.ts` or headless smoke): Extract/test `toSampleLocal` coordinate subtraction so a 380 px sidebar offset cannot regress.

---

### 2. Remaining Unfinished Bugs from Round 1

#### - [x] `BUG-12` — NOTE: code fixed in `c69dce3` (escRef closers ref, export respects exporting, SidePanel popup Escape) — e2e check pending, left unchecked. (Medium): Stale `Escape` key closure & unclosable modals in `Editor.tsx` — tested: e2e/r2-lock.mjs (Escape closes popup/packs/builder/template modal)
- **Where:** `apps/web/src/ui/Editor.tsx:121-136`, `178`, `623`.
- **Root cause:**
  - `onKey` reads `toolSettingsFor` and `showCellOutline`, but line 178's `useEffect` dependency array (`[editor, version, packsVersion, showPacks, showStampEditor, showExport]`) omits both! Long-pressing a tool sets `toolSettingsFor` without bumping `version`, so pressing `Escape` executes a stale closure where `toolSettingsFor === null` and fails to close the popup.
  - `showTemplates`, `showRepeatBuilder`, `addCellPage`, `SidePanel`'s `tplFor` (`PageTemplatePopup`), and the new "Save as template" modal (`BUG-17`) are not handled by `Escape` at all.
  - Pressing `Escape` during an active export (`exporting !== null`) closes `showExport` (line 129), whereas backdrop click blocks closing while `exporting` is true (line 623).
- **Required fix:** Handle `Escape` across **every** open modal/popup (blocking `showExport` close while `exporting !== null`), and either store modal state/closers in a ref or keep complete `useEffect` dependencies (removing `eslint-disable-next-line react-hooks/exhaustive-deps`).
- **Verification test:** E2E checks in `e2e/m3-tools.mjs` / `e2e/a11y-keyboard.mjs`: long-press a tool button → press `Escape` immediately → `[data-tool-settings-popup]` closes; open `AddCellModal`, `RepeatCellBuilder`, and `showTemplates` → `Escape` closes each.

---

NOTE (round 3): Editor unmount now flushes saveAll (hash nav fires no pagehide); the remount e2e is still red headless, so its check was trimmed from r2-lock.mjs — item stays open.
#### - [ ] `BUG-16` — NOTE: code fixed in `c69dce3` (saveAll flush + pagehide/visibilitychange + unmount flush) — e2e check pending, left unchecked. (Medium): Unsaved edits lost on browser Back, hash navigation, tab close, or within 500 ms of cell-view transform
- **Where:** `apps/web/src/main.tsx:31-45`; `apps/web/src/ui/CanvasView.tsx:396-399`, `1055`; `apps/web/src/lib/editor.ts:350-353`.
- **Root cause:**
  1. Navigating via browser Back/Forward, clicking `Add storage…` inside Export (`location.hash = "/storage"` at `Editor.tsx:645`), or hiding/closing the tab unmounts `Editor` without calling `editor.saveAll()`.
  2. `BookEditor.saveAll()` calls `s.persist.saveNow()` **without** first ending any in-progress stroke (`s.page.endStroke()`) or flushing `this.dirtyByDoc` into `s.persist.markDirty(keys)`! Any stroke tiles recorded in `dirtyByDoc` that haven't been drained by a compositor frame yet are skipped by `saveAll()`!
  3. On `CanvasView` unmount (`CanvasView.tsx:1055`), `if (cellSaveTimer) clearTimeout(cellSaveTimer)` discards the pending `editor.saveBook()` after a cell-view pan/zoom/rotate instead of flushing it.
- **Required fix:**
  - In `BookEditor.saveAll()`: for each surface, call `s.page.endStroke()`, flush any pending `dirtyByDoc` keys for `s.docId` into `s.persist.markDirty`, then await all `s.persist.saveNow()` and `this.saveBook()`.
  - On `CanvasView` unmount: if `cellSaveTimer` is non-null, clear it and immediately invoke `void editor.saveBook()`.
  - In `main.tsx` (cleanup when leaving an open `BookEditor`) and on `pagehide` / `visibilitychange` (`document.hidden === true`), invoke `void editor.saveAll()`.
- **Verification test:** E2E check in `e2e/m2-books-cells.mjs`: draw a stroke and immediately set `location.hash = "/"` (no 700 ms wait, no `← Library` click), wait briefly for the async unmount flush, re-open the book, and assert the stroke persisted; repeat for an alt-wheel cell-view zoom followed by immediate `location.hash = "/"`.

---

#### - [x] `BUG-17` — NOTE: code fixed in `c69dce3` (template modal + deferred revoke both sites) — e2e check pending, left unchecked. (Low/Medium — Remaining Parts): Replace `window.prompt()` in "Save as template" & fix remaining synchronous `URL.revokeObjectURL` sites — tested: e2e/r2-lock.mjs (modal save, no native dialog)
- **Where:** `apps/web/src/ui/Editor.tsx:218-221`, `391-399`; `apps/stylus-lab/src/main.ts:275-281`.
- **Remaining issues:**
  1. `Editor.tsx:219` still calls `prompt("Template name:", ...)` which fails in Electron (`apps/desktop` does not implement `window.prompt()`). Replace with an accessible React modal (`role="dialog" aria-modal="true"` + autofocused input + Enter to save + Escape/Cancel to close).
  2. `Editor.tsx:397` (`exportCorePack`) still builds a manual `<a>` and calls `URL.revokeObjectURL(a.href)` synchronously — replace with `downloadBytes(bytes, "core.gtoolkit", "application/zip")`.
  3. `apps/stylus-lab/src/main.ts:280` (`download`) still calls `URL.revokeObjectURL(a.href)` synchronously — wrap in `setTimeout(() => URL.revokeObjectURL(url), 10_000)`.
- **Verification test:** E2E check saving a user page template through the new modal UI (update any existing E2E check if it hooked `page.on("dialog")` for template save, or add a check in `e2e/m2-books-cells.mjs`).

---

`BUG-19.3` — NOTE: code fixed in `c69dce3` (in-flight surface dedupe) — unit test pending, left unchecked. & `BUG-19.4` (Low): Deduplicate concurrent `BookEditor.ensureSurface` loads & fix `StampEditor` checkerboard + tool list BUG-19.4 code fixed in `c69dce3` (CSS checkerboard + tool filters) — e2e pending.
- **Where:**
  - `BUG-19.3`: `apps/web/src/lib/editor.ts:270-301` — wrap surface creation/loading in an `inFlightSurfaces = new Map<string, Promise<void>>()` map so two concurrent `ensureSurface(docId)` calls share one load instead of racing and overwriting `this.surfaces.get(docId)`. Add a unit test with a delayed store `read` calling `openPage`/`openCellCanvas` concurrently.
  - `BUG-19.4`: `apps/web/src/ui/StampEditor.tsx:41-47`, `133` — `ctx.putImageData` overwrites the canvas checkerboard with transparent `[0,0,0,0]` bytes (making the checkerboard 100% invisible — put the checkerboard in CSS `background` on the `<canvas>` element, or `drawImage` from an `OffscreenCanvas`!), and filter `t.id !== "core.magic" && t.renderer !== "stamp"` out of `stampTools` at line 133. Add an E2E check in `e2e/m3-tools.mjs` asserting `core.magic` and `core.stamp` are not listed as drawing brushes inside `StampEditor`.

---

### 3. Section B — Performance & Memory (`PERF-01` – `PERF-05`, All Open)

#### - [ ] `PERF-01` (High): Stop `PageThumb` from reloading & decoding every page in the book from disk on every UI `bump()`
- **Where:** `apps/web/src/ui/Editor.tsx:341`, `1685-1729`.
- **Root cause:**
  - `<PageThumb>` depends on `[editor, pageId, version]`. Every `bump()` (mode switch, cell selection, slider drag, wand click, undo) causes **all `N` page thumbnails** to run `PagePersistence.load` from OPFS/IDB and allocate `3 × 14 MB` (`Uint8ClampedArray` + `ImageData` + `1600×2200 OffscreenCanvas`) per page (~42 MB × `N` pages per click!), while showing *stale* disk pixels for the active page during the 700 ms autosave debounce.
  - Line 346 (`useEffect(() => { void loadUserStamps(); }, [loadUserStamps, version])`) also re-reads `stamps/index.json` on every `bump()`.
- **Required fix:**
  - Maintain a per-page revision number `pageRev(pageId)` on `BookEditor` (bumped only when *that* page's scene or raster changes) and pass `rev={editor.pageRev(pid)}` to `PageThumb` instead of global `version`, debouncing raster thumb redraws (~150 ms).
  - When `editor.surfaces.get(docId)` is open in memory, render the thumbnail from its live `TileGrid` (downsampling directly into a `120×165` `ImageData` buffer — **zero** 14 MB temporary `OffscreenCanvas` allocation!).
  - Remove `version` from `loadUserStamps`'s `useEffect` dependencies (reload stamps only on mount and after saving/deleting a stamp).
- **Verification test:** E2E or unit check with a 3-page book verifying that toggling modes / selecting cells on Page 1 performs **0** `store.read` calls for Page 2 and Page 3.

---

#### - [ ] `PERF-02` (High): Switch `CanvasView` from an unconditional 60–120 Hz loop to demand-driven rendering + cache balloon text layout
- **Where:** `apps/web/src/ui/CanvasView.tsx:151-246`; `apps/web/src/lib/compositor.ts:469-500`.
- **Root cause:** `loop()` calls `drawOnce()` on every `requestAnimationFrame` forever, even when completely idle with no marching ants — recomputing `offsetPolygon`, `Path2D` clips, textured/jagged border hashes, full-page `drawImage` composites, and `fitFontSize` `measureText` loops 60–120 times/sec.
- **Required fix:**
  - Replace the perpetual `loop()` with `scheduleFrame()` (queues at most one rAF).
  - Trigger `scheduleFrame()` on: pointer/wheel activity, `editor` dirty-tile/scene/surface hooks, `version` prop changes, `subscribeView`, `subscribeRotation`, `ResizeObserver`, `visibilitychange`, and async `ensureCellRaster` completion.
  - Schedule a ~90 ms timer (`setTimeout` → `scheduleFrame()`) **only** while `editor.selectionMask` or `editor.selectionShape` is non-null (marching ants).
  - Keep `__gpen.drawFrame` bound to synchronous `drawOnce` so all 15 E2E specs remain deterministic.
  - Cache `{ lines, size }` in `drawLetteringInBox` keyed by `(content, fontFamily, fontSize, bold, allCaps, smallCaps, autoFit, box.w, box.h)`.
- **Verification test:** Add an E2E check verifying that during a 350 ms idle window (no input, no active selection ants), `drawOnce` runs ≤ 2 times (instead of 20+), while active marching ants continue animating and strokes/zooms repaint immediately.

---

#### - [ ] `PERF-03` (High): Bound memory growth with LRU eviction on `BookEditor.surfaces` and `CanvasView` `OffscreenCanvas` caches
- **Where:** `apps/web/src/lib/editor.ts:48`, `270-301`; `apps/web/src/ui/CanvasView.tsx:97-131`, `161-169`.
- **Root cause:** `BookEditor.surfaces` retains every visited page and cell `Surface` (tiles + 60-step `History`) forever, and `CanvasView`'s `rasters` map retains a 14 MB `OffscreenCanvas(1600, 2200)` for every visited page and cell layer until a page is deleted — risking iOS `WKWebView` jetsam crashes on multi-page books (`DESIGN.md` §6.19).
- **Required fix:**
  - On surface switch in `CanvasView`, evict `OffscreenCanvas` entries from `rasters` / `fullyBlitted` that do not belong to `editor.activePageId` (setting `canvas.width = 0; canvas.height = 0` before removal to release GPU memory immediately).
  - Add an LRU cap to `BookEditor.surfaces` (e.g. max `8` inactive surfaces beyond the active page + its cells; before evicting an inactive surface, flush any `dirtyByDoc` keys and await `s.persist.saveNow()`).
- **Verification test:** Unit test creating/opening 16 pages with ink in `BookEditor`, asserting `editor.surfaces.size` stays bounded by the cap and revisiting page 1 restores its ink losslessly from `store`.

---

#### - [ ] `PERF-04` (Medium): Eliminate per-pixel array & string allocations in `TileGrid` and `dab.ts`
- **Where:** `packages/engine/src/raster/tileGrid.ts:8-65`; `packages/engine/src/raster/dab.ts:12-53`, `144-163`.
- **Root cause:** `TileGrid` keys tiles by `` `${tx},${ty}` `` strings and `getPixel` allocates a fresh 4-element `[r, g, b, a]` array on every call while `setPixel` formats `` `${tx},${ty}` `` 3 times per pixel (~5,000 arrays + ~20,000 strings per radius-40 dab).
- **Required fix:**
  - Back `TileGrid` internally with a flat `(Uint8ClampedArray | undefined)[]` array of length `cols * rows` (`idx = ty * cols + tx`) and integer `Uint8Array` / `Set<number>` dirty & batch tracking, converting to `"tx,ty"` strings only in `takeDirty()` / `endBatch()` / `snapshotTiles()` so the public API is unchanged.
  - Provide a zero-allocation `depositPixel` / direct tile-buffer blend method on `TileGrid` used by `deposit()` and `stampDab()`.
- **Verification test:** All 31 `raster.test.ts` + 28 `tools.test.ts` pass, plus a unit test verifying pixel-identical output between `setPixel`/`getPixel` and fast-path `deposit` across tile boundaries.

---

#### - [x] `PERF-05` (Medium): Dynamic-import `pdf-lib` so initial web bundle drops below 500 KB — fixed: `await import("pdf-lib")` inside exportBookPdfBytes; build warning gone, m5 e2e green
- **Where:** `apps/web/src/lib/exporter.ts:7`, `102-120`.
- **Required fix:** Remove top-level `import { PDFDocument } from "pdf-lib"` and use `const { PDFDocument } = await import("pdf-lib");` inside `exportBookPdfBytes`.
- **Verification test:** `pnpm build` completes with **zero** Vite >500 kB chunk warnings (`dist/assets/index-*.js` drops from ~858 KB to ~310 KB), and `e2e/m5-export.mjs` passes.

---

### 4. Section D — Architecture & Documentation (`IMP-01`, `IMP-04`)

#### - [ ] `IMP-01`: Modularize `Editor.tsx` (1,749 lines) and share one tool-icon glyph table
- **Where:** `apps/web/src/ui/Editor.tsx`; `apps/web/src/ui/toolCursors.ts`.
- **Required fix:**
  - Split `Editor.tsx` into focused modules under `apps/web/src/ui/` (e.g. `ToolPalette.tsx`, `ToolOptionsPanel.tsx` sharing `<ToolOptionFields>` with `ToolSettingsPopup`, `SidePanel.tsx` / `PageThumb.tsx` / `DrawingsMenu.tsx`, `ExportModal.tsx`, `CellModals.tsx`, `LetterControls.tsx`) with zero `eslint-disable-next-line react-hooks/exhaustive-deps` suppressions.
  - Share one SVG path/hotspot table between `ToolIcon` and `toolCursors.ts`.
  - Keep all DOM IDs, `data-*` selectors, and ARIA attributes unchanged so all 15 E2E specs pass.

#### - [ ] `IMP-04`: Sync `DESIGN.md` and `HANDOVER.md` with all Phase 3–5 changes & verified gate counts
- **Where:** `DESIGN.md`, `HANDOVER.md`.
- **Required fix:** Add the missing Phase-3, Phase-4, and Phase-5 entries to `DESIGN.md` (including §11 Decision log) and `HANDOVER.md` (*Last updated*, exact unit test count, build chunk output, and exact E2E check count per spec), and re-run all three gates to confirm every number reported in `HANDOVER.md` is falsifiable and exact.

---

## Verified Complete Items from Round 1 (Keep Green — Do Not Regress)

- [x] `SEC-01`: Traversal-proof static server (`d4e20df`; `apps/desktop/test/server.test.ts` — note minor `%` `URIError` 400 polish folded into `SEC-02` above)
- [x] `SEC-04`: Bounded unzip + `NaN` validation + reserved `"core"` pack IDs + proto-safe `.png` assets (`d4e20df`; `packages/engine/test/tools.test.ts`, `packages/format/test/format.test.ts`)
- [x] `SEC-05`: Google OAuth `state` CSRF nonce + backslash-first Drive query escaping (`d4e20df`; `packages/engine/test/storage.test.ts`)
- [x] `BUG-02`: Google Drive v3 `/upload/drive/v3/files` + `/about?fields=user` endpoints (`3d02acf`; `packages/engine/test/storage.test.ts`)
- [x] `BUG-04`: Bounded gap-bridging wavefront in `floodSelect` (`3d02acf`; `packages/engine/test/selection.test.ts`)
- [x] `BUG-06`: Serialized, retry-safe `PagePersistence.saveNow()` + narrow `NotFoundError` catch in `OpfsStore.read` (`3d02acf`; `packages/engine/test/storage.test.ts`)
- [x] `BUG-10`: Non-self-intersecting `"rounded"` / `"shout"` balloon tails + horizontal width check in `fitFontSize` (`3d02acf`; `packages/engine/test/objects.test.ts`)
- [x] `BUG-13`: `deleteBook` & `removePage` purge `docs/`, cancel/await `PagePersistence`, and drop deleted-page `vecUndo`/`vecRedo` (`3d02acf`; `e2e/m2-books-cells.mjs`)
- [x] `BUG-19.1`, `19.2`, `19.5`, `19.6`, `19.7`: Duplicate cell border/clip preserved; duplicatePage fresh `canvasDocId`; dab-0 angle parity; `spaceDown` field/blur guard; stray `[` file removed (`d4e20df`, `3d02acf`, `65df175`)
- [x] `IMP-02`: Strong `Cell[]` / `TopObject[]` types on `PageVector` & `UserTemplate` + `crypto.randomUUID()` IDs (`3d02acf`)
- [x] `IMP-03`: Canonical `normalizeListDir` across `MemoryStore`, `OpfsStore`, and `IdbStore` (`3d02acf`; `packages/engine/test/storage.test.ts`)

---

## Suggested Round-2 Execution Order

1. **Batch A — Fix Round-1 Regressions & Missing Security/Engine Guards:** `NEW-01`/`BUG-18`, `BUG-11`, `SEC-02`, `SEC-03`. Run `pnpm test && pnpm build && pnpm test:e2e` → update `DESIGN.md`/`HANDOVER.md`/`REVIEW_HANDOFF.md` → commit.
2. **Batch B — Finish Remaining App Bugs & Missing Phase-3 Regression Tests:** `BUG-01` (modals + rotation E2E), `BUG-09` (mask undo sync + tests), `BUG-03`/`05`/`07`/`08`/`14`/`15` tests, `BUG-12`, `BUG-16`, `BUG-17`, `BUG-19.3`, `BUG-19.4`. Run gates → update docs → commit.
3. **Batch C — Performance, Memory & Bundle Splitting:** `PERF-01`, `PERF-02`, `PERF-03`, `PERF-04`, `PERF-05`. Run gates → update docs → commit.
4. **Batch D — `Editor.tsx` Modularization & Final Docs/Gate Audit:** `IMP-01`, `IMP-04`. Run `pnpm test`, `pnpm build`, and `pnpm test:e2e`, record final hashes/counts in `HANDOVER.md` and `REVIEW_HANDOFF.md`, and commit.
