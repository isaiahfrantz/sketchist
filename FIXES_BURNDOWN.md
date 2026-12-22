# Review fixes burndown

Branch: `fix/flutter-rust-review-burndown`
Review base: `4aad2e4`
Last updated: 2026-12-21

A item is complete only when its code/tests land, affected active documentation is updated, and relevant gates pass. No push is authorized by this file.

## P0 — correctness and data loss

- [ ] **Cell deletion undo preserves the complete cell document — partial; regressions fixed.**
  - Fixed: decoded cell IDs now use the original JSON string, all cell-creation paths share retained-document/snapshot ID allocation, and book/page deletion evicts matching snapshots.
  - **Regression (`flutter/lib/home.dart:1816-1822, 1852-1890`):** `_applyDeleteOp` passes decoded `Map` `m` to `idOf(String)`, which catches `TypeError` and returns `''`, bypassing `restoreDeletedCell` and duplicating every surviving cell on undo/redo.
  - **ID collision (`rust/sketchist-ffi/src/cells.rs:403, 626, 678`):** `cells_apply_template`, `cells_add_shape`, and `cells_add_grid` ignore retained docs and `deleted_cell_snapshots()`, colliding with pending snapshots.
  - **Orphan GC leak (`rust/sketchist-ffi/src/library.rs:333-336, 407-447, 460-467`):** Deleting a page or book does not evict matching `deleted_cell_snapshots`, disabling orphan collection for the rest of the session.
  - Still open: real-FFI Flutter pixel-identity test and cross-session journal semantics.
- [ ] **Unified chronological undo/redo journal — partial; lifecycle safeguards added.**
  - Fixed: undo/redo are re-entrancy guarded and await `_feedQ`; deleted-page commands are removed and rotation undo/redo notifies the viewport. Non-journaled raster operations and `_feedQ` error recovery remain open.
  - **Desync (`flutter/lib/home.dart:1248-1269, 1402-1488, 1568-1584, 4283-4312`):** `_floodAt`, selection transforms/erase/invert/recolor, and `_commitFloatingPaste` push to Rust undo without recording a `JournalCommand`, desynchronizing journal depth and `_clearAttributedTapMark`.
  - **Re-entrancy & lifecycle (`flutter/lib/home.dart:1941-2081, 3021-3056, 5422`):** `_undo`/`_redo` lack a re-entrancy lock, `await _feedQ`, and `mounted` checks; deleted pages remain in journal; `vp.rotation = ...` does not call `vp.notify()`, so raster/balloons fail to repaint on rotation undo/redo.
  - Still open: non-deletion vector edits, page operations, coalescing, and persistence.
- [ ] **3-way FFI lock-order deadlock (`rust/sketchist-ffi/src/{library.rs,stroke.rs,surface.rs}`).** `doc_page_save`/`surface_flood_fill` lock `surface → library::CELL`, `doc_page_open` locks `library::CELL → surface::REGISTRY → surface`, and `surface_open` eviction locks `surface::REGISTRY → surface`. Never nest `with_local_store` and `with_grid`, and release `REGISTRY` before locking surfaces.
- [ ] **Silent data loss in `LibraryStore::save_book` and `read_json` (`rust/sketchist-storage/src/lib.rs:76-79, 368-378`).** `save_book` uses `serde_json::to_vec(&file).unwrap_or_default()`, overwriting `book.json` with 0 bytes on serialize failure (`NaN`/`Inf`). `read_json` conflates missing vs corrupt/I/O error, allowing `save_book` (and template/stamp stores) to wipe `library/index.json`.
- [x] **SFTP root paths and parent creation — fixed.** Root endpoints now preserve relative paths and writes create parent directories; a root-path regression test covers the join logic. Live-server write verification remains open.
- [ ] **Broken rendering/export contracts:**
  - Fixed: `TopObjectsPainter` now uses `super(repaint: vp)` so viewport transforms invalidate it.
  - **Whole-book export with `bleed: true` (`rust/sketchist-ffi/src/export.rs:439-502`):** `compose_book_pages` returns `1672×2272`, but webtoon/CBZ/PDF hardcode `1600×2200` (panics in webtoon, errors in CBZ/PDF).
  - **Straight-alpha `DirtyTile` on undo/redo/clip (`rust/sketchist-ffi/src/stroke.rs:687-755`, `cells.rs:333-338`):** `surface_undo`, `surface_redo`, and `cells_clip_page` return straight-alpha instead of premultiplied RGBA.
  - **Uncaught `_feedQ` rejection (`flutter/lib/home.dart:4862, 5403-5410`):** A single FFI error permanently poisons `_feedQ` for all subsequent strokes and exit saves.
  - **Export parity (`rust/sketchist-ffi/src/export.rs:242-318`, `sketchist-export/src/lib.rs:391-406`, `metrics.rs:60-95`):** Export never composites cell-canvas rasters; `blend_px` premultiplies into straight-alpha on transparent exports; `bundled_font_for` ignores `bold` (`Comic Neue Bold` never used); lettering export omits rotation, `contain_in_cell`, transparent fill, rect shape, `allCaps`, outline, and tail styles.
