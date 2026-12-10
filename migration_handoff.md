# GutterPen — Flutter + Rust Migration Handoff

> **How to use this document:** Hand this file as the system/task prompt to the architect/engineering agent executing the migration. It embeds the role, target stack, GutterPen repository map, domain constraints, and strict phase-gated execution protocol.

---

## Role & Objective

You are a **Senior Principal Systems & Mobile Architect**. Your task is to migrate **GutterPen** — an existing TypeScript/React comic & manga drawing application — into a high-performance, cross-platform native application built with **Flutter (Dart)** for the UI and canvas presentation, and **Rust** for the core drawing engine, comic panel/balloon geometry math, spatial indexing, state management, storage/sync connectors, and file serialization.

---

## Target Platforms & Stack

* **Platforms:** iOS (iPadOS primary tablet target), Android, macOS, Windows, and Linux.
  * *Environment note:* Primary local dev/build host is Linux (`/home/isaiah/dev/gutterpen`), where Linux desktop and Android builds can be verified locally; no local Mac is available, so iOS/macOS builds target CI macOS runners / rented Mac + TestFlight (see `DESIGN.md` §8 and `AGENTS.md`).
* **Frontend:** **Flutter (latest stable)** using `CustomPainter` / Impeller-friendly rendering (`ui.Image` tile textures, GPU-clipped vector paths, zero widget rebuilds on the active stroke path), handling pointer/stylus pressure, tilt, altitude/azimuth, hover previews, palm rejection (`PointerDeviceKind.stylus` vs `touch`), Apple Pencil double-tap/squeeze platform channels, multi-touch pan/pinch/rotate gestures, rebindable desktop keyboard shortcuts, orientation handling, and accessibility semantics.
* **Core Engine:** **Rust (stable)**, handling input streamline stabilization, stroke dab interpolation, deterministic brush physics (`solid`, `textured`, `spray`, `ribbon`, `stamp`, `smudge`, scanline `floodFill`), tiled straight-alpha RGBA raster compositing (`256×256` tiles), content-aware fuzzy selection masks & pixel transforms, comic panel (`Cell`) & balloon/lettering (`TopObject`) geometry, spatial indexing (e.g., R-tree / quadtree for hit-testing, erasing, and dirty-region queries), unified undo/redo command history, storage backends (Local FS, WebDAV, Google Drive, SFTP), and project/export serialization (`.gpen`, `.gtoolkit`, PNG, CBZ, PDF, Webtoon strip).
* **FFI Layer:** **`flutter_rust_bridge` (v2+)** for zero-copy / low-overhead synchronous and asynchronous Dart-to-Rust communication (passing batched pointer samples and dirty-tile RGBA byte buffers without JSON serialization bottlenecks).

---

## Existing Repository Context (What You Are Migrating)

Before auditing individual files, orient yourself to the current TypeScript pnpm monorepo (`/home/isaiah/dev/gutterpen`):

* **Living Product & History Docs:**
  * `DESIGN.md` — Product vision, comic domain model, input matrix, UX decisions (§1–§11, including §6.26–§6.38i).
  * `HANDOVER.md` — Current verified feature inventory and test gate counts (233 Vitest unit tests, 325+ Playwright E2E checks across 16 specs).
  * `REVIEW_HANDOFF.md` — Recent security, correctness, and performance audit (pay special attention to `PERF-01`..`PERF-04` so the Rust + Flutter architecture eliminates those bottlenecks by construction, and `SEC-01`..`SEC-05` so security invariants carry forward).
  * `AGENTS.md` — Standing engineering conventions (doc sync, test discipline, milestone commits). *Note: `AGENTS.md` Rule #5 and `DESIGN.md` §2 reflect the original browser-first TypeScript stack decision; part of Phase 2 is planning the clean superseding update to `DESIGN.md` §2/§11, `AGENTS.md`, and `HANDOVER.md` once approved.*
  * `docs/format-v0.md` & `packages/format/src/` — Experimental `.gpen` ZIP container spec and deterministic JSON serializer.
