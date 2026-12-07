# GutterPen — HANDOVER.md

**State of play.** What's done, what remains, with re-verifiable claims. Spec/decisions live in `DESIGN.md`; conventions in `AGENTS.md`.

**Working agreement:** every session that changes project state updates this file in the same commit and bumps *Last updated*. Claims here must be falsifiable (commit hash, test count, command). Re-run the gates below before trusting or repeating a claim.

**Last updated:** 2026-12-07 (UTC) · HEAD carries M2–M5, M4 tail, vector undo, webtoon export, M7 desktop shell + SFTP, Linux web-test pass, M2 leftovers (cell view rotation + border width/color/nib UI) · previous HEAD `cafc706` · no remote configured yet — plan: local git server + self-hosted CI runner, both on the user's NAS (see remaining #3 + DESIGN decision log).

## Gates (re-verify in <1 min)
```bash
cd ~/dev/gutterpen
pnpm test          # expect: 153 passed (12 files — includes apps/desktop server/sftp tests)
pnpm build         # expect: 6 packages/apps build Done (incl. apps/desktop)
pnpm test:e2e      # expect: 124 PASS total, six specs (M2 36 + M3 22 + M4 18 + M4b 22 + M5 10 + Storage 16)
                   #         (needs pnpm build first; system Chromium-family browser)
pnpm dev           # stylus-lab at http://localhost:5173
pnpm dev:web       # GutterPen app (bookshelf + editor) at http://localhost:5174
```

## Environment (probed 2026-12-06)
- Dev machine: local Linux desktop (`/home/isaiah/dev/gutterpen`). **Not** the sshfs dev box (`~/dev/ai`).
- Node v24.19.0 · pnpm 12.15.0 (packageManager-pinned) · git 2.55.0.
- No local Mac — iPad builds deferred to rented Mac/CI macOS + TestFlight (DESIGN.md §8).
- pnpm 12 note: `esbuild` build script allowed via root `package.json → pnpm.onlyBuiltDependencies`; re-add entries there if a new dep needs postinstall scripts.

## Done (verified, as of 2026-12-06)
- **Plan & conventions** — `DESIGN.md` (scope, stack, stylus capability matrix incl. desktop, roadmap M0–M7, decision log incl. the M1 software-raster + autosave-snapshot + never-clobber-restore decisions); `AGENTS.md`; device-matrix stub.
- **M0 scaffold** — pnpm workspace, CI workflow (still unrun — no remote), `apps/stylus-lab` probe (Chromium smoke-verified), `.gpen` v0 format (`docs/format-v0.md`, 8 tests).
- **M1 engine core** (`packages/engine`) —
  - `raster/`: `TileGrid` (256px RGBA tiles, dirty tracking, batch before-images), software `stampDab` (soft-edge source-over, destination-out eraser, grain jitter), scanline `floodFill` with tolerance, declarative `ToolSpec` + CORE_PACK (pen/pencil/soft brush/eraser/fill; pressure + velocity-taper dynamics), distance-based dab interpolation incl. incremental live mode (spacing carry across events).
  - `input/`: streamline `Stabilizer` (speed-adaptive) on top of the M0 probe layer.
  - `undo/`: `History` — tile-diff commands, redo = deterministic re-render, bounded depth.
  - `storage/`: `PageStore`/`TileCodec` interfaces, `MemoryStore` + `RawTileCodec` (Node tests), debounced `PagePersistence` — **tiles snapshotted at queue time**, incremental saves, static `load`.
  - `page.ts`: `Page` — live stroke session (begin/append/end), fill-on-down, undo/redo wiring, dirty-tile callbacks.
  - Tests: **49 passing**, incl. regression tests for three real M1 bugs (redo dirty-key drain; autosave stale-buffer read; failed restore overwriting the doc).
- **M1 drawing sandbox** (`apps/web`) — viewport (wheel zoom at cursor, 1-finger pan, pinch zoom, space/middle/alt pan; fingers never draw), coalesced-aware input → `Page`, offscreen compositor (`drawFrame` callable — hidden tabs throttle rAF), toolbar + keyboard (1–5 tools, Ctrl+Z / Ctrl+Shift+Z / Ctrl+Y), OPFS persistence (`OpfsStore` + `PngCodec` via OffscreenCanvas) with restore-on-load; seed-save only when nothing was restored.
  - Browser E2E (headless Chromium, 2026-12-06): stroke → 2061 ink px → `saveNow` → `saved` → reload → `restored:true`, canvas pixel-identical (2061), grid pixel at stroke [17,17,20,138]; undo/redo pixel cycle (2061 ↔ baseline 1310). Also fixed: `ImageBitmap.close()` zeroing width/height before `getImageData`.