- [ ] **Remote manifest path confinement & sync integrity — partial.**
  - **Manifest gaps (`rust/sketchist-storage/src/book_sync.rs:448-466, 677-705, 854-862, 1126-1172`):** Restrict `manifest.files` to `book.json` / `docs/<bookId>--*` (prevent deleting `copies/`), verify `manifest.book_sha256` and `manifest.book_id`, verify `bf.meta.id == book_id` before `upsert_index`, reject duplicate manifest paths, and bound `archive_remote_primary`.
  - **Local symlink bypass (`rust/sketchist-storage/src/lib.rs:195-258`):** `LocalFsStore::{read, write, list(prefix), modified_ms}` follow leaf/intermediate symlinks.
  - Still open: hostile-manifest push/pull/delete integration tests and live-provider verification.
- [ ] **Bounded SFTP transfer, TOFU, and listing — partial.**
  - **SFTP TOFU (`rust/sketchist-storage/src/providers.rs:1622-1654`):** Fail-open `read_to_string().unwrap_or_default()`, default-umask creation window before `chmod 0600`, ignored `writeln!` errors, and concurrent-pin duplicate lockout race.
  - **SFTP safety (`rust/sketchist-storage/src/providers.rs:1749-1790, 1860-1916`):** Add `tokio::time::timeout`, use `LSTAT` (`symlink_metadata`) instead of `STAT` in `list`, and stop falling back to root listing on invalid `prefix`.
  - Still open: oversized-file/cyclic-listing tests and real SFTP server verification.

## P1 — availability and responsiveness

- [ ] **Load-side resource budgets & PNG/HTTP limits — partial.**
  - **History budget mismatch (`rust/sketchist-storage/src/lib.rs:678-681, 899-908`):** `MAX_HISTORY_DECODED_BYTES` (128 MiB = 512 tiles across 80 steps) silently wipes valid saved history (just 2 full-page fills on 2400×3200) and counts empty `0`-byte tiles toward the cap.
  - **PNG pre-IHDR limits (`rust/sketchist-format/src/lib.rs:79-109`):** Use `png::Decoder::new_with_limits` before `read_info()`, clamp `max_dim` to `MAX_DIM`, and verify `bit_depth` and `out.buffer_size() == want`.
  - **Cap mismatch & staging leaks:** Align `MAX_HTTP_RESPONSE_BYTES` (32 MiB) with 64 MiB pull/history/SFTP cap; remove empty `PullStage` dirs and sweep crashed pulls; fix Mode 1 orphan empty book on staged read error.
  - **WebDAV/Drive bounds (`rust/sketchist-storage/src/providers.rs:901-969, 1326-1455`):** Cap total WebDAV PROPFIND entries/requests; enforce `safe_remote_path` in `DriveStore`, fix hardcoded `--gpen_boundary`, and stop caching partial paginated listings.
