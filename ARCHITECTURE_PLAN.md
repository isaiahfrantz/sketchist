# GutterPen ARCHITECTURE PLAN — Flutter + Rust Migration (Phase 2)

> Input (both deleted 2026-12-17 as dead TS-era artifacts — recover via git history, e.g. `git show a036e0c:SPEC.md`): `SPEC.md` (Phase 1 audit, commit `7cc0615`) + `migration_handoff.md`.
> Status (2026-12-17): migration **executed** (M1a–M7c + gap-fix slices, DESIGN §11). This plan is retained because it documents the current architecture and live code comments cite its sections; superseded parts defer to DESIGN.md.
> Toolchain reality on the Linux dev host (checked 2026-12-08): **no cargo, no flutter/dart
> installed** → Milestone 1 begins with toolchain bootstrap; iOS/macOS always via CI macOS runners.

---

## 1. Principles

1. **Parity by construction**: every PERF-01..04 bottleneck is architecturally impossible in the new
   stack (integer-keyed tiles, demand-driven invalidation, LRU surface caps, zero-alloc stamping);
   every SEC-01..05 invariant is a Rust-side guarantee, not a UI-side workaround.
2. **Determinism is a test asset**: brush math, undo pixel identity and archive serialization are
   golden-tested in Rust before any Flutter widget consumes them (SPEC §4, §11).
3. **One source of truth per concern**: geometry/raster/state in Rust; pixels-to-screen and
   input-to-samples in Dart; FFI carries buffers, never re-serializes JSON on hot paths.
4. **Retire, don't fork**: the TypeScript app stays the reference implementation until parity gates
   pass, then is archived (not deleted) per §7 milestone 7.

## 2. Monorepo layout

```
/home/isaiah/dev/gutterpen/
├── rust/                      Cargo workspace (edition 2021, stable)
│   ├── gpen-core/             input, raster, geometry, selection, history, document state
│   ├── gpen-format/           .gpen + .gtoolkit serialization, stable JSON, bounded zip
│   ├── gpen-export/           PNG/CBZ/PDF/Webtoon encoders
│   ├── gpen-storage/          local FS, WebDAV, Google Drive, SFTP (TOFU), autosave actor
│   ├── gpen-ffi/              flutter_rust_bridge v2 surface (the ONLY Dart-visible crate)
│   └── tests/                 workspace-level golden fixtures
├── flutter/                   multi-platform Flutter app (ios/android/macos/windows/linux)
│   ├── lib/
│   │   ├── app/               routes: bookshelf, editor, settings, storage
│   │   ├── painter/           CustomPainter viewport, tile textures, vector chrome, ants
│   │   ├── input/             gesture arena: stylus/touch/mouse, palm rejection, shortcuts
│   │   ├── models/            Dart mirrors of FFI DTOs (generated) + UI state (Riverpod)
│   │   └── widgets/           bookshelf, page/cell tree, tool palette/options, modals,
│   │                          stamp & repeat-cell makers, inline text overlay
│   └── integration_test/      the 16 E2E user flows as Flutter integration tests
├── scripts/                   bootstrap, codegen, lint, test, package
├── justfile                   just test / just lint / just codegen / just parity
├── fixtures/                  cross-app parity fixtures (.gpen, PNGs, strokes)
├── legacy/                    archived TS monorepo (apps/, packages/, e2e/) — read-only after M7
├── SPEC.md  ARCHITECTURE_PLAN.md  DESIGN.md  HANDOVER.md  AGENTS.md  REVIEW_HANDOFF.md
└── .github/workflows/         ci-linux.yml, ci-mac.yml (iOS/TestFlight), parity.yml
```

* **Legacy archival plan**: at M7, `git mv apps packages e2e legacy/` in one commit, add
  `legacy/README.md` (frozen at the parity tag), flip `AGENTS.md` rule #5 and `DESIGN.md` §2/§11
  supersession notes; keep `legacy/` buildable on a pinned toolchain for fixture comparison only.
* `justfile` targets: `bootstrap` (rustup + Flutter SDK + codegen), `test` (cargo + flutter),
  `lint` (clippy -D warnings + flutter analyze), `codegen` (flutter_rust_bridge_codegen),
  `parity` (fixture round-trip TS↔Rust while legacy is alive).

