# Fixes handover — independent review requested

**Branch:** `fix/flutter-rust-review-burndown`
**Base for diff:** `4aad2e4`
**Date:** 2026-12-21
**Purpose:** give another agent a precise review of the first hardening phase and a clear list of unfinished work.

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
just test                         # 263 passed, 1 ignored
just lint                         # clean
just container-test               # analyze clean; 174 tests passed
cargo test --release -p sketchist-ffi
                                  # 74 passed, 1 ignored
cargo test --release -p sketchist-ffi stroke_frame_budget_8ms_benchmark -- --ignored --nocapture
                                  # median 3.58 ms/frame; passed
```

The working tree was clean before the documentation/handover files were added for this phase. No remote push was made.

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

- Cell deletion undo can still lose cell raster/history and does not preserve cell identity/order reliably.
- Object, view, and raster undo stacks remain separate and non-chronological; most vector edits are not journaled.
- Heavy network/export/library FFI calls remain synchronous on the UI isolate.
- Whole-book pull buffering and comprehensive persisted-coordinate validation remain open.
- Editor rebuild/paint scope, credential handling, and remaining robustness audit remain open.
- Real stylus/device tests, golden images, integration/E2E coverage, and live provider tests remain open.

## Next agent workflow

1. Read `FIXES_BURNDOWN.md` and review the diff above.
2. Run the focused Rust tests and Clippy; run `just container-test` if Dart/FFI files change.
3. Add the missing hostile-manifest/provider tests or document a concrete reason they cannot run.
4. Update this handover and the burndown with verified results, then commit locally. Ask before any push.
