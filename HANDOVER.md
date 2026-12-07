# GutterPen — HANDOVER.md

**State of play.** What's done, what remains, with re-verifiable claims. Spec/decisions live in `DESIGN.md`; conventions in `AGENTS.md`.

**Working agreement:** every session that changes project state updates this file in the same commit and bumps *Last updated*. Claims here must be falsifiable (commit hash, test count, command). Re-run the gates below before trusting or repeating a claim.

**Last updated:** 2026-12-06 (PST) · **HEAD:** `b212a51` on `main`, working tree **clean** · no remote configured yet.

## Gates (re-verify in <1 min)
```bash
cd ~/dev/gutterpen
pnpm test    # expect: 23 passed (2 files)
pnpm build   # expect: all packages tsc-clean; stylus-lab + web vite builds ok
pnpm dev     # stylus-lab at http://localhost:5173
```

## Environment (probed 2026-12-06)
- Dev machine: local Linux desktop (`/home/isaiah/dev/gutterpen`). **Not** the sshfs dev box (`~/dev/ai`).
- Node v24.19.0 · pnpm 12.15.0 (packageManager-pinned) · git 2.55.0.
- No local Mac — iPad builds deferred to rented Mac/CI macOS + TestFlight (DESIGN.md §8).
- pnpm 12 note: `esbuild` build script allowed via root `package.json → pnpm.onlyBuiltDependencies`; re-add entries there if a new dep needs postinstall scripts.

## Done (verified, as of `b212a51`)
- **Plan & conventions** — `DESIGN.md` (scope, stack decision TS+Vite+custom canvas engine+React, Capacitor/Electron, stylus capability matrix incl. desktop, roadmap M0–M7, decision log); `AGENTS.md`; device-matrix stub.
- **M0 scaffold** — pnpm workspace: `packages/{engine,format,ui}`, `apps/{stylus-lab,web}`, `tsconfig.base.json`, vitest root config, GitHub Actions CI (`install → build → test`, Node 24; CI has not run yet — no remote).
- **`.gpen` v0 format** (`packages/format`) — deterministic zip, manifest + `schemaVersion`, per-page JSON, strict `FormatError` validation. Spec: `docs/format-v0.md`. Tests: 8 (round-trip, byte-determinism, validation branches).
- **Engine input primitives** (`packages/engine/src/input/`) — `StylusSample` type, capability detection, `expandCoalesced`, predicted samples, pressure-0.5 sentinel + Windows-Ink/Wayland hints, barrel/eraser button bits, Quantile/RateCounter. Tests: 15.
- **`apps/stylus-lab`** — live probe page: coalescing/prediction toggles, streamline/width, stylus-only filter, raw-vs-move dedupe (no double-draw), live readouts, session stats (batch/dispatch-lag/input→frame), hints panel, device-info boxes, Export JSON + Save strokes.
- **Browser smoke test (headless Chromium, 2026-12-06):** page loads; caps all `yes` (coalesced/predicted/alt-az/rawupdate); synthetic pen stroke → live readouts correct, 1 stroke counted, dispatch lag p95 0.1 ms, **1362 ink pixels** on canvas. Bugs found & fixed in same commit (raw/move double-draw; untrusted-event `setPointerCapture`).
- **Docs/tutorials** — `docs/tutorials/dev-quickstart.md` (incl. how to run the lab per device and interpret sentinel/lag results).

## Remaining
| # | Item | Milestone | Who/how |
|---|---|---|---|
| 1 | Run stylus-lab on real hardware: dev-machine browser(s) + Chrome/Firefox (Linux: record **X11 vs Wayland**), any Windows/Surface if available, later real iPad via TestFlight | M0 | user + agent; fill `docs/testing/device-matrix.md` from Export JSON |
| 2 | Commit ≥1 real-device stroke JSON under `packages/engine/testdata/` as replay fixture | M0 | after #1 |
| 3 | Configure git remote (GitHub) so CI actually runs; first green CI run | M0 tail | user decides repo location |
| 4 | Engine core: tiled raster viewport, brush engine v1 (pen/pencil/eraser/fill), undo, autosave to OPFS | M1 | agent-led; **raise reasoning effort** for input-pipeline/tile/undo internals |
| 5 | Books & cells (bookshelf UI, templates, cell designer + edit mode + clipping, drawings menu) | M2 | see DESIGN.md §3 |
| 6 | Tool packs + stamp/texture maker | M3 | DESIGN.md §4 |
| 7 | Text + balloons (tails, transparency, contain-in-cell) | M4 | DESIGN.md §3.2 |
| 8 | Export/storage: PDF quality presets, CBZ, cover, OPFS/WebDAV/GDrive providers | M5 | DESIGN.md §5 |
| 9 | Capacitor Android → iPad (rented Mac + fastlane + TestFlight) | M6 | needs Apple Developer $99/yr decision |
| 10 | Electron desktop + SFTP; Pencil double-tap plugin; sync interface freeze | M7 | DESIGN.md §2 |

## Known caveats / open questions
- `input→frame` metric reads `—` for **synthetic** events (constructor timestamps are relative); real input only. Documented in the tutorial.
- `pointerrawupdate` requires https/localhost — LAN-http testing won't show raw events (by design).
- CI untested against GitHub (no remote yet). Format v0 is explicitly unstable until M5.
- Open questions list (page raster dpi, Wayland row results, monetization, sync protocol): DESIGN.md §10.

## Re-verification log
- 2026-12-06 — initial version written at `b212a51`; gates run same session (23 tests, builds green, Chromium smoke test above).