## 3. Crate responsibilities

### gpen-core
* `input/`: `StylusSample` DTO, pressure sentinel, pen-button decode, `Stabilizer` (SPEC §3 formula),
  streamline buffer; velocity estimation for taper.
* `raster/`: `TileGrid` (flat `idx = ty*cols+tx`, lazy tiles, integer dirty/batch sets; string keys
  only at `take_dirty()`/`end_batch()`/`snapshot_tiles()` seams), dab math (`blend_pixel`
  bit-identical to SPEC §4), all 8 renderers, `flood_fill` (scanline, tolerance, region clip),
  stroke session with per-tile before-images + replay redo.
* `selection/`: fuzzy `SelMask` (tolerance/gap/inkAlpha, bounded wavefront), `grow_mask`/`shrink_mask`
  (shift-clipped), pixel transforms.
* `geometry/`: cell shapes/borders/textured strokes, `offset_polygon` gap clipping, repeat-cell
  builder, balloon/tail geometry (non-self-intersecting rounded/shout), lettering wrap/fit (font
  metrics via bundled metric tables — risk R2), parented-text clamp/detach.
* `doc/`: `BookFile`/`PageVector`/`TopObject` state, unified undo/redo command stack (raster tile-diff
  + vector scene commands, 800 ms merge window, cap 80), dirty-tile queue with queue-time snapshots.

### gpen-format
* Stable deterministic JSON (canonical key order), `.gpen` v1 reader/writer, `.gtoolkit` manifest
  compiler, `bounded_unzip` (≤500 entries, ≤256 MB expanded), proto-safe + reserved-ID checks.

### gpen-export
* Straight-alpha PNG encode/decode (maxDim bounds, IDAT order, pre-bounded inflate), CBZ builder,
  PDF (72/150/300 dpi over BASE_DPI 300, JPEG tiers .92/.75/.55, progress callback), Webtoon strip
  (1080 wide + downscale cap), backup ZIP (credentials excluded).

### gpen-storage
* `LocalFsStore`, `WebDavStore` (native HTTP, no CORS proxy), `GDriveStore` (OAuth + `state` nonce),
  `SftpStore` (TOFU known-hosts, durable file + memory fallback), `AutosaveActor` (700 ms debounce,
  flush-on-quit, never-clobber-on-empty), backup/restore.

### gpen-ffi (the only crate Dart sees)
* `flutter_rust_bridge` v2 API surface (§4); opaque handles (`TileGridHandle`, `DocHandle`,
  `StrokeSessionHandle`) as `u32` ids into a Rust-side registry; zero-copy `Uint8List` dirty buffers;
## 4. Dart ↔ Rust boundary

| Concern | Dart | Rust | Transport |
|---|---|---|---|
| Pointer/gesture capture, palm rejection, arena | ✔ | – | – |
| Sample normalization → `StylusSample` | ✔ | – | – |
| Stabilization, dynamics, dab stamping, flood fill | – | ✔ | sync FFI, batched samples |
| TileGrid storage + dirty regions | – | ✔ | shared `Uint8List` per dirty-tile batch |
| Texture upload (`ui.Image`), compose, ants, chrome | ✔ | – | `Uint8List` → image upload |
| Selection mask ops, transforms | – | ✔ | sync FFI (mask buffers) |
| Cell/balloon/lettering geometry, hit-test, spatial index | – | ✔ | sync FFI (point buffers) |
| Document state, undo/redo, dirty queue | – | ✔ | sync FFI commands; async snapshots |
| Autosave, storage connectors, backup | – | ✔ | async FFI + Dart progress streams |
| Export encoding (PNG/CBZ/PDF/Webtoon) | – | ✔ | async FFI, progress stream, bytes out |
| `.gpen`/`.gtoolkit` read/write | – | ✔ | async FFI, file bytes |
| UI widgets, modals, pickers, share sheets, a11y | ✔ | – | – |
| Inline text editing overlay | ✔ | – | committed string → FFI |
| Platform channels (Pencil double-tap/squeeze, window, orientation) | ✔ | – | – |