* **Current Packages & Apps:**
  * `packages/engine/src/` — Framework-agnostic TypeScript core:
    * `input/` (`types.ts`, `probe.ts`, `stabilizer.ts`, `streamStats.ts`) — Pointer sample normalization, coalesced/predicted handling, speed-adaptive streamline stabilizer.
    * `raster/` (`tileGrid.ts`, `dab.ts`, `stroke.ts`, `toolSpec.ts`, `selection.ts`, `pngStraight.ts`) — `256×256` RGBA straight-alpha `TileGrid`, 12 core tools (`CORE_PACK`), deterministic dab renderers (`stampDab`, `sprayDab`, `ribbonDab`, `stampImageDab`, `smudgeDab`), scanline `floodFill`, fuzzy magic-wand `SelMask` with gap-bridging BFS, morphology (`growMask`/`shrinkMask`), and pixel transforms (extract/erase/recolor/invert/flip/rotate/stretch).
    * `cells/` (`types.ts`, `geometry.ts`, `linestyles.ts`, `templates.ts`, `repeat.ts`) — First-class comic panels (`rect`, `ellipse`, `polygon`, `freehand`), 4% page-margin clamping, cell-canvas view transforms (`q = s·R(θ)·(p − t)`), `offsetPolygon` overlap gap clipping, border styles (`solid`, `dashed`, `calligraphy`, `jagged`, `none` + deterministic `texture` jitter), stock page templates, and custom repeat-segment cell builder (`buildRepeatCell`).
    * `objects/` & `lettering/` (`types.ts`, `geometry.ts`, `presets.ts`) — Topmost speech balloons (opaque/transparent, `containInCell` center-based clip), deterministic tails (`pointed`, `rounded`, `thought`, `shout`), parented & free text objects (`TextObject.parent {id, dx, dy}`), word-wrap/auto-fit math, and lettering presets (`Plain`, `Inked`, `SFX`, `Outline`).
    * `tools/pack.ts` — Declarative `.gtoolkit` brush pack manifest compiler & ZIP importer/exporter.
    * `undo/history.ts` & `page.ts` — Live stroke session (`Page`), per-tile before-image undo + deterministic stroke-replay redo.
    * `library.ts`, `storage/` (`persistence.ts`, `config.ts`, `webdav.ts`, `gdrive.ts`), `export/` (`cbz.ts`, `zip.ts`) — Bookshelf/template stores, debounced queue-time tile persistence, WebDAV/Google Drive clients, bounded ZIP reader/writer, CBZ builder.
  * `apps/web/src/` — React UI shell & Canvas2D compositor (`lib/editor.ts`, `lib/compositor.ts`, `lib/exporter.ts`, `lib/view.ts`, `lib/orientation.ts`, `lib/shortcuts.ts`, `lib/clipboard.ts`, `lib/selectionOps.ts`, `lib/storages.ts`, `lib/store.ts`, `ui/Bookshelf.tsx`, `ui/Editor.tsx`, `ui/CanvasView.tsx`, `ui/RepeatCellBuilder.tsx`, `ui/StampEditor.tsx`, `ui/SettingsPage.tsx`, `ui/StoragePage.tsx`).
  * `apps/desktop/src/` — Electron shell (`main.ts`, `preload.ts`, `ipc.ts`, `server.ts`, `netguard.ts`, `sftp.ts` with TOFU known-hosts).
  * `apps/stylus-lab/src/` — Stylus capability & latency diagnostic probe.
  * `e2e/*.mjs` — 16 end-to-end behavioral specifications locking in user flows.

---

## Strict Execution Phases

**Do NOT start writing application code immediately.** Follow these three phases strictly in order, **pausing for user approval after Phase 1 and after Phase 2**:

### Phase 1: Codebase Audit & Specification Extraction

