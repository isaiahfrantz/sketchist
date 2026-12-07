# GutterPen — HANDOVER.md

**State of play.** What's done, what remains, with re-verifiable claims. Spec/decisions live in `DESIGN.md`; conventions in `AGENTS.md`.

**Working agreement:** every session that changes project state updates this file in the same commit and bumps *Last updated*. Claims here must be falsifiable (commit hash, test count, command). Re-run the gates below before trusting or repeating a claim.

**Last updated:** 2026-12-06 (PST) · previous HEAD `d228449` on `main`; M1 lands in the commit that includes this file · no remote configured yet.

## Gates (re-verify in <1 min)
```bash
cd ~/dev/gutterpen
pnpm test     # expect: 49 passed (3 files)
pnpm build    # expect: 5 packages/apps build Done
pnpm dev      # stylus-lab at http://localhost:5173
pnpm dev:web  # M1 drawing sandbox at http://localhost:5174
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

## Remaining
| # | Item | Milestone | Who/how |
|---|---|---|---|
| 1 | Run stylus-lab **and the M1 sandbox** on real hardware: dev-machine browsers (Linux: record **X11 vs Wayland**), any Windows/Surface pen, later real iPad TestFlight | M0/M1 tail | user + agent; fill `docs/testing/device-matrix.md` from Export JSON |
| 2 | Commit ≥1 real-device stroke JSON as an input-replay fixture (`packages/engine/testdata/`) | M1 tail | after #1 |
| 3 | Git remote + first green CI run | tail | user decides repo location |
| 4 | M2 books & cells: React shell, bookshelf/pages/templates, cell designer + cell edit mode + clipping, drawings menu | M2 | DESIGN.md §3; raise reasoning for cell-transform/clip internals |
| 5 | M3 tool-pack format + stamp/texture maker | M3 | DESIGN §4 |
| 6 | M4 text + balloons (tails, transparency, contain-in-cell) | M4 | DESIGN §3.2 |
| 7 | M5 PDF/CBZ export, cover, storage providers (WebDAV/GDrive) | M5 | DESIGN §5 |
| 8 | M6 Capacitor Android → iPad (rented Mac + fastlane + TestFlight) | M6 | needs Apple Developer $99/yr decision |
| 9 | M7 Electron + SFTP; Pencil double-tap plugin; sync interface freeze | M7 | DESIGN §2 |
| 10 | WebGL2/tiled-upload render path **only if** device testing shows frame drops (measure, don't preempt) | M6 prep | stylus-lab/sandbox perf runs on tablets |

## Known caveats / open questions
- Hidden/background tabs throttle rAF to ~0 frames: the sandbox exposes `drawFrame()` + repaints on `visibilitychange`; browser E2E must call it (sleeping proves nothing).
- stylus-lab `input→frame` needs **real** input (synthetic events have relative timestamps); `pointerrawupdate` needs https/localhost.
- CI untested against GitHub (no remote). `.gpen` v0 unstable until M5; the sandbox's OPFS `docs/<id>/` tile tree is its own interim format and migrates to `.gpen` in M5.
- Open questions (page raster dpi, Wayland matrix results, monetization, sync protocol): DESIGN.md §10.

## Re-verification log
- 2026-12-06 — initial version at `b212a51` (23 tests, Chromium smoke).
- 2026-12-06 (M1) — gates re-run same session: **49 tests**, 5/5 builds Done; E2E draw→save→reload→restore cycle executed (headless Chromium, `vite preview` :5198).
