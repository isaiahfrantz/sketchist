# Review fixes burndown

Branch: `fix/flutter-rust-review-burndown`
Review base: `4aad2e4`
Last updated: 2026-12-21

A item is complete only when its code/tests land, affected active documentation is updated, and relevant gates pass. No push is authorized by this file.

## P0 — correctness and data loss

- [ ] **Cell deletion undo preserves the complete cell document — partial.** Native session snapshots restore JSON, raster/history, ID, and order; redo/ID allocation and orphan cleanup after restart are covered by Rust tests. A real-FFI Flutter pixel-identity test and broader cross-session journal semantics remain.
- [ ] **Unified chronological undo/redo journal — partial.** Raster strokes, vector-deletion snapshots, and view rotations now share one page-aware dispatcher with attribution-safe cleanup and a delete → draw regression test. Non-deletion vector edits, page operations, coalescing, and persistence remain.
- [ ] **Remote manifest path confinement — partial.** Shared validation and provider guards landed with a path unit test. Still add hostile-manifest push/pull/delete integration tests and live-provider verification.
- [ ] **Bounded SFTP transfer and listing — partial.** Capped reads and depth/visited/entry guards landed. Add oversized-file and cyclic-listing tests; verify against a real SFTP server.

## P1 — availability and responsiveness

- [ ] **Load-side resource budgets — partial.** History input/step/tile/decoded-byte limits and disk-backed staging for both pull modes landed, with success/failure cleanup tests. Review whether the history budgets reject legitimate documents.
- [ ] **Validate persisted geometry before rendering/export — partial.** Overlay numeric clamps and renderer guards landed with parser tests. Validate all coordinates/counts at ingestion/export and add prompt-return hostile export tests.
- [x] **Heavy FFI execution model verified.** The pinned Flutter Rust Bridge 2.13 documentation confirms normal non-`async` Rust endpoints use its Rust thread pool with asynchronous Dart bindings. No blanket async migration is required; keep the synchronous stroke hot path unchanged.
- [ ] **Reduce editor rebuild and paint scope — partial.** Marching ants, raster comparisons, balloon invalidation, and large floating-paste/premultiply isolate offload are implemented with regression coverage. Remaining god-widget rebuilds and expensive painters still need work.

## P2 — hardening and robustness

- [x] **Credential-file and URL hardening.** Secret temporary files are created with restrictive permissions, URL userinfo is rejected/redacted, cleartext hostname-suffix trust was removed, and invalid loaded configs cannot build remote clients.
- [x] **Checked FFI buffer arithmetic.** Raw RGBA stamp loading now has dimension caps, checked size calculations, and extreme-dimension regression coverage.
- [ ] **Remaining robustness audit.** Review lock poisoning, serialization failure handling, archive offsets, and other panic/data-loss edges identified in the review.

## Documentation and verification

- [x] Preserve the pre-cleanup design/handover material in `legacy_ts_design.md` for archival reference.
- [x] Rewrite active `DESIGN.md` and `HANDOVER.md` around Flutter + Rust only; remove superseded early-stack material from active review documents.
- [x] Keep this burndown and `FIXES_HANDOVER.md` current for the landed phase.
- [x] Run and record `just test`, `just lint`, `just container-test`, and the release FFI benchmark for this phase.
- [ ] Obtain another agent's independent review using `FIXES_HANDOVER.md`; self-review is not completion.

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

## Explicitly deferred until design work

The unified undo journal and asynchronous FFI migration are architectural changes, not one-line patches. They remain open rather than being partially hidden behind unrelated fixes. Real stylus/device validation and golden-image/E2E coverage remain separate backlog items.