- [ ] **Validate untrusted geometry & eliminate DoS loops — partial.**
  - **Infinite loops / OOM:** Bound/finite-check `fit_font_size` (`lettering/geometry.rs:230-242`, infinite loop on `Inf`/`>=1e16`), `DabWalk::segment` (`raster/stroke.rs:52-71`), `dash_polyline`/`stamp_polyline` (`sketchist-export/src/lib.rs:423-526`, unclamped `page.setup.border_width`), `linestyles::{textured, jagged}` (`cells/linestyles.rs:48, 90`), and `shrink_mask` (`selection.rs:355-394`, unbounded `r: i32`).
  - **`NaN` & overflow guards:** Reject `NaN` before `.clamp()` in `page_set_setup` and `cells.rs`; fix `shape_mask`/`grow_mask` integer overflows (`selection.rs:325-336, 652-653`), `TileGrid::restore_tiles` length panic (`raster/mod.rs:726-734`), `encode_pdf_multi` div-by-zero (`sketchist-export/src/lib.rs:142-179`), and `compose_webtoon` `u32` overflows (`L688-L692`).
  - Still open: hostile end-to-end export prompt-return tests.
- [x] **Heavy FFI execution model verified.** The pinned Flutter Rust Bridge 2.13 documentation confirms normal non-`async` Rust endpoints use its Rust thread pool with asynchronous Dart bindings. No blanket async migration is required; keep the synchronous stroke hot path unchanged.
- [ ] **Reduce editor rebuild, paint scope, and native/UI bottlenecks — partial.**
  - **Whole-book export memory & lock contention (`rust/sketchist-ffi/src/export.rs:416-433`):** Stream pages without holding `library::CELL` for the whole book or buffering all full-res pages in RAM; skip 28 MB overlay allocation on empty pages.
  - **Hot-path contention & batching:** Replace `surface::REGISTRY` `RwLock::write()` on every `arc_for` (`surface.rs:46-54`); batch pointer samples per frame & decompose `tilt`/`orientation` (`home.dart:4837-4863`); reuse SFTP sessions instead of a new Tokio runtime + SSH handshake per file (`providers.rs:1733-1791`); cache parsed `FontRef`s (`metrics.rs:80-95`); fix `simd_x86.rs` redundant gather+load (`L80-L129`) and `TileGrid::clip_inside` allocating empty tiles (`raster/mod.rs:682`).
  - **Flutter rebuilds, painters & leaks:** Reduce `PageEditorState` drag `setState` scope; cache `Path.combine` in `_paintThought` and `_CellOverlayPainter`; fix `CellEditPainter.shouldRepaint` self-comparison (`cells.dart:426-433`) and `BookSyncDialog` `_busy` missing `try/finally` (`book_sync_ui.dart:180-402`); fix `ui.Image` leaks in `FfiTileImages.uploadDirty` (`raster.dart:219-234`) and undisposed controllers/viewports/`TextPainter`s; stop eager O(N) startup thumbnail/page loading; await `_saveChain` in `_saveAndCloseCurrent`/`flushForExit` and hook desktop `didRequestAppExit`.

## P2 — hardening and robustness

- [ ] **Credential-file and URL hardening — partial.** Core secret temp files and URL userinfo checks landed; follow-ups: remove `#[derive(Debug)]` from `ProviderConfig` (`providers.rs:283`), fix `migrate_legacy_config_dir` temp-file permission window (`library.rs:89-99`), canonicalize `is_dangerous_root` (`library.rs:279-286`), strip `userInfo` in `exportDestinationUri` (`export.dart:195-207`), wrap `_ExportDialog._email` in `try/finally` for temp cleanup (`home.dart:9806-9809`), and fix `ProviderConfig::validate` empty-host / IPv6 SFTP edge cases.
- [x] **Checked FFI buffer arithmetic.** Raw RGBA stamp loading now has dimension caps, checked size calculations, and extreme-dimension regression coverage.
- [ ] **Remaining robustness & CI/release audit.**
  - **Rust robustness:** Replace `.unwrap()` in `stroke_history()` (`stroke.rs:515`) and add RAM cap; add `sync_all()` + OS error propagation in `LocalFsStore::write`; reject unsafe ZIP entry names & Zip32 count/size truncations (`zip.rs:54-137`); serialize RMW on `app_settings_write` and `providers.json`; validate `id` in `page_add_object` and `library_delete_book`; optimize `sha256_hex` (avoid 2× buffer copy), `LibraryStore::delete_book` (`list("docs")`), and `DriveStore::enumerate` cloning.
  - **CI & release hygiene:** Fix `.github/workflows/release.yml` (all 4 platform builds omit `sketchist-ffi`) and Android/iOS native lib bundling in `release-platforms.yml`; pin/verify `appimagetool` SHA-256 in `release-linux.yml`; untrack `rust/perf.data` and `rust/perf.data.old`.