**Latency budget**: pointer event → stabilized samples → Rust stamp → dirty-tile `Uint8List` →
Flutter image upload → paint: **< 1 frame at 120 Hz (< 8 ms)**. The stroke hot path is synchronous
FFI with batched samples per event (no per-sample round-trips); IO/exports run on a Rust worker pool
(tokio) and never block stamping.

**FFI API sketch (gpen-ffi):**
```rust
// sync, hot path
fn stroke_begin(doc: DocHandle, page: PageId, tool: ToolSpecDto) -> u32;      // session id
fn stroke_feed(session: u32, samples: Vec<StylusSampleDto>) -> Vec<DirtyTile>; // {tx,ty,bytes}
fn stroke_end(session: u32) -> UndoTicket;
fn grid_pixels(doc: DocHandle, page: PageId) -> TileBatch;                     // zero-copy pages
fn tile_pixels(doc: DocHandle, page: PageId, tx: u32, ty: u32) -> Vec<u8>;
// sync, vector
fn hit_test(doc: DocHandle, page: PageId, x: f64, y: f64) -> Option<HitDto>;
fn cell_borders(doc: DocHandle, page: PageId) -> Vec<BorderPathDto>;
fn lettering_layout(doc: DocHandle, obj: ObjectId, boxw: f64, boxh: f64) -> LayoutDto;
// async, IO
fn autosave_flush(doc: DocHandle) -> Future<void>;
fn export_png(doc: DocHandle, page: PageId, scale: f64) -> Future<Vec<u8>>;
fn storage_list(kind: StorageKind) -> Future<Vec<StoreEntryDto>>;
```

## 5. Concurrency & rendering pipeline

* **Stroke pipeline (per frame)**: Flutter `Listener` collects raw pointers → Dart normalizes →
  batched sync FFI `stroke_feed` → Rust stamps tiles, returns dirty tile list → Dart uploads each
  dirty tile into a persistent `ui.Image` (texture reuse by `tx,ty`) → `CustomPainter` redraws only
  invalidated tiles + vector chrome. Marching-ants timer runs in Dart at ~90 ms only while selected.
* **Workers (Rust tokio)**: autosave actor (700 ms debounce, queue-time snapshots), export jobs,
  thumbnail generation (nearest-neighbour downsample from tiles, SPEC §6), storage I/O. Bounded pool
  (num_cpus); stamping never queues behind them.
* **Memory**: LRU cap on open `TileGrid` surfaces (≈8, active page + its cells exempt); evicted
  surfaces flush dirty tiles then drop; Dart drops `ui.Image` textures for evicted pages.
* **Invalidation**: demand-driven — repaint only on dirty regions, input, view change, undo, or
  selection-ants tick (PERF-02 parity).
## 6. Milestones (each = tests first, then wire, then green gates, then commit)

* **M1 — Scaffold & bootstrap**: `scripts/bootstrap` (rustup stable, Flutter stable for
  Linux/Android; macOS runners in CI), Cargo workspace + 5 crates skeleton, Flutter app skeleton with
  pan/zoom/rotate canvas (pure Dart), `flutter_rust_bridge_codegen` wired, Stylus-Lab probe ported
  (Rust sample stats + Flutter pointer view). Gates: `cargo test`, `cargo clippy -D warnings`,
  `flutter analyze`, `flutter test` all green; zero warnings.
* **M2 — Raster engine**: Rust `TileGrid` + stabilizer + all 12 core tools + flood fill; golden-buffer
  tests porting raster/tools Vitest suites; dirty-tile GPU upload; live 60–120 fps stroke on Linux
  desktop + Android emulator. Gates: cargo golden parity vs TS fixtures (bit-identical), frame-time
  probe < 8 ms/frame at 120 Hz.
* **M3 — Cells**: shapes, 4% bounds, border styles + texture, multi-use knob, repeat-segment builder,
  z-order offsetPolygon gap clipping + cellGap line, cell-canvas zoomed edit mode with fixed-frame
  clip outline. Gates: cargo geometry tests vs TS; Flutter integration test for the cell flows.