1. **Scan the existing TypeScript repository** to map out every detail of:
   * **Core data models:** Library/Bookshelf, Book metadata (`rtl`, page order, cover), Page (`1600×2200` default) & Cell drawing surfaces, Layers, `TileGrid` (`256×256` straight-alpha RGBA tiles), Strokes, Samples/Points, `ToolSpec` Brushes & dynamics curves, `StampMask`s, Color/Blend/Erase modes, `SelMask` pixel selections, vector `Cell`s (shapes, borders, view transforms, `cellGap` overlap rules, repeat-cell specs), `TopObject`s (balloons, tails, parented/free text, lettering presets), and Document/Archive formats (both the interim `LibraryStore` key-value tree and `.gpen` / `.gtoolkit` ZIP containers).
   * **Input handling:** Mouse, touch, and stylus/Apple Pencil/desktop tablet pressure, tilt, altitude/azimuth, velocity-taper fallback for finger/mouse, coalesced/high-rate sample ingestion, streamline `Stabilizer`, palm rejection, multi-touch pan/pinch/twist gestures, mode auto-switching gestures (e.g., tapping a bubble jumps to Letter mode in-gesture; magic-wand routing; multi-use cell knob angular rotate + radial scale + 450 ms long-press), and keyboard/pen-button shortcuts.
   * **Rendering pipeline & performance profile:** Software tile stamping, Canvas2D offscreen compositing, cell-canvas clipping & inverse fixed-frame clip-window rendering in cell edit mode, z-ordered cell overlap `offsetPolygon` even-odd clipping & behind-cell separation lines, topmost rotated balloons/tails/text, marching-ants selection outlines, and UI handles — plus current bottlenecks (`PERF-01`..`PERF-04` in `REVIEW_HANDOFF.md`) that the new engine must solve cleanly (dirty-tile GPU uploads, demand-driven frame scheduling, LRU surface memory caps, integer-keyed tile storage).
   * **State management & Undo/Redo history architecture:** Dual raster tile-diff + stroke-replay `History` vs 800 ms-merged vector scene history (and how to unify or coordinate them cleanly in Rust), cross-surface raster/vector clipboard, and debounced crash-safe autosave (queue-time tile snapshotting, never-clobber-on-empty-load invariant).
   * **File import/export formats & storage connectors:** `.gpen` book archive, `.gtoolkit` tool packs, user stamps & custom cell/page templates, PNG page export, CBZ book archive, PDF export (72/150/300 DPI + JPEG quality tiers + progress callback), 1080 px Webtoon vertical strip export (with tall-book downscale cap), full library backup ZIP (excluding credentials), and Local FS / WebDAV / Google Drive OAuth / SFTP (with TOFU host-key verification) providers.
2. **Identify web-specific dependencies, browser workarounds, or unused legacy code** that should be dropped or replaced by native Rust/Flutter equivalents (e.g., React/Vite DOM shell, OPFS/IndexedDB storage shims, CSS `#root.rotated` 90° transform hack, SVG data-URI cursor workarounds, Electron loopback HTTP server & CORS WebDAV proxy, `fflate`/`pdf-lib` JS libraries, `createImageBitmap` fallbacks, debug E2E scratch scripts).
3. **Output a structured `SPEC.md` document** at `/home/isaiah/dev/gutterpen/SPEC.md` detailing the exact functional requirements, complete data schemas, mathematical formulas/invariants, security bounds (e.g., ZIP bomb caps, PNG dimension validation, TOFU host keys), and edge cases.
4. **PAUSE and wait for explicit user approval before starting Phase 2.**

---

### Phase 2: Architecture & Phased Implementation Plan

1. **Propose the monorepo directory structure** (e.g., `/rust` Cargo workspace with focused crates such as `gpen-core`, `gpen-storage`, `gpen-export`, `gpen-ffi`; `/flutter` multi-platform Flutter app; `/justfile` or `/scripts` for `flutter_rust_bridge_codegen`, linting, tests, and platform builds; and a clear deprecation/archival plan for the legacy TypeScript `apps/` and `packages/` once parity is verified).
2. **Define the exact boundary between Flutter (Dart) and Rust:**
   * **What stays in Dart:** Adaptive UI widgets (Bookshelf, Sidebar page/cell tree, collapsible GIMP-style icon ToolPalette, slide-out & long-press ToolOptions, ViewControls, Export/Storage/Settings modals, Custom Cell & Stamp Maker UIs), native file pickers & OS share sheets, platform channels (Apple Pencil double-tap/squeeze, native window/orientation hooks), raw pointer/gesture capture (`Listener`), inline text-input editing overlay, and `CustomPainter` viewport rendering (uploading dirty RGBA tiles into GPU `ui.Image` textures, drawing vector chrome/overlays).
   * **What moves to Rust:** Input stabilization & brush dynamics, dab interpolation & tile pixel stamping/blending, `TileGrid` & layer compositing math, fuzzy selection BFS & morphology/transforms, comic cell/repeat-cell/border/balloon/tail geometry, R-tree/quadtree spatial indexing for hit-testing & dirty culling, unified document state & undo/redo command history, deterministic `.gpen`/`.gtoolkit` serialization, PNG/CBZ/PDF/Webtoon export encoding, and native filesystem / WebDAV / SFTP / Google Drive storage I/O.
   * **FFI & Concurrency Design:** Specify exact `flutter_rust_bridge` v2 data transfer patterns (sync vs async calls, zero-copy `Uint8List` dirty-tile buffers, background worker pool for autosave/export/thumbnails without blocking live stroke stamping, and <1 frame input-to-pixel latency budget at 60–120 Hz).