## Documentation and verification

- [x] Preserve the pre-cleanup design/handover material in `legacy_ts_design.md` for archival reference.
- [x] Rewrite active `DESIGN.md` and `HANDOVER.md` around Flutter + Rust only; remove superseded early-stack material from active review documents.
- [x] Keep this burndown and `FIXES_HANDOVER.md` current for the landed phase.
- [x] Run and record `just test`, `just lint`, `just container-test`, and the release FFI benchmark for this phase.
- [x] Obtain an independent full-project review (2026-12-21): uncovered regressions and gaps above; re-review after fixes land.

## Phase 1 landed code (pending independent acceptance)

- Shared remote-path validation at manifest/provider boundaries.
- SFTP capped reads and recursive-listing guards.
- History load budgets and hostile-step regression test.
- Export numeric clamps/renderer guards and parser regression tests.
- Checked raw RGBA stamp dimensions and extreme-dimension regression test.

## Phase 2 landed code (pending independent acceptance)

- Session-local deleted-cell snapshots with native exact restore.
- Redo deletion of cells absent from the target snapshot.
- ID allocation guards for retained documents and pending snapshots.
- Generated bridge bindings and a native identity/order/tile/history round-trip test.

## Phase 3 landed code (pending independent acceptance)

- Orphaned cell-document collection when no undo snapshot is pending.
- Credential-file, URL-userinfo, cleartext-host, and loaded-config hardening.
- Persisted cell/top-object numeric validation.
- Selection repaint notifier, edge memoization, and raster repaint comparisons.

## Phase 4 landed code (pending independent acceptance)

- Disk-backed staging for regular and pull-as synchronization.
- Per-file hash/size verification and cumulative transfer budget enforcement during download.
- Staging cleanup after success, download failure, and commit failure; regression coverage for hash mismatch and successful pull-as.

## Phase 5 landed code (pending independent acceptance)

- Corrected the stale assumption that all normal FFI endpoints block the UI isolate.
- Balloon painter field comparisons, viewport repaint notifier, hoisted color regex, and a shouldRepaint regression test.

## Phase 6 landed code (pending independent acceptance)

- `Isolate.run` offload for clip premultiplication and large floating-paste resampling.
- Primitive/typed-data snapshots only; no `ui.Image` crosses isolate boundaries.
- Small-paste synchronous fast path and cross-isolate pixel-equivalence regression test.

## Phase 7 landed code (pending independent acceptance)

- Typed chronological journal commands and single undo/redo dispatcher.
- Raster-end recording exactly once per real stroke session.
- Page-aware vector/raster dispatch and attribution-safe tap cleanup.
- Delete → draw → double-undo widget regression coverage.

## Phase 8 — reviewer triage fixes

- Fixed cell restoration ID handling, centralized cell ID allocation, and snapshot eviction on book/page deletion.
- Added journal re-entrancy/feed draining, deleted-page cleanup, and viewport notification.
- Fixed SFTP root path joining and parent directory creation.
- Prevented empty-book writes on serialization failure, added restore-tile length checks, and validated object IDs.
- Remaining reviewer findings are still open; this is not a full-project completion claim.

## Explicitly deferred until design work

The unified undo journal and asynchronous FFI migration are architectural changes, not one-line patches. They remain open rather than being partially hidden behind unrelated fixes. Real stylus/device validation and golden-image/E2E coverage remain separate backlog items.
