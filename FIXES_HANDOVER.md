# Fixes handover — independent review requested

**Branch:** `fix/flutter-rust-review-burndown`
**Base for diff:** `4aad2e4`
**Date:** 2026-12-21
**Purpose:** give another agent a precise review of the landed hardening phases and a clear list of unfinished work.

## Landed in this phase

### Remote confinement and SFTP bounds

Files:

- `rust/sketchist-storage/src/providers.rs`
- `rust/sketchist-storage/src/book_sync.rs`

Changes:

- Added `safe_remote_path` and applied it to WebDAV read/write/remove/list results and SFTP path resolution.
- Remote manifests are rejected if the book ID is invalid or any file path is empty/unsafe.
- SFTP reads use `AsyncReadExt::take(MAX_SFTP_READ_BYTES + 1)` and reject buffers above the cap.
- SFTP listing tracks depth and visited directories, caps entries, and filters unsafe returned paths.
- Added a unit test for valid paths and traversal/URL-trick rejection.

### Load and render hardening

Files:

- `rust/sketchist-storage/src/lib.rs`
- `rust/sketchist-ffi/src/export.rs`
- `rust/sketchist-core/src/lettering/render.rs`
- `rust/sketchist-ffi/src/stamps.rs`

Changes:

- History loading caps input bytes, stack depth, per-step tile lists, and estimated decoded bytes before decoding.
- Overlay numeric parsing rejects non-finite values and clamps border widths, font sizes, and insets.
- Lettering disc/stroke/union renderers reject extreme widths and non-finite/oversized segments.
- Raw RGBA stamp loading uses dimension caps and checked size calculations; source indices use `usize` arithmetic.
- Added regression tests for excess history steps, extreme stamp dimensions, and hostile export numbers.

## Verification already run

```text
just test                         # 267 passed, 1 ignored
just lint                         # clean
just container-test               # analyze clean; 176 tests passed
cargo test --release -p sketchist-ffi
                                  # 76 passed, 1 ignored
cargo test --release -p sketchist-ffi stroke_frame_budget_8ms_benchmark -- --ignored --nocapture
                                  # median 3.84 ms/frame; passed
```

The working tree was clean before the documentation/handover files were added for this phase. No remote push was made.

## Phase 2 — cell deletion snapshots

Files:

- `rust/sketchist-ffi/src/library.rs`
- `rust/sketchist-storage/src/lib.rs`
- `flutter/lib/home.dart`
- `flutter/lib/library.dart`
- `flutter/test/home_test.dart`
- generated `library` bridge bindings

Changes:

- Deleted cells retain their document tree and a session snapshot of JSON, tile bytes, and history.
- `library_restore_deleted_cell` restores the original ID, index, tiles, and history under the library lock.
- Flutter redo now deletes current cells absent from the target snapshot.
- Cell ID allocation scans retained documents and pending snapshots to prevent reuse.
- A native round-trip test verifies identity, order, tile bytes, history bytes, and ID non-reuse.

Additional review questions:

1. Permanent deletion currently retains the document tree and session snapshot. Confirm the intended trash lifecycle before calling this item complete; cleanup must not destroy a pending undo snapshot.
2. Snapshots are session-local. Verify that this matches the desired undo persistence model and that storage-root changes cannot restore stale data.
3. The Flutter fake intentionally returns `false` for native restore and exercises the JSON fallback; the native Rust round-trip is the document preservation test. Add a real-FFI widget pixel test when the harness supports it.
4. Code generation was run; unrelated stale generated wrapper edits were reverted. Re-run codegen only if you intend to refresh all generated files and review the resulting diff carefully.

## Phase 3 — lifecycle, credentials, validation, and UI

Additional landed changes:

- Orphaned cell documents are collected only when no deleted-cell snapshot is pending; a restart regression test covers collection.
- Provider temporary files use unique `create_new` files with Unix mode `0600`; URL userinfo is rejected and sanitized for display; invalid loaded configs cannot build remote clients; cleartext hostname-suffix trust was removed.
- Cell shapes reject odd/excess/non-finite/out-of-range points, and top objects reject unsafe numeric ranges/content sizes.
- Marching ants use a `ValueNotifier`, selection edges are memoized, and `RasterPainter.shouldRepaint` compares inputs.

Review these specifically:

1. Confirm orphan collection cannot delete a document needed by a pending snapshot or an active page/cell.
2. Check credential compatibility with existing local configurations, especially mDNS/LAN hostnames and URL userinfo.
3. Confirm the new geometry limits are appropriate for freehand artwork and older documents.
4. Verify the ants notifier animates correctly and raster invalidation still updates after tile/viewport changes.

## Phase 4 — disk-backed pull staging

`rust/sketchist-storage/src/book_sync.rs` now uses `PullStage` for both pull modes. Downloads are hash/size checked into `sync-state/pull-staging/`, then read one file at a time during commit. Cumulative transfer limits are enforced during staging, and staged files are removed after success or failure.

Review specifically:

1. Verify staging paths cannot collide with library documents or sync manifests.
2. Check cleanup on every early return, including corrupt `book.json`, local write failure, and create-book failure.
3. Confirm the cumulative byte budget remains appropriate for large books and tablet storage.
4. Run the sync tests with a failing remote/local store if adding further fault-injection coverage.

