# Sketchist — Design

> Active specification for the Flutter + Rust application.
> Status: living design; implementation state and verified gates are in `HANDOVER.md`, and the review work is tracked in `FIXES_BURNDOWN.md`.

## 1. Vision

Sketchist is an offline-first comic drawing application for artists. A user opens a bookshelf, opens a book, and draws pages containing raster artwork, editable panel cells, balloons, captions, and lettering. The application must work without an account or network connection.

The product targets **Linux, macOS, Windows, Android, and iOS**, with Linux as the development and primary desktop test target. Mobile and stylus behavior must be verified on real devices rather than inferred from desktop results.

Guiding principles:

- One native Rust engine and one Flutter UI across supported platforms.
- Offline-first local persistence; network providers are optional.
- Deterministic raster and geometry behavior covered by native tests.
- Stylus-grade input where the platform exposes pressure, tilt, coalescing, and related capabilities.
- Declarative tools and templates; no arbitrary third-party code execution.

## 2. Architecture

```text
Flutter widgets and CustomPainter
        │
        │ flutter_rust_bridge v2
        ▼
sketchist-ffi
        │
        ├── sketchist-core       input, raster, geometry, selection, lettering
        ├── sketchist-format     bounded PNG/tile codecs
        ├── sketchist-export     PNG/SVG/PDF/CBZ/webtoon composition
        └── sketchist-storage    local files, providers, autosave, .books sync
```

Crate responsibilities:

- **`sketchist-core`**: deterministic input stabilization, dab rendering, tiled raster operations, cell geometry/clipping, selection masks, and lettering geometry/rendering.
- **`sketchist-format`**: straight-alpha RGBA PNG encoding/decoding with input and dimension limits.
- **`sketchist-export`**: page and book compositors and encoders.
- **`sketchist-storage`**: local filesystem store, provider implementations, JSON/tile persistence, history persistence, and `.books/` synchronization.
- **`sketchist-ffi`**: the only Rust surface consumed directly by Flutter. Generated bindings live under `flutter/lib/bridge/` and are regenerated after FFI signature changes.

The stroke hot path is intentionally synchronous and batched: pointer samples cross the boundary together, Rust returns dirty tiles, and Flutter uploads those tiles as textures. Network I/O, large exports, and other heavy work must not be allowed to block that path; see the open burndown item for the remaining asynchronous-FFI migration.

## 3. Document model

```text
Library
└── Book
    ├── metadata (title, author, page order, RTL flag, page setup)
    ├── Cover (a page flagged as cover)
    └── Pages[]
        ├── background: blank | template
        ├── PaintLayers / page raster tiles
        ├── Cells[]                 editable vector shapes and cell canvases
        └── TopObjects[]            balloons, captions, text, images
```

Cells are closed vector paths with an associated raster canvas and viewport transform. Cell editing, clipping, resizing, vertex editing, border styles, z-order, and intersection/gap behavior belong to the engine and persisted document model.

Balloons and text remain vector overlays. Balloon tails, thought trails, text wrapping/fitting, parented text, containment, and stacking order must preserve the same scene when exported.

## 4. Rendering and input

- Raster storage uses **256 px tiles** with straight-alpha RGBA in Rust.
- Dirty tiles crossing to Flutter are premultiplied RGBA buffers suitable for texture upload.
- Vector overlays remain exact paths for hit testing, clipping, and crisp rendering at different zoom levels.
- Pointer samples are normalized in Dart and stabilized/dabbed in Rust. Pressure, tilt, coalesced samples, and pen-button state are preserved where available.
- The CPU renderer is authoritative. GPU preview code must never feed pixels back into authoritative tiles, undo, or synchronization hashes; the experimental preview path is disabled by default.

## 5. Persistence and synchronization

Current local layout:

```text
library/index.json
books/<bookId>/book.json
docs/<docId>/tiles/*.png
docs/<docId>/history.json
stamps/
settings/
```

Writes use atomic temporary-file-and-rename behavior. Local paths are confined to the library root and symlink-skipping traversal is used for listings. Provider credentials are stored outside the synced library in the configuration directory.

The `.books/<bookId>/` synchronization format uses per-file SHA-256 manifests, conflict copies, and push/pull/offload operations. Remote manifest paths and remote transfers must be validated and bounded before they reach a provider. Pull downloads are staged under `sync-state/pull-staging/` and committed one file at a time, preserving atomicity without retaining a whole book in RAM. WebDAV, Google Drive, and SFTP are provider implementations behind the same storage abstraction; capability-specific behavior remains subject to device testing.

The `.gpen` book archive and `.gtoolkit` tool-pack interchange formats are not yet complete; the current JSON + tile tree is the authoritative local format.

## 6. Export

Supported export paths include PNG, SVG, PDF, CBZ, and vertical webtoon strips. Page and book composition should use the same document semantics as the editor, including cells and lettering overlays.

Export input is untrusted when it comes from a synced or imported document. Numeric geometry, object counts, image dimensions, and allocation sizes must be validated or bounded before rendering/encoding. Large exports must be asynchronous and must not retain unnecessary whole-book buffers.

## 7. Undo, autosave, and recovery

The intended model is a single chronological command journal covering raster strokes, vector edits/deletions, page operations, and view operations, with coalesced slider/gesture edits and persisted raster before-images.

A chronological journal now orders raster strokes, vector-deletion snapshots, and view rotations, with page-aware dispatch and attribution-safe tap cleanup. Cell deletion retains a session-local snapshot of cell JSON, raster tiles, and history so native undo can restore identity and pixels. Orphaned documents are collected when no snapshot is pending, including after process restart. Non-deletion vector/page edits, journal persistence, and a Flutter pixel-level undo test remain open in `FIXES_BURNDOWN.md`.

