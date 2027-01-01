# Sketchist — Handover

**State:** active Flutter + Rust implementation.
**Review branch:** `fix/flutter-rust-review-burndown`
**Review base:** `4aad2e4`
**Last updated:** 2026-12-21

## Current state

The application uses Flutter widgets and a Rust engine bridged by `flutter_rust_bridge` v2. The Rust workspace contains `sketchist-core`, `sketchist-format`, `sketchist-export`, `sketchist-storage`, and `sketchist-ffi`. Local persistence is a JSON + tile tree; optional providers synchronize through `.books/` manifests.

The first review-hardening phase is implemented on this branch:

- Shared remote-path validation is applied to manifests and provider read/write/remove/list paths.
- SFTP reads are capped during transfer, and recursive listing has depth, visited-set, and entry limits.
- History loading now rejects oversized files, excess steps/tile lists, and excessive estimated decoded bytes.
- Export overlay parsing clamps border/font/inset values and rendering guards reject extreme stroke geometry.
- Raw RGBA stamp loading uses dimension caps and checked size arithmetic.
- Regression tests cover remote path validation, extreme stamp dimensions, excess history steps, and hostile export numbers.
- Cell deletion now captures a session snapshot of cell JSON, raster tiles, and history. Native restore preserves ID, order, pixels, and history; redo removes cells absent from the target snapshot, pending snapshot IDs cannot be reused, and orphan documents are collected when no snapshot is pending.
- Persisted cell/object numeric validation and provider credential hardening are implemented. Selection animation now uses a repaint notifier, selection edges are memoized, and raster repaint comparisons no longer force every ancestor rebuild.
- Regular and pull-as synchronization now stage downloads on disk and commit them one file at a time, avoiding whole-book RAM accumulation while preserving verify-before-write behavior.
- Verified against the pinned bridge documentation that normal Rust FFI endpoints already use the Rust thread pool with asynchronous Dart bindings; no blanket async migration is needed. Balloon painting now uses model comparisons and viewport-driven invalidation instead of always repainting.
- Floating-paste premultiplication and large resampling jobs now run in worker isolates with sendable data only; small pastes keep the low-overhead synchronous path.
- A chronological journal now covers raster strokes, vector-deletion snapshots, and view rotations. A delete → draw → double-undo regression verifies that the newest operation is reversed first.
- Independent-review triage fixed cell restoration/ID allocation/snapshot eviction, journal re-entrancy and viewport notification, SFTP root paths and parent creation, serialization-failure data loss, tile-length validation, and object ID validation.
- Deep hardening phase eliminated the 3-way FFI lock-order deadlock, premultiplied undo/redo/clip tiles, fixed whole-book `bleed: true` export and transparent `blend_px`, hardened `LocalFsStore` symlinks, `read_json_checked`, remote `manifest.json` verification, SFTP TOFU/timeout/`LSTAT`, `png::Decoder::new_with_limits`, and DoS geometry loops, and fixed Flutter flood-fill journaling, `_feedQ` recovery, `ui.Image`/controller leaks, `CellEditPainter`, and `BookSyncDialog` `_busy` lockup.

See `FIXES_BURNDOWN.md` for incomplete acceptance work and `FIXES_HANDOVER.md` for independent-review instructions. The unified undo journal, complete cell-deletion restoration, asynchronous heavy FFI migration, and editor rebuild-scope work are **not** complete.

## Verified gates — 2026-12-21

All commands were run on this branch after the hardening patch:

```text
just test
  Rust workspace: 269 passed, 1 ignored

just lint
  Clippy: clean with warnings denied

just container-test
  Flutter analyze: no issues
  Flutter tests: 176 passed

cargo test --release -p sketchist-ffi
  Release FFI: 76 passed, 1 ignored

cargo test --release -p sketchist-ffi stroke_frame_budget_8ms_benchmark -- --ignored --nocapture
  Median: 3.84 ms/frame; assertion <8 ms passed
```

These are local verification results, not real-device stylus or live-provider certification. No push has been performed.

## Environment and conventions

- Use `just` for the project gates. The podman container is the canonical Flutter analyze/test path because host SDK versions drift.
- Rust toolchain: current stable Cargo with the workspace lockfile. Do not change dependencies as part of this review patch unless separately approved.
- Regenerate Flutter bridge bindings with `just codegen` after any FFI signature change.
- Keep `DESIGN.md`, `HANDOVER.md`, affected tests, and `FIXES_BURNDOWN.md` current in the same commit as behavior changes.
- Commit locally after each green phase. Pushing is outward-facing and requires explicit user confirmation.

## Remaining high-priority work

1. Extend the chronological journal to non-deletion vector/page edits and persistence, and add a real-FFI Flutter pixel-identity test for cell deletion undo. Raster/deletion/rotation ordering and orphan cleanup are implemented.
2. Replace independent object/view/raster undo stacks with a unified chronological journal.
3. Finish hostile-manifest integration tests and live-provider verification for the new path and transfer guards.
4. Review whether the history load budgets reject legitimate documents; disk-backed pull staging is implemented.
5. Validate all persisted geometry at ingestion/export, not only the currently guarded overlay fields.
6. Keep the verified bridge thread-pool execution model. Large floating-paste/resampling loops are now offloaded; remaining performance work is god-widget rebuild scope and other expensive painters.
7. Reduce selection/editor rebuilds and painter invalidation scope.
8. Complete credential-file/URL hardening and remaining robustness audit.
9. **TODO (platform abstraction):** Evaluate splitting device/OS-specific parts behind a single platform-port so iOS, Android tablets, macOS, Linux, and Windows all work from one modular design without per-target duplication (evidence 2026-12-31: `flutter/lib/native_lib.dart` has no iOS branch and the simulator build injects no Rust dylib — a shared "where does native code live / how is storage rooted" port would have caught both). Aim to reduce, not add, moving parts; document the seam in DESIGN.md before implementing.

## Test and device gaps

Golden-image stroke tests, recorded stylus replay fixtures, integration/E2E user flows, and real Android/iPad/stylus runs remain open. SFTP changes have unit/compile coverage but have not been tested against a live SSH server. Do not mark device or provider acceptance complete from the local gates alone.