3. **Break the build into incremental, testable milestones**, for example:
   * *Milestone 1:* Monorepo scaffold + `flutter_rust_bridge` v2 pipeline + blank pan/zoom/rotate canvas + Flutter/Rust Stylus Lab probe.
   * *Milestone 2:* Rust `TileGrid`, streamline `Stabilizer`, all 12 core brush/fill/smudge tools, dirty-tile GPU texture upload, and live 60–120 fps stroke rendering.
   * *Milestone 3:* Comic `Cell`s (shapes, 4% page bounds, border styles/textures, multi-use knob, custom repeat-segment cell builder, z-order `offsetPolygon` overlap gap clipping, and cell-canvas zoomed edit mode with fixed-frame clip outline).
   * *Milestone 4:* Content-aware magic-wand `SelMask`, selection effects toolbar, cross-surface clipboard, user `StampEditor`, and `.gtoolkit` brush pack import/export.
   * *Milestone 5:* Lettering & `TopObject`s (balloons, 4 tail styles, parented & free text layout/auto-fit, presets, inline editing) + unified raster/vector Undo/Redo history.
   * *Milestone 6:* `.gpen` v1 file format & crash-safe autosave, Bookshelf & templates, PNG/CBZ/PDF/Webtoon exporters, and storage connectors (Local FS, WebDAV, SFTP with TOFU, Google Drive).
   * *Milestone 7:* Responsive tablet/desktop UI polish, whole-app rotation/orientation support, rebindable keyboard shortcuts, accessibility semantics, parity verification, and TypeScript retirement.
4. **Define a Before & After Verification Plan:**
   * **Rust unit & golden-buffer tests (`cargo test`):** Porting all 233 TypeScript unit assertions (deterministic brush rendering, undo/redo pixel identity, selection morphology & bounds, cell clip/gap geometry, lettering wrap/fit, deterministic archive serialization, bounded unzip & SFTP TOFU security checks).
   * **Flutter widget, golden-image & integration tests (`flutter test`):** Covering the 16 E2E user workflows (bookshelf → draw → cell designer → custom cell → magic select → lettering → export → storage sync → crash/unmount save recovery).
   * **Behavioral parity & performance gates:** Frame-time budget (<8 ms/frame at 120 Hz on active strokes), memory budget (LRU cap on open page/cell tile caches), and fixture compatibility checks against the TypeScript app.
   * **Repo documentation governance:** Explicit plan for updating `DESIGN.md`, `HANDOVER.md`, `AGENTS.md`, and `docs/` tutorials alongside each milestone commit.
5. **Output this plan as `ARCHITECTURE_PLAN.md`** at `/home/isaiah/dev/gutterpen/ARCHITECTURE_PLAN.md`.
6. **PAUSE and wait for explicit user approval before starting Phase 3.**

---

### Phase 3: Execution & Verification

* Once Phases 1 and 2 are explicitly approved by the user, implement the project **milestone by milestone**.
* Write comprehensive **Rust unit tests (`cargo test`)** for all geometry, brush math, spatial queries, serialization, and state mutations **before** wiring up the corresponding Flutter UI in each milestone.
* Run full verification gates at the end of every milestone and ensure **zero compiler or linter warnings**:
  * `cargo test --workspace`
  * `cargo clippy --workspace --all-targets -- -D warnings`
  * `flutter analyze`
  * `flutter test`
* Commit cleanly at the end of every green milestone and keep `DESIGN.md` and `HANDOVER.md` updated in the same commit per `AGENTS.md`.

---

## Immediate First Step

**Begin Phase 1 now.** Inspect the workspace file tree and key TypeScript files across `packages/engine`, `packages/format`, `apps/web`, `apps/desktop`, `apps/stylus-lab`, and `DESIGN.md`, then present your audit findings and draft `/home/isaiah/dev/gutterpen/SPEC.md`. Remember to **stop and ask for approval** once `SPEC.md` is ready.