Autosave is debounced and uses atomic writes; persisted raster history survives page close/reopen. A crash-recovery journal, version-history snapshots, and a stronger flush-on-quit guarantee remain open.

## 8. Performance requirements

- Target 60 fps drawing on a mid-tier tablet at typical page sizes, with input-to-pixel latency within one or two frames.
- Keep Flutter widget rebuilds off the per-sample raster hot path.
- Use dirty-tile invalidation, bounded caches, and demand-driven repaints.
- Measure release-mode native stroke performance and real-device stylus performance separately. A desktop benchmark is not a substitute for tablet validation.
- Heavy network/export/library operations must run off the UI isolate; selection animation and painter invalidation must not rebuild the entire editor unnecessarily.

## 9. Testing and quality gates

Required gates:

```bash
just test                 # Rust workspace tests
just lint                 # Rust Clippy with warnings denied
just container-test       # canonical Flutter analyze + tests
cargo test --release -p sketchist-ffi
cargo test --release -p sketchist-ffi stroke_frame_budget_8ms_benchmark -- --ignored --nocapture
```

Rust unit/regression tests cover engine, format, export, storage, and FFI behavior. Flutter widget and real-FFI tests cover application flows. Golden-image stroke fixtures, recorded stylus input replay, integration/E2E flows, and real-device runs remain required backlog items.

## 10. Roadmap and non-goals

Near-term work is tracked in `FIXES_BURNDOWN.md`: complete correct undo and cell deletion behavior, confine and bound remote synchronization, validate untrusted documents, move heavy FFI work off the UI isolate, and reduce editor rebuild/paint scope.

Longer-term product work includes mobile/device verification, complete archive/tool-pack interchange, broader page/layer tools, accounts/sharing, and additional export destinations.

Explicit non-goals include animation, real-time multi-user co-editing, 3D/poseable references, halftone/screen-tone rendering, scripted dialogue management, and OCR lettering.

## 11. Decision log

- **2026-12-08 through 2026-12-12 — Flutter + Rust migration.** Adopt a Flutter UI with a Rust engine bridged by `flutter_rust_bridge` v2. The native engine owns deterministic raster, geometry, serialization, and storage logic; Flutter owns widgets and texture presentation.
- **2026-12-18 — raster performance work.** Batch stroke snapshot registration and use optimized blend spans/SIMD where available while preserving pixel equivalence. GPU preview remains non-authoritative and disabled by default.
- **2026-12-21 — review hardening phase.** Add shared remote-path validation, bounded SFTP reads/listing, load-side history budgets, defensive export numeric limits, and checked raw RGBA dimensions with regression tests. Larger undo and asynchronous-FFI changes remain explicitly tracked rather than partially hidden.
- **2026-12-21 — cell deletion snapshot phase.** Retain deleted cell documents and capture their JSON, tiles, and history under the library lock. Native restore preserves cell ID, stacking position, raster, and history; redo deletes cells absent from the target snapshot and ID allocation avoids pending snapshots. Orphan collection runs when no snapshot is pending.
- **2026-12-21 — input, credential, and UI hardening.** Validate persisted cell/object numbers, reject URL userinfo and unsafe cleartext hostname trust, create credential temporary files with restrictive permissions from creation, and drive selection animation/raster invalidation without full-editor rebuilds.
- **2026-12-21 — bounded pull staging.** Both regular and pull-as modes now hash-check downloads into disk-backed staging before committing files individually. Success and hash-failure cleanup tests cover the staging lifecycle.
- **2026-12-21 — FFI execution-model verification and balloon repaint fix.** The pinned Flutter Rust Bridge documentation confirms that normal non-`async` Rust endpoints use its Rust thread pool with asynchronous Dart bindings, so a blanket async migration is unnecessary. Balloon painting now compares final model fields, listens to the viewport notifier, and avoids unconditional repaints.
- **2026-12-21 — floating-paste isolate offload.** Preview premultiplication and large floating-paste resampling run through `Isolate.run` with typed data/primitive snapshots only. Small pastes retain the synchronous path to avoid isolate startup overhead; a cross-isolate equivalence test covers the pixel algorithm.
- **2026-12-21 — chronological undo journal milestone.** Added typed raster/vector/view commands and a single dispatcher, with raster-end callbacks, page-aware undo/redo, and attribution-safe tap cleanup. A delete → draw → double-undo widget regression verifies operation ordering; non-deletion vector/page edits and persistence remain follow-up work.
- **2026-12-31 — tablet input model UX-TOUCH-01 (real-iPad bring-up).** Pen and finger are both ink on tablets: touch joined stylus/mouse as drawable, replacing the earlier stylus-only rule that made Pencil-less iPads unable to draw, stamp, or place balloons. Navigation is explicit: a pan tool (toolbar), an optional pivot-arc two-finger pan where a still finger plus a moving finger/stylus drags the page 1:1, pinch zoom that never rotates, plus middle-drag/wheel on desktop. The pan tool carries a persisted "require pan tool" selector (exclusive by default). Zoom +/−, the orientation toggle, and the pan tool were grouped into a new screen-tools dropdown; first run now provisions the platform default storage silently with the welcome editor kept as fallback, and iOS config moved from an XDG dot-dir (sandbox-denied) to `Library/Application Support`.
- **2026-12-21 — independent-review triage.** Fixed cell restoration ID handling, cell ID allocation across creation paths, snapshot eviction, journal re-entrancy/viewport notification, SFTP root paths/parent creation, serialization-failure data loss, tile-length validation, and object ID validation. Other reviewer findings remain tracked in `FIXES_BURNDOWN.md`.