* **M4 — Selection & stamps**: magic-wand SelMask + effects toolbar, cross-surface clipboard,
  StampEditor, `.gtoolkit` import/export (bounded unzip), morphology/transforms. Gates: cargo
  selection tests; integration tests.
* **M5 — Lettering & TopObjects**: balloons, 4 tail styles, parented/free text with clamp/detach +
  bubble-edit view, presets, inline editing, lettering wrap/fit via metric tables; unified
  raster/vector undo-redo. Gates: cargo lettering/geometry tests; undo pixel-identity tests.
* **M6 — Files & storage**: `.gpen` v1 + crash-safe autosave + never-clobber, bookshelf & templates,
  PNG/CBZ/PDF/Webtoon exporters, Local/WebDAV/SFTP(TOFU)/Drive connectors, backup ZIP. Gates: cargo
  serialization round-trips vs TS fixtures; storage integration tests against local WebDAV/SFTP.
* **M7 — Polish & retirement**: responsive tablet/desktop UI, whole-app rotation, rebindable
  shortcuts, a11y semantics, parity verification (16 flows), performance gates on-device, then the
  `legacy/` archival commit + doc supersession (DESIGN §2/§11, AGENTS rule #5, HANDOVER).

## 7. Before & After verification plan

* **Rust**: `cargo test --workspace` ports all 240 Vitest assertions (dab math bit-identical, undo
  pixel identity, selection morphology/bounds, cell clip/gap geometry, lettering wrap/fit, stable
  serialization, bounded unzip, PNG bounds, SFTP TOFU). `cargo clippy --workspace --all-targets --
  -D warnings` at every milestone.
* **Flutter**: `flutter analyze` + `flutter test` (widget + golden images for chrome/painter) +
  `integration_test` covering the 16 E2E user flows (bookshelf → draw → cells → custom cell → magic
  select → lettering → bubble view → export → storage sync → crash/unmount recovery).
* **Parity gates**: `just parity` round-trips `fixtures/` (.gpen, .gtoolkit, stroke PNGs) between the
  legacy TS build and the Rust engine until M7; frame-time (<8 ms @120 Hz) and memory (LRU caps)
  probes in M2/M7.
* **Doc governance**: every milestone commit updates `DESIGN.md` §11 (decision log), `HANDOVER.md`
  (gates + state of play), and affected `docs/tutorials/`; `REVIEW_HANDOFF.md` untouched except
  reviewer rewrites. `AGENTS.md` gains a migration note at M1 (dual-stack rule) and is superseded at
  M7.

## 8. Toolchain & CI

* Linux dev host: bootstrap rustup + Flutter SDK (desktop + Android); iOS/macOS builds only on CI
  macOS runners (Xcode) → TestFlight for iPad (DESIGN.md §8 unchanged).
* CI: `ci-linux.yml` (cargo test/clippy + flutter analyze/test + integration on Linux desktop),
  `ci-mac.yml` (iOS build + TestFlight upload on tag), `parity.yml` (fixtures TS↔Rust while legacy
  lives).

## 9. Risks & mitigations

* **R1 flutter_rust_bridge v2 maturity**: pin a tested version; keep the FFI surface small and
  buffer-centric; fallback = plain Dart FFI (`dart:ffi`) behind the same crate boundary.
* **R2 font metrics**: lettering wrap/fit depends on text measurement; browser and Flutter metrics
  differ → bit-identical lettering goldens across engines are impossible. Mitigation: Rust computes
  layout from bundled metric tables (one source for both engines) and goldens are Rust-internal;
  Flutter renders Rust-computed layout. Cross-engine parity = visual, tolerance-based.
* **R3 Android stylus latency**: verify in M2 on-device; if > 1 frame, move normalization into Rust.
* **R4 PDF crate capability**: pick a maintained Rust PDF writer early in M6 (spike in M1 if time
  permits); fallback = generate PDF via a minimal writer (text + image objects only).
* **R5 Legacy drift during migration**: TS app frozen at the parity tag except security fixes; the
  parity CI catches drift.

---

**Phase 2 gate:** this plan is the deliverable. Per `migration_handoff.md`, Phase 3 (milestone
execution) starts only on explicit user approval.
  `Stream` for progress (export/autosave); sync for the stroke hot path, async for IO.