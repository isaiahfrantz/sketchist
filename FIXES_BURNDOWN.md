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
- [ ] **Unified chronological undo/redo journal — partial; flood-fill, lifecycle & recovery hardened.**
  - Fixed: undo/redo are re-entrancy guarded, await `_feedQ`, check `mounted` after `await`s, purge deleted-page commands, and notify the viewport on both undo/redo and interactive rotate-tool drags; `_floodAt` now records `JournalKind.raster` commands; `_feedQ` recovers from transient errors instead of permanently poisoning strokes/exit saves; `_saveAndCloseCurrent` awaits `_saveChain`.
  - Still open: non-deletion vector edits, page operations, selection-edit undo history in Rust, coalescing, and persistence.
- [x] **3-way FFI lock-order deadlock (`rust/sketchist-ffi/src/{library.rs,stroke.rs,surface.rs}`).** Un-nested `doc_page_open` (loads into local `TileGrid` before `surface_insert`), `doc_page_save` (snapshots `PagePersistence` before `with_local_store`), `surface_flood_fill` (builds fill region before `with_grid`), and `surface_open` eviction (releases `REGISTRY` before locking surfaces). Replaced `REGISTRY` write-lock on `arc_for` with read-lock + atomic LRU ticks.
- [x] **Silent data loss in `LibraryStore::save_book` and `read_json` (`rust/sketchist-storage/src/lib.rs`).** `save_book` propagates JSON serialization errors; `read_json_checked` distinguishes missing vs corrupt `library/index.json` so `save_book`/`upsert_index` cannot wipe the index on parse failure.
- [x] **SFTP root paths and parent creation — fixed.** Root endpoints now preserve relative paths and writes create parent directories; a root-path regression test covers the join logic. Live-server write verification remains open.
- [ ] **Broken rendering/export contracts — core bugs fixed; cell-canvas/lettering parity open:**
  - Fixed: `TopObjectsPainter` uses `super(repaint: vp)`; whole-book export with `bleed: true` uses bleed-adjusted dimensions for CBZ/PDF/webtoon (with regression test); `surface_undo`, `surface_redo`, and `cells_clip_page` return premultiplied RGBA via `drain_dirty`; `_feedQ` catches transient errors; `blend_px` uses straight-alpha Porter-Duff `src-over`; `bundled_font_for_weight` resolves `Comic Neue Bold`; `encode_pdf_multi` rejects 0-dim pages; `compose_webtoon` uses checked arithmetic.
  - Still open: export does not yet composite per-cell raster canvases or full lettering features (rotation, `contain_in_cell`, transparent fill, rect shape, `allCaps`, outline, tail styles).
- [ ] **Remote manifest path confinement & sync integrity — hardened; live-provider tests open.**
  - Fixed: `read_remote_manifest` restricts `manifest.files` to `book.json` / `docs/<bookId>--*`, rejects duplicates, verifies `book_sha256` and `book_id` directory match; Mode 2 `pull_book` verifies `bf.meta.id == book_id`; `archive_remote_primary` enforces file/byte budgets; `LocalFsStore` rejects leaf and ancestor symlinks on `read`/`write`/`remove`/`list(prefix)`/`modified_ms` and `sync_all()`s temp writes. Added hostile-manifest regression test.
  - Still open: live-provider verification.
- [ ] **Bounded SFTP transfer, TOFU, and listing — hardened; live-server test open.**
  - Fixed: `SftpTofu` fails closed on non-`NotFound` read errors, creates `sftp_known_hosts` with mode `0600`, checks `writeln!`/`sync_all` errors, and serializes pin writes; `SftpStore::run` enforces a 60s `tokio::time::timeout`; `SftpStore::list` uses `LSTAT` (`symlink_metadata`) and rejects invalid prefixes without falling back to root.
  - Still open: oversized-file/cyclic-listing tests and real SFTP server verification.

## P1 — availability and responsiveness