- **Docs** — `docs/tutorials/dev-quickstart.md` covers both apps, incl. the `window.__gpen` E2E handle and its rules (call `drawFrame()`/`saveNow()` explicitly; hidden-tab rAF throttle).
- **M2 books & cells** (`packages/engine` cells + `apps/web` React shell) —
  - Engine: `cells/` (shape geometry + canvas↔page transform, border line styles incl. deterministic jagged/calligraphy, stock templates blank/single/2-panel/9-grid/4-koma/manga), `library.ts` (LibraryStore books+index, TemplateStore user templates, doc-id namespacing) — 27 tests.
  - App: hash-router React shell — bookshelf (create/delete, cover thumbs, template picker) and book editor (page thumbs, add/duplicate/remove, apply/save templates, toolbar, keyboard 1–5/Ctrl+Z/C cells-mode toggle/Delete/Escape).
  - Cells: designer (select, move, edge-resize, vertex-drag on polygon/freehand, new freehand cell by dragging empty space, border-style + clip toggles), cell edit mode (double-click/drawings menu → cell's own canvas, full-size), **cell canvases composite back through the page transformed+clipped** (compositor matrix matches engine `canvasToPage`), cell view-transform gestures (alt-drag/alt-wheel; touch 1-finger/2-finger pinch, center-anchored zoom).
  - Bugs found & fixed via the new E2E (all four were WIP-only, never browser-tested before): canvas element missing its ref (app crashed on editor mount); compositor polling `grid.takeDirty()` which `Page` already drains for autosave (strokes never blitted); per-cell `beginPath` in the clip union dropping all but the last cell; effect re-running on every React bump and discarding the raster cache.
  - **E2E harness** (`e2e/`, `pnpm test:e2e`): vite preview + playwright-core + system Edge; 23 checks — bookshelf→book→draw→clip→reload-restore, cell designer→cell canvas→composite→transform→persist, drawings menu.
- **M3 toolset** (`packages/engine` tools + renderers, `apps/web` stamp/pack UI) —
  - Renderers: `sprayDab` (airbrush; deterministic hash spray, rim alpha falloff), `ribbonDab` (flat brush along stroke angle; `Dab.angle` plumbed through), `stampImageDab` (user masks); shared `deposit()` blend extracted from `stampDab`.
  - Core pack now 10 tools (+Pastel, +Chalk, +Flat Brush, +Airbrush, +Stamp); toolbar is registry-driven; keys 1–9 + 0.
  - Tool-pack format: validated `ToolPackManifest` → `compilePack` → specs; `ToolRegistry` (core seeded, import replaces, collisions throw); `.gtoolkit` zip export/import (fflate, deterministic entries); `specToManifest`/`manifestFromSpecs` round-trip.
  - Stamp maker: `StampEditor` (160px scratch canvas, any core tool, auto-trim to alpha bbox, PNG + meta via `StampStore`); stamp picker in the toolbar (user picks beat pack assets); imported pack stamp assets decode to masks; redo captures a stroke's mask at `endStroke`.
  - **Redo-exactness fix**: `samplesToDabs`' closing tip dab was never drawn live → redo added one dab (found by the stamp undo test); redo now replays live dabs exactly (`final=false`).
  - E2E (`e2e/m3-tools.mjs`, 22 checks): all 10 toolbar tools, spray/pastel/ribbon ink, stamp editor→save→picker→paint→reload-persist, `.gtoolkit` import→toolbar→red-color paint→undo/redo.
- **M4 lettering** (`packages/engine/objects` + `apps/web` letter mode) —
  - Engine: balloon/text object model (`TopObject`), balloon polygon + hit-test, deterministic `tailPolylines` (pointed/rounded/thought/shout), `wrapText`/`fitFontSize` with injected measure functions — 14 tests.
  - App: letter mode (`L` / 💬 button): ＋ Balloon / ＋ Text, select/move/corner-resize/rotate/tail-anchor drags, inline text editing (double-click → textarea; Enter/blur commits), style controls (size/color/bold/caps/fill opaque|transparent/tail style/contain-in-cell), Delete removes.
  - Compositor: topmost lettering layer — balloon tail→body→lettering under box-center rotation; contain-in-cell clips to the cell containing the object's center (DESIGN decision log).
  - E2E (`e2e/m4-letter.mjs`, 18 checks): add/edit/move/resize/tail/text-object/transparent/contain/persist-across-reload/Delete. (Two early failures were test bugs — page- vs screen-space drag deltas — app verified correct via instrumented probe.)
- **M5 export** (`apps/web/src/lib/exporter.ts` + `packages/engine/src/export/cbz.ts`) —
  - Compositor refactor: `paintPage` (document content) + `paintPageChrome` (UI handles) extracted from `drawFrame` — the exporter and the live view share one code path, so exports match the screen by construction.
  - PNG page / CBZ book (engine `makeCbz`, fflate) / PDF book (pdf-lib — the planned §5.4 dep; dpi presets 72/150/300, JPEG quality high/medium/low, constant physical page size). Export… modal in the topbar; open surfaces authoritative over disk (unsaved ink exports too). Webtoon vertical strip added later the same day (§6.15: 1080 px-wide stacked PNG, canvas-cap auto-downscale for long books).
  - **Perf fix found by the M2 E2E flake**: `PagePersistence.load` read all 63 meta tile-keys sequentially (~60 missing files) — 5.6 s per cell-canvas load in the full flow. Now enumerates tile files once via `store.list()` (fallback to per-key reads). Load is sub-second; the M2 poll timeout got headroom (15 s) too.
  - E2E (`e2e/m5-export.mjs`, 8 checks): PNG magic+ink content, CBZ entries/names/size-ordering (Node-side unzip), PDF magic + dpi size ordering, UI download flow (filename + valid archive).
- **M5 storage providers** (`packages/engine/src/storage/` + `apps/web` `#/storage`) —
  - Engine (DOM-free, 14 tests): `WebDavClient` (PROPFIND/MKCOL/PUT/GET/DELETE + basic auth; tested against a real in-memory WebDAV server in the unit test), `GoogleDriveClient` + OAuth helpers (implicit flow, drive.file scope; mocked-fetch tests), `StorageConfigStore` (unlimited systems), `zipEntries` (backups).
  - App: `lib/storages.ts` — `StorageTarget` factory (local OPFS / real folder via File System Access API + IndexedDB handle persistence / WebDAV / Drive / iCloud-gated), session-scoped Drive tokens, `backupBytes` (excludes secrets + exports); `StoragePage` (#/storage): platform-appropriate kinds (local default selected; iCloud iOS-only), add forms, dir field default `gutterpen`, test-connection creates the dir, full-backup section (destination dropdown + email/share-as-zip + download); export dialog gained the destination dropdown + "Add storage…" + "Email / share…" (CBZ via Web Share, download fallback); Google OAuth popup callback handled in main.tsx (token posted to opener, never persisted).
  - E2E (`e2e/storage.mjs`, 16 checks): kinds/local-default/dir-default, WebDAV add→test→**dir created server-side**→save, GDrive gating (not-connected note + readable test failure), export dropdown contents, **CBZ written into the WebDAV dir + valid archive (server-side)**, share-fallback download, backup zip contents (library/books/docs in, storage config out) + backup written to WebDAV.
- **M4 tail — presets, recolor, clipboard** (`packages/engine` lettering/region-ops + `apps/web` select mode) —
  - Engine: `lettering/presets.ts` (Plain/Inked/SFX/Outline — pure `apply(base)` generators); region ops `extractRect`/`blitRaster`/`eraseRect` (straight-alpha, page-clipped) — 8 tests.
  - App: select mode (`S` / ▭ button): rect selection + Ctrl+C/X/V — raster copy/cut/paste into **any drawing** (page or cell canvas, paste centered on the cursor hint); object clipboard page→page (fresh ids + offset); balloon fill/border color controls; lettering preset row; Ctrl+S save; action feedback split into `#msg` (the autosave `#status` hook was clobbering "cut"/"pasted" — found by E2E).
  - E2E (`e2e/m4b-polish.mjs`, 16 checks): rect select → copy → cut (erases) → paste into page 2 + cell canvas → object clipboard page→page → SFX preset → red recolor renders → Ctrl+S. (Three spec bugs found on the way: selection highlight counted as ink; openPage resets mode; status collision.)
- **Vector undo (§3.4)** — `BookEditor` snapshot command stack (`commitVector`/`undoVector`/`redoVector`; scene JSON before/after; bounded 80; same-label edits merge within 800 ms = one undo step per gesture). **Mode-aware undo**: cell-canvas/draw mode → raster tile-diff History; cells/letter mode → vector stack. Covered: cell moves/resizes/vertices/freehand/border/clip/template; object add/remove/move/resize/rotate/tail/style/text. E2E: m2 freehand undo/redo + m4b balloon-move undo/redo + raster-undo regression (draw mode). Not covered in v1: page ops, cell view-transform gestures, raster paste.
- **Webtoon export (§6.15)** — `exportBookWebtoonBytes`: 1080 px-wide stacked PNG (jpeg option), canvas-cap auto-downscale for long books; Export dialog row; m5 E2E +2 checks.
- **M7 desktop shell + SFTP** (`apps/desktop`, Electron 45) —
  - `server.ts`: loopback static server for `apps/web/dist` (SPA fallback, traversal guard, mime map) — the app keeps normal browser behavior (OPFS/fetch) with zero UI duplication; `GPEN_DEV_URL` → vite HMR dev. Smoke-verified against the real dist.
  - `preload.ts` bridge (context-isolated): `sftpTest`/`sftpWrite`/`saveFile` (native Save-as… dialog) → export dialog "Save to disk…" (desktop only).
  - `sftp.ts`: ssh2 behind an injectable `SftpConnector`; `sftpMkdirp` (absolute or relative, tolerates existing), `sftpTest` (connect + create dir), `sftpWrite` — 8 tests with a fake session, no network.
  - Storage: new **sftp** kind (desktop-only — setup page shows it when the bridge is present; host/port/user/pass form; dir default `gutterpen`; test creates the dir). Engine `StorageKind` extended.
  - 13 desktop tests (server 5 + sftp 8); electron/ssh2 build scripts allowed via `allowBuilds`; **GUI smoke pending a real desktop** (no display in the dev container) — `pnpm --filter desktop dev` there.
- **Linux web-test pass** (2026-12-07 UTC) + **containerized build** —
  - Full E2E suite (113 checks) green on **Edge 158** and **Brave 157** (`GPEN_E2E_BROWSER=...`); headed smoke on the real Wayland desktop: real mouse input + OPFS restore pixel-identical across reload + screenshot (`docs/testing/screenshots/`).
  - **Vivaldi 8.3** (Chromium 156 core): probe ✓ via headed CDP (`scripts/probe-vivaldi-cdp.mjs`) — its pipe-launch under playwright AND native `--headless` both hang (harness quirk, app loads fine); full E2E blocked, manual smoke recommended. **Firefox 161 (snap)**: automation blocked by snap confinement (playwright can't launch either binary) — manual smoke recommended. Probes for all: `docs/testing/probes/linux-*.json`; device matrix filled (`docs/testing/device-matrix.md`).
  - Tooling: `scripts/probe-browsers.mjs` (capability export per browser), `scripts/smoke-headed.mjs` (headed smoke + screenshot).
  - **Containerized build proven**: `Dockerfile` (node:24-slim + corepack-resolved pnpm@12.15.0, electron binary download skipped) — `podman build` → image 484 MB → **150/150 unit tests + web build pass inside the image**; host OS gets no build libs/tools. pnpm itself needs no global install either: `corepack pnpm …` (or `corepack enable pnpm`) honors the repo pin.

- **M2 leftovers closed (2026-12-07)** — cell view **rotation**: rotate handle above the selected cell (mouse/pen drag about the cell center, Shift snaps 15°) + touch two-finger twist composed with pinch-zoom; engine `rotateCellView(cell, Δ, anchor)` (pure, anchor-invariant `p' = a + R(Δ)(p − a)` — 3 unit tests); view state stays outside vector undo (tracked, like pan/zoom) but persists with the book. Border **width/color + calligraphy nib-angle** toolbar controls (model + renderer already supported them; vector-undoable via `commitVector`; style select got `data-cell-border-style`). E2E m2 +11 checks (25→36): controls update model + red render, color-edit undo/redo, nib radians conversion, handle drag ≈ +90° with the anchor/scale invariant (independent `unmap` oracle), border+rotation persist across reload.

## Remaining
| # | Item | Milestone | Who/how |
|---|---|---|---|
| 1 | ~~Linux web-version testing~~ ✅ done 2026-12-07 (see Done); **remaining**: real pen hardware (this box + user devices) + iPad/Android runs — fill matrix from stylus-lab Export JSON | M0/M1 tail | user + agent |
| 2 | Commit ≥1 real-device stroke JSON as an input-replay fixture (`packages/engine/testdata/`) | M1 tail | after #1 |
| 3 | Git remote + CI/CD — **plan (user, 2026-12-07): local git server on the NAS + a self-hosted runner/server from the same NAS.** When it exists: add the remote, point the runner at this repo, adapt `.github/workflows/ci.yml` to the NAS server's CI (Gitea Actions speaks GH Actions syntax if that's the server), and extend the workflow beyond build+test: add the E2E job (browser in the runner — reuse the `Dockerfile`/podman approach so the runner needs no host toolchain) and keep gates in sync with this file | tail | user NAS setup |
| ~~4~~ | ~~M2 books & cells~~ — ✅ done 2026-12-06 (Done section above + DESIGN.md decision log) | M2 | — |
| ~~5~~ | ~~M3 tool-pack format + stamp/texture maker~~ — ✅ done 2026-12-06 (Done section above + DESIGN.md decision log) | M3 | — |
| ~~6~~ | ~~M4 text + balloons~~ — ✅ complete 2026-12-06 incl. tail (presets, recolor, clipboard) + vector undo (§3.4); deferred: flip (inert for symmetric shapes), auto-balance, page-op undo, raster-paste undo | M4 | — |
| 7 | ~~M5 storage providers~~ ✅ done 2026-12-06 (WebDAV/GDrive/local-folder/iCloud-gated; export+backup destinations). Remaining M5 tail: real-GDrive-credentials validation (needs your Google OAuth client), share/reader view (hosting decision) | M5 tail | user credentials/decision |
| 8 | M6 Capacitor Android → iPad (rented Mac + fastlane + TestFlight) | M6 | needs Apple Developer $99/yr decision |
| 9 | ~~M7 Electron + SFTP~~ ✅ done 2026-12-06 (apps/desktop: loopback server shell, preload bridge, SFTP storage kind, Save-to-disk dialog). Remaining: Pencil double-tap plugin (iOS-native, ships with M6), account/sync interface freeze (design task) | M7 tail | iOS decision (M6) / design |
| 10 | WebGL2/tiled-upload render path **only if** device testing shows frame drops (measure, don't preempt) | M6 prep | stylus-lab/sandbox perf runs on tablets |

M2 leftovers (small): duplicate-page copies cell vectors but not cell-canvas rasters (by design for now); cell canvases are full page-size (1600×2200 RGBA each) — memory policy is open question #2 and matters for the M6 WKWebView limit. (Cell rotation gesture + border width/color/nib UI landed 2026-12-07 — see Done.)

M3 leftovers (small): smudge/blender + loaded-wash brushes not in the M3 row (deferred); `tileable` stamps are metadata-only (true repeating textures land with a later pass); pack stamp assets paint only when the pack declares `stamp.assetId` (no asset-browsing UI yet); core pack export has no assets (core.stamp starts as a dot until a user stamp is picked).

M4 leftovers: SFX stylized-text presets (style-registry generators); clipboard across drawings (§3.3); flip H/V + recolor polish on selection; balloon auto-balance/re-wrap niceties; vector-edit undo (§3.4 — cell designer has the same gap); rect/oval/polygon cell-shape creators for balloons (ellipse-only in v1).

## Known caveats / open questions
- Hidden/background tabs throttle rAF to ~0 frames: the sandbox exposes `drawFrame()` + repaints on `visibilitychange`; browser E2E must call it (sleeping proves nothing).
- stylus-lab `input→frame` needs **real** input (synthetic events have relative timestamps); `pointerrawupdate` needs https/localhost.
- CI untested against GitHub (no remote). `.gpen` v0 unstable until M5; the sandbox's OPFS `docs/<id>/` tile tree is its own interim format and migrates to `.gpen` in M5.
- Open questions (page raster dpi, Wayland matrix results, monetization, sync protocol): DESIGN.md §10.

## Re-verification log
- 2026-12-06 — initial version at `b212a51` (23 tests, Chromium smoke).
- 2026-12-06 (M1) — gates re-run same session: **49 tests**, 5/5 builds Done; E2E draw→save→reload→restore cycle executed (headless Chromium, `vite preview` :5198).
- 2026-12-06 (M2) — gates re-run: **76 tests** (5 files), 5/5 builds Done, `tsc --noEmit` apps/web clean; **E2E 23/23 checks ×4 consecutive runs** (headless Edge via playwright-core, `vite preview` :5199). The 4 M2 bugs listed above were caught by this E2E on first run. One earlier E2E run flaked on the cell-persistence check while debug instrumentation was hammering the session; 4 clean runs since — if it recurs, suspect headless OffscreenCanvas backing-store loss under memory pressure (M6-relevant), not the save path.
- 2026-12-06 (M3) — gates re-run: **98 tests** (6 files; +22 M3), 5/5 builds Done, tsc clean; **E2E 45/45 checks** (M2 23 + M3 22, both specs in one `pnpm test:e2e` run). Redo-exactness bug found by the M3 stamp undo test and fixed.
- 2026-12-06 (M4) — gates re-run: **112 tests** (7 files; +14 M4 objects), 5/5 builds Done, tsc clean; **E2E 63/63 checks** (M2 23 + M3 22 + M4 18, all specs in one run). The two M4 failures on first run were spec bugs (page- vs screen-space drag deltas); an instrumented probe proved the app correct before the spec was fixed.
- 2026-12-06 (M5 export) — gates re-run: **115 tests** (+1 persistence-enumeration), 5/5 builds Done, tsc clean; **E2E 71/71 checks** (M2 23 + M3 22 + M4 18 + M5 8). The M2 cell-persistence check had started failing after the M5 changes — bisected (stash/rebuild) to a real perf regression surface: 63 sequential tile reads per load (5.6 s) vs the spec's 5 s poll; fixed in the engine (list-based enumeration) + poll headroom. M2 spec re-verified green.
- 2026-12-06 (M5 storage) — gates re-run: **129 tests** (9 files; +14 storage), 5/5 builds Done, tsc clean; **E2E 87/87 checks** (M2 23 + M3 22 + M4 18 + M5 8 + storage 16), all five specs in one run. Storage E2E drove a live WebDAV server (CORS-enabled, in-memory) — WebDAV add/test/dir-create and CBZ+backup writes asserted server-side. Two early spec bugs fixed (card-wait race; selectOption regex→string).
- 2026-12-06 (M4 tail) — gates re-run: **137 tests** (10 files; +8 lettering/region), 5/5 builds Done, tsc clean; **E2E 103/103 checks** across six specs (M2 23 + M3 22 + M4 18 + M4b 16 + M5 8 + storage 16). Real bug found by the M4b E2E: the autosave status hook clobbered action feedback ("cut"/"pasted") — split into `#msg` vs `#status`. Also fixed a spec-wide `waitForFunction(fn, {timeout})` options-position mistake (arg position) in the newer specs.
- 2026-12-06 (vector undo) — gates re-run: **137 tests**, 5/5 builds Done, tsc clean; **E2E 111/111 checks** (M2 25 + M3 22 + M4 18 + M4b 22 + M5 8 + storage 16). New checks: freehand-cell undo/redo (m2), balloon-move undo/redo + raster-undo regression in draw mode (m4b) — all green first run.
- 2026-12-06 (webtoon + M7 desktop) — gates re-run: **150 tests** (12 files; +13 desktop server/sftp), **6/6 builds** Done (apps/desktop added), tsc clean; **E2E 113/113 checks** (m5 now 10 with the webtoon strip checks). Desktop static server smoke-tested against the real `apps/web/dist`; `electron --version` verified (v45.6.1). GUI smoke of the Electron window itself pending a real desktop (no display here).
- 2026-12-07 (UTC; Linux web-test pass) — E2E 113/113 on Edge 158 **and** Brave 157; headed Wayland smoke ✓ (real mouse input, OPFS restore pixel-identical, screenshot committed); Vivaldi probed via headed CDP (pipe-launch + native headless hang — harness quirk); Firefox snap unlaunchable under playwright (confinement) — both documented in the device matrix. Container: `podman build` (node:24-slim image, 484 MB) → 150/150 unit tests + web build pass **inside** the container. No code changes to the app itself this pass (test/tooling/docs only): Dockerfile, .dockerignore, scripts/, probes/, screenshot, matrix.
- 2026-12-07 (UTC; M2 leftovers — rotation + border UI) — gates re-run: **153 tests** (12 files; +3 `rotateCellView`), **6/6 builds** Done, tsc clean; **E2E 124/124 checks** across six specs (m2 25→36). All green on the first full run (Edge, headless). New m2 checks: border width/color/nib controls (model + render + undo/redo + radians), rotate-handle drag ≈ +90° with anchor/scale invariant, border+rotation persistence across reload.