## Phase 5 — bridge verification and balloon repaint

The pinned Flutter Rust Bridge 2.13 concurrency documentation was checked before changing FFI code. It specifies async Dart + sync Rust as non-blocking Dart with Rust thread-pool execution. Therefore the earlier blanket statement that every normal endpoint runs inline on the UI isolate was incorrect and has been removed from the active burndown.

`flutter/lib/balloons.dart` now listens to `CanvasViewport`, compares all final `BalloonSpec` render fields in `shouldRepaint`, and reuses one color regex. `flutter/test/balloons_test.dart` verifies identical content does not repaint while changed geometry does.

Review specifically:

1. Confirm viewport notifications still repaint after pan/zoom/rotate.
2. Check that replacing balloon objects, rather than mutating them, is preserved throughout the editor.
3. Continue with Dart-side floating-paste/resampling CPU work rather than an unnecessary FFI rewrite.

## Phase 6 — floating-paste isolate offload

`flutter/lib/editor_widgets.dart` now offloads clip premultiplication and large floating-paste resampling with `Isolate.run`. The closure captures typed pixel data and primitive transform values, never a `ui.Image`. Small clips retain the synchronous path to avoid startup overhead. `flutter/test/floating_paste_test.dart` compares isolate and synchronous output byte-for-byte.

Review specifically:

1. Confirm large transforms still produce identical pixels and small-paste behavior remains responsive.
2. Check isolate error handling and disposal when an edit is committed while another paste is active.
3. Continue with remaining widget rebuild scope rather than changing the verified FFI threading model.

## Phase 7 — chronological undo journal milestone

Added `flutter/lib/undo_journal.dart`, a raster `onEnd` callback, and a single journal dispatcher in `home.dart`. Raster strokes, vector-deletion snapshots, and view rotations now share chronological order. The attribution-gated tap cleanup removes only a matching raster journal entry.

`home_test.dart` now covers delete → draw → Undo (stroke removed first) → second Undo (deletion restored).

Review specifically:

1. Verify every stroke close/cancel/page-close path records exactly once.
2. Check page-switching during undo/redo and legacy raster-history fallback.
3. Non-deletion vector edits, page operations, coalescing, and persistence are not complete; do not mark the full journal item done.

## Phase 8 — independent-review triage

Verified fixes include cell restoration ID handling, shared cell ID allocation, snapshot eviction, journal re-entrancy/feed draining/deleted-page cleanup/viewport notification, SFTP root path joining and parent creation, serialization-failure handling, restore-tile length checks, and object ID validation.

The reviewer’s remaining findings are intentionally still open in `FIXES_BURNDOWN.md`; this phase is not a claim of full-project completion. Re-run the gates after any further changes and update the burndown with verified status only.

## Independent review checklist

Please inspect the actual diff with:

```bash
git diff 4aad2e4...HEAD -- rust FIXES_BURNDOWN.md FIXES_HANDOVER.md DESIGN.md HANDOVER.md
```

Prioritize these questions:

1. **Compatibility of `safe_remote_path`.** It intentionally rejects percent signs, query/fragment markers, empty interior components, and dot segments. Check whether any legitimate existing provider path relies on those characters. Empty input is allowed only for root listing; manifest file names must be nonempty.
2. **SFTP behavior.** Verify the `Take` reader and listing error conversion under the pinned `russh-sftp` API. There is no live SSH server test in this phase; request one before provider acceptance.
3. **History policy.** The new 64 MiB input and 128 MiB estimated decoded-byte budgets may reject large legitimate histories. Confirm that this fail-closed behavior is acceptable or tune it with a documented memory budget and tests.
4. **Export coverage.** Border/font/inset values are clamped and several renderer loops have guards, but arbitrary coordinates and object counts are not comprehensively validated yet. Do not mark the original export-DoS item fully closed without hostile end-to-end tests.
5. **Remote coverage.** Unit tests cover the path helper; push/pull/delete integration with hostile manifests and cyclic SFTP listings still need tests.
6. **Regression scope.** No Dart source or FFI signatures changed in this phase. Confirm that generated bindings did not need regeneration and that the full Flutter gate remains valid.

## Not fixed / do not claim complete

- Cell deletion has native snapshot restore and orphan cleanup; a real-FFI Flutter pixel test and broader cross-session journal semantics remain open.
- Raster, deletion snapshots, and rotation now share a chronological journal; other vector/page edits and persistence remain outside it.
- Normal FFI endpoints use the bridge Rust thread pool; large paste/resampling loops are offloaded, with remaining UI-isolate work concentrated in widget rebuilds and expensive painters.
- Comprehensive persisted-coordinate validation remains open; whole-book RAM buffering has been replaced by disk staging.
- Editor rebuild/paint scope, credential handling, and remaining robustness audit remain open.
- Real stylus/device tests, golden images, integration/E2E coverage, and live provider tests remain open.

## Next agent workflow

1. Read `FIXES_BURNDOWN.md` and review the diff above.
2. Run the focused Rust tests and Clippy; run `just container-test` if Dart/FFI files change.
3. Add the missing hostile-manifest/provider tests or document a concrete reason they cannot run.
4. Update this handover and the burndown with verified results, then commit locally. Ask before any push.