- [x] **Load-side resource budgets & PNG/HTTP limits — hardened.** `load_history` skips empty 0-byte tiles when counting decoded bytes and raises the decoded budget to 512 MiB; `decode_tile_png` clamps `max_dim` to `MAX_DIM`, bounds `png::Decoder::new_with_limits` before `read_info()`, and checks `BitDepth::Eight` + `out.buffer_size() == want`; `MAX_HTTP_RESPONSE_BYTES` aligned to 64 MiB; WebDAV PROPFIND caps entries/requests; `DriveStore` enforces `safe_remote_path`, validates file IDs, avoids caching partial listings, and uses a collision-free multipart boundary.
- [x] **Validate untrusted geometry & eliminate DoS loops — hardened.** Bounded/finite-checked `fit_font_size`, `DabWalk::segment`, `dash_polyline`/`stamp_polyline`, `linestyles::{textured, jagged}`, `shrink_mask`, `shape_mask`/`grow_mask` overflows, `page_set_setup`, `cells_add_shape`, `cells_move_vertex`, and `page.setup.border_width`.
- [x] **Heavy FFI execution model verified.** The pinned Flutter Rust Bridge 2.13 documentation confirms normal non-`async` Rust endpoints use its Rust thread pool with asynchronous Dart bindings. No blanket async migration is required; keep the synchronous stroke hot path unchanged.
- [ ] **Reduce editor rebuild, paint scope, and native/UI bottlenecks — partial.**
  - Fixed: `export_book_bytes` streams CBZ encoding page-by-page without holding `library::CELL` across encoding and skips 28 MB overlay allocation on empty pages; `surface::REGISTRY` uses read-lock + atomic LRU ticks; `simd_x86.rs` eliminates redundant gather+load; `TileGrid::clip_inside` skips unallocated tiles; `FfiTileImages.uploadDirty` disposes `ui.Image`s on dispose/superseded gen; `CellEditPainter.shouldRepaint` compares snapshotted transform fields; `BookSyncDialog` wraps `_busy` ops in `try/finally`; `PageEditorState.dispose` disposes `_inlineEditController`, `_inlineEditFocus`, and `vp`.
  - Still open: `PageEditorState` drag rebuild scope, `Path.combine` caching, per-frame stroke sample batching & tilt decomposition, SFTP session reuse, `FontRef` caching, eager O(N) bookshelf/page startup loading, and desktop `didRequestAppExit` hook.

## P2 — hardening and robustness

- [ ] **Credential-file and URL hardening — mostly done.** Fixed `ProviderConfig` custom `Debug` redacting `pass`/`token`, stripped `userInfo` in `exportDestinationUri`, and wrapped `_ExportDialog._email` in `try/finally` for temp cleanup. Remaining minor items: `migrate_legacy_config_dir` umask window, canonicalizing `is_dangerous_root`, and IPv6 SFTP URL parsing.
- [x] **Checked FFI buffer arithmetic.** Raw RGBA stamp loading now has dimension caps, checked size calculations, and extreme-dimension regression coverage.
- [ ] **Remaining robustness & CI/release audit — partial.**
  - Fixed: replaced `.unwrap()` in `stroke_history()` with poison recovery and capped in-RAM undo depth at `MAX_HISTORY_STEPS`; merged `stroke_close` `end_batch` + `snapshot_tiles` under one lock; added `sync_all()` + OS errors in `LocalFsStore::write`; `LibraryStore::delete_book` scans `"docs"` instead of `""`; `write_zip_deflate` rejects unsafe entry names and checks Zip32 count/offset/size limits; added `perf.data*` to `.gitignore`.
  - Still open: untrack `rust/perf.data*` in git index, serialize RMW on `app_settings_write`/`providers.json`, optimize `sha256_hex` & `DriveStore::enumerate`, fix `.github/workflows/release.yml` (add `sketchist-ffi` build/stage) & pin `appimagetool` SHA-256 in `release-linux.yml`.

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

## GDRIVE-SYNC milestone (approved 2026-12-31 — see DESIGN §11)

Real background sync of books to each user's own Google Drive via OAuth.
Prereqs DONE: Google Cloud project `sketchist` (#590433128629), Drive API enabled,
scope plan `drive.file`, iOS + Desktop OAuth client IDs recorded in DESIGN §11.

1. **Confirm publishing status = Published** (Google Auth Platform → Audience).
   Testing mode ⇒ refresh tokens expire every 7 days — unacceptable for sync.
2. iOS: `ASWebAuthenticationSession` consent flow (custom-scheme redirect
   `com.googleusercontent.apps.<ios-client>:/Auth/oauth2callback`).
3. Desktop/Linux dev: PKCE loopback listener flow (desktop client).
4. Token lifecycle in Rust `providers.rs`: store access+refresh (0600,
   existing credential pattern), silent refresh, revoke-on-remove.
5. Drive REST transport behind `ProviderKind::GoogleDrive` (stub today:
   "needs an access token"): `.books/` manifest mapping, folder-id field,
   resumable uploads for rasters, delta-style listing; reuse WebDAV/SFTP
   sync-engine semantics + bounded staging.
6. UX: Add-storage → Google Drive shows real account chooser after first
   sign-in ("Connect… isaiah@…"), sign-out revokes.
7. Tests: provider contract tests against a fake Drive HTTP surface;
   token-refresh and path-sandbox cases; no network in unit tests.

Non-goals this milestone: shared/team drives, other providers' OAuth
(Dropbox et al.) beyond existing WebDAV, Google verification paperwork
(before store release), migrating clients to another publisher account.

## Explicitly deferred until design work

The unified undo journal and asynchronous FFI migration are architectural changes, not one-line patches. They remain open rather than being partially hidden behind unrelated fixes. Real stylus/device validation and golden-image/E2E coverage remain separate backlog items.
