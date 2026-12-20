# Sketchist — Security & Performance Review

*Reviewed 2026-12-19 against `main`. Read-only audit; no files were modified during the review. Headline findings were spot-verified by reading the cited code directly (marked ✅).*

## Gates as of this review

- `cargo clippy --workspace --all-targets -- -D warnings` — clean
- `cargo test --workspace` — 258 tests pass (1 ignored)
- Dependencies current, no known-vulnerable pins: rustls 0.23.48 · reqwest 0.12.28 · russh 0.66.1 · png 0.17.16 · flate2 1.1.11 (`cargo update --dry-run` had nothing to apply)
- No secrets in git history
- `Process.start` sites are shell-free with scheme allow-lists (`flutter/lib/export.dart:226-258`)

The codebase has clearly been through prior security rounds (`SEC-*` markers throughout): the **local-filesystem trust boundary is genuinely solid** — `safe_rel` + symlink-skipping walk (`rust/sketchist-storage/src/lib.rs:130-181`), PNG bomb caps with IHDR validated before inflate (`rust/sketchist-format/src/lib.rs:82-106`), real SFTP host-key pinning with abort-on-mismatch, TLS redirects refused, credentials excluded from sync and stored 0600 in the config dir. The findings below are what slipped through.

---

## 🔴 High — fix first

### H1 — OOB panic / silent corruption via tile keys in `history.json` ✅

- **Where:** `rust/sketchist-core/src/raster/mod.rs:710-728` (`restore_tiles`), with unchecked `tile_index`/`idx` at `:138-145`; keys accepted unvalidated from disk in `rust/sketchist-storage/src/lib.rs:789-806` (`history::decode_tiles`).
- **Issue:** A malicious `docs/<book>--<page>/history.json` can carry arbitrary `"tx,ty"` tile keys (only the base64 PNG payload size is checked). On Undo/Redo, `restore_tiles` parses the key and indexes `flat[ty*cols+tx]` without bounds checks:
  - key `"999,0"` on a small grid → **index-out-of-bounds panic inside a synchronous `#[frb]` fn → app crash**;
  - keys near `usize::MAX` make `ty*cols+tx` wrap silently in release → aliases a valid tile → silent corruption.
  The sibling loader `PagePersistence::load` (`storage/lib.rs:630-648`) already applies exactly the right pattern (`parse_tile_index` + bounds-checked `set_tile`) — history restore just skips it.
- **Repro shape:** `{undo:[{before:[{key:"999,0",png:"<b64 256×256 RGBA png>"}],after:[]}],redo:[],tile_size:256,version:1}` as a page's `history.json`, open the page, press Undo.
- **Fix:** Bounds-check in `restore_tiles` (skip keys failing `parse_tile_index` or with `tx >= cols || ty >= rows`); use `checked_mul`/`checked_add` in `idx()`; mirror key validation in `history::decode_tiles`.

### H2 — Every FFI call blocks the UI isolate; no offload path exists

- **Where:** All `#[frb]` functions in `rust/sketchist-ffi/src/*.rs` are non-`async` `pub fn`; FRB 2.13 `handler.executeNormal` → `pdeCallFfi` runs them **inline on the UI isolate** (`flutter/lib/bridge/frb_generated.dart:4654-4680`). Zero uses of `compute()`/`Isolate` anywhere in `flutter/lib`. The returned `Future` only defers the continuation.
- **Impact:** Any call heavier than a few ms is a visible freeze: network sync, whole-book export, bookshelf tile uploads. App spinners are cosmetically dead (no frame can be scheduled before the blocking call returns). Worst callers:
  - `flutter/lib/book_sync_ui.dart:98,111` — dialog-open `listBookSync()` does SFTP/WebDAV round-trips + SHA-256 manifest reads inline (multi-second hard freeze per open);
  - `flutter/lib/book_sync_ui.dart:180-402` — whole-book push/pull/offload/delete loops, each iteration a multi-MB transfer with no yield;
  - `flutter/lib/export.dart:89-104` + `home.dart:9632-9707` — whole-book CBZ/PDF encoded synchronously, then the artifact copied into a Dart `Uint8List` + a second copy to temp (hundreds-of-MB spikes);
  - `home.dart:250-312` (bookshelf `_load`) — per book, `surfaceTiles()` uploads every allocated tile (up to ~16 MB raw across FFI) then decodes in Dart;
  - `home.dart:2606-2622` + `2678-2775` (`_boot`/`_styledBordersFor`) — a 40-page/6-cell book ≈ 240+ sequential blocking round-trips at open.
- **Fix:** Mark heavy Rust endpoints `async fn` (FRB runs those off-thread) or wrap pure-data ones in `Isolate.run`. This is the single highest-leverage change — it kills most of the jank list at once. Interim: `await SchedulerBinding.instance.endOfFrame` after busy-`setState` so indicators paint.

---

## 🟠 Medium

### Security — remote axis (hostile/compromised sync server)

**M1 — Unbounded SFTP reads (OOM DoS).**
`SftpStore::read` does `read_to_end` with no cap (`rust/sketchist-storage/src/providers.rs:1750`) while the HTTP path streams through the 32 MiB `Capped` writer (`providers.rs:36-38,119-139`). Worse, the `MAX_PULL_*` caps are enforced **post-read** (own comment, `book_sync.rs:26-31`) and don't guard the `sync_two_way` pull loop (`providers.rs:2005-2019`) or `archive_remote_primary` (`book_sync.rs:599-608`) at all. One huge listed file OOMs the app during a plain pull.
**Fix:** `stat` before reading and refuse above `MAX_PULL_FILE_BYTES`, and/or chunked capped read; use the manifest's declared `size` as a pre-read budget.

**M2 — No dot-segment rejection on remote-supplied names.**
Percent-decoded PROPFIND hrefs (`providers.rs:889-890`, `href_decode` at `:468-486`) and manifest `f.path` entries containing `../` flow straight into follow-up remote requests: `WebDavStore::url()` splices raw (`:649-656`), and `SftpStore::full_path` likewise with only `/`-trimming (`:1658-1666`); `book_sync.rs` interpolates manifest paths into remote GET/PUT/DELETE at `:601-606, :771, :880, :1036, :1208`. On multi-user DAV hosts a hostile listing can make the client read/delete beyond its `.books/` prefix (server ACLs bound the damage, but sync scope silently escalates; `archive_remote_primary` can exfiltrate any readable file). Local writes are safe (`safe_rel`).
**Fix:** One `remote_safe(rel)` helper mirroring `safe_rel` (only `Component::Normal`), applied at `list_scoped`/`list_dir` outputs, `RemoteStore::read/write/remove`, and every manifest-path interpolation (reject the entry rather than send it).

**M3 — Unbounded recursion / symlink loops in SFTP `list`.**
`providers.rs:1791-1831`: stack walk with no depth ceiling, no visited set, no entry cap; `is_dir` via `metadata()` **follows symlinks**, so a server-side symlink to an ancestor recurses forever. The WebDAV walker has exactly the missing guard (`providers.rs:861-865`).
**Fix:** Port the WebDAV depth-cap + visited-set protections.

**M4 — Export hang / algorithmic DoS from hostile balloon & cell JSON.**
- `rust/sketchist-ffi/src/export.rs:165-197` reads overlay coords, tail anchors and `borderWidth` with no finiteness/range clamping; `stamp_disc` loops `(2·ri+1)²` times and `stroke_closed` walks half-pixel steps (`rust/sketchist-core/src/lettering/render.rs:274-313`) → `"borderWidth": 1e9` = permanent freeze on any export of that page (no panic, no timeout).
- Same class in the border compositor (`sketchist-export/src/lib.rs:505` `steps` fed by `cells.rs:344-368`, which accepts any f64 incl. 1e300).
- Quadratic blowups with unbounded counts: `recompute_page_cells` is O(cells²) polygon ops (`sketchist-ffi/src/cells.rs:475-549`); `subdivide_self`/`trace_largest_cw_loop` are quadratic in vertex count (`sketchist-core/src/cells/geometry.rs:545-655`); `cells_clip_page` rasterizes every shape into a full 1600×2200 buffer (`cells.rs:310-313`).
**Fix:** Clamp at parse time (require `is_finite()`, reject/clamp coordinates to page magnitude, `borderWidth` 0..=24 as the cell path already does); cap cells-per-page (~512) and points-per-shape (~4096).

**M5 — History load amplification.**
`MAX_HISTORY_STEPS = 40` is enforced only on save; on load, step lists and per-step tile lists are arbitrary length and every entry is eagerly decoded into a 256 KB tile buffer (~1000-3000× inflation) — a few-MB `history.json` commits multiple GB at page open. No file-size cap on `read_json`/`LocalFsStore::read` either (`storage/lib.rs:76-79,195-198,858-893`).
**Fix:** Enforce caps on load; decode lazily (only step 0's `before` is needed immediately).

**M6 — Cleartext Basic credentials trusted by hostname suffix.**
`http://` + Basic auth is allowed for any host ending `.local`/`.lan`/`.home` (`providers.rs:237-327`) — DNS names prove nothing about reachability; with search domains or public `*.home` zones, creds go cleartext over the internet.
**Fix:** Trust literal private-IP parses (loopback/RFC1918/link-local) + `localhost`; for suffix hosts resolve-and-verify, or show an explicit confirm warning.

### Performance — rebuild scope & Dart-side CPU

**P1 — God-widget rebuild storms (`PageEditor`, home.dart).**
`home.dart:761` `PageEditorState`, ~90 `setState` sites; toolbar + workspace + page-list sidebar rebuild together on *any* state change. Hot drivers:
- marching-ants `Timer.periodic(180ms)` → full-editor rebuild 5.5×/s for as long as a selection exists, re-running `maskEdgeOffsets(_selMask!)` (pure-Dart unpack of up to ~30k edge points) inside build (`home.dart:1385-1394, 5930`; `selection.dart:120-129`) plus a fresh `AntsPainter` per tick;
- per-pointer-move `setState` at stylus rate (120–240 Hz) during drags — freehand `home.dart:5369`, sel-box `:5387`, vertex `:5392`, text resize/move `:5401/:5417`, balloon resize/move `:5450/:5462`;
- full-tree `setState` + binary-search `TextPainter` layouts per keystroke (`home.dart:3537-3551`, `text_fields.dart:344-368`).
**Fix:** ants phase → `ValueNotifier` passed as `repaint:`; memoize the unpacked edge list keyed on mask identity; extract canvas overlays + sidebar into subtrees fed by smaller listenables; debounce the fit check to end-of-frame.

**P2 — `shouldRepaint => true` on expensive painters.**
`balloons.dart:497-502` (`... || true`, incl. up to 10 `Path.combine` unions per thought balloon recomputed every paint, `:440-455`); `raster_pane.dart:76-77` (forces full tile draw loop on any ancestor rebuild despite the repaint notifier at `:24-48`); `editor_widgets.dart:1665-1666` paste painter with `FilterQuality.medium` (`:1588-1593`). Plus `_CellOverlayPainter` rebuilds all cell paths + O(cells²) Skia booleans every pan/zoom/hover frame (`home.dart:7326-7368`).
**Fix:** Real comparisons; version-stamp + memoize cloud/path geometry on data identity.

**P3 — Pure-Dart pixel loops on the UI isolate (paste path).**
`resampleFloatingPaste`: inverse-map resample clamped to 8192×8192 → up to ~268 MB alloc + ~67M-iteration loop on every paste commit (`editor_widgets.dart:1672-1730`, caller `home.dart:1571`). `decodeClipImage`: O(w·h) straight→premultiplied loop + full copy per copy/paste (`editor_widgets.dart:1471-1478`).
**Fix:** Move both into Rust (`sel_paste`/`sel_extract` return premultiplied) or `Isolate.run`.

**P4 — Per-frame allocations / smaller rebuild waste.**
`selection.dart:159-170` reallocates both `Float32List` buffers per ants tick (~480 KB/frame churn); `preview_layer.dart:58,163` `List.unmodifiable` copy per paint; `AdaptiveBookTitle` up to ~11 `TextPainter.layout()` per build (`editor_widgets.dart:400-426`); `stamps.dart:572` full-dialog `setState` per stroke-down; `_magicSelect` up to 5×12 sequential FFI pixel probes on one tap (`home.dart:1290-1321` — do the snap-ring search in Rust); RegExp compiled per paint (`balloons.dart:314-318`); `_updateTopHover` O(n²) `.where()` scans per hover-move (`home.dart:3218-3258`).

---

## 🟡 Low (opportunistic)

**Security**
- **Credential-file TOCTOU:** temp written with default umask, chmod 0600 *after* the secret bytes land (`rust/sketchist-ffi/src/providers.rs:46-54`); use `OpenOptions::new().create_new(true).mode(0o600)`. Same nit `library.rs:93-96`. Credentials remain plaintext JSON — a deliberate design choice (SEC-R3-01); worth logging against keyring in DESIGN §11. *(Note: the sub-audit claim they sit world-readable "in the library folder" is wrong — legacy in-root `settings/providers.json` is migrated out to the config dir 0600 and deleted, verified at `ffi/providers.rs:22-70`.)*
- **Userinfo-bearing URLs leak creds:** nothing rejects `https://user:pass@host/...` in `ProviderConfig.url`; the whole URL then reaches debug logs (`SKETCHIST_DEBUG_REMOTE=1`, `providers.rs:96,111-158`), UI trace lines (`:745-751`), user-facing errors (`:1049-1050,1139-1145`), and the Dart DTO (`ffi/providers.rs:283`). Strip/reject userinfo in `validate()` or redact everywhere.
- **SFTP TOFU spelling hole:** pins keyed on the exact `host:port` string (`providers.rs:1524-1541,1690-1692`) — recasing the host or adding `:22` yields `AcceptNew` and silently weakens MITM detection; first-contact pinning has no UI confirmation of the fingerprint. Normalize host/port; warn on second pin for an already-pinned host; surface the SHA-256 in the Storage UI.
- **Loaded configs never re-validated:** `validate()` runs only on save (`ffi/providers.rs:72-98,281`) — a legacy/edited `providers.json` can keep syncing Basic creds to `http://public-host`. Re-validate before `build_remote`.
- **No percent-encoding of WebDAV path segments** (`providers.rs:649-667`): names with `?`, `#`, `%` change targets (round-trip asymmetry with `href_decode`). Encode per component.
- **FFI entry-validation gaps:**
  - `stamps_load_rgba_surface` length check wraps (`(w as usize)*(h as usize)*4`, no max-dim gate, `sketchist-ffi/src/stamps.rs:231`) ✅ — w=h=2³¹ admits an empty buffer that later blits OOB. Use `checked_mul` + reject dims > max stamp size; same pattern in `blend_overlay` (`render.rs:125`).
  - `stroke_push` sample coords accepted without finiteness/magnitude checks (`sketchist-ffi/src/stroke.rs:171-256`) → two far-apart samples emit ~10¹¹ dabs (`core/raster/stroke.rs:52-72`). Drop/clamp non-finite, cap per-push dab count.
  - `fit_font_size` decrements by 1.0 from a file-derived `fontSize` (`core/lettering/geometry.rs:230-243`) — clamp input ≤ ~2000 at the FFI.
- **Lock-poison `.unwrap()`s** at `sketchist-ffi/src/stroke.rs:678,725,743,759` — the codebase elsewhere deliberately survives poisoning (`unwrap_or_else(|e| e.into_inner())`, e.g. `surface.rs:36-42`); these turn any earlier panic (H1!) into a guaranteed second crash.
- **`serde_json::to_vec(...).unwrap_or_default()`** writes an *empty* book.json on serialize failure (`storage/lib.rs:364`) — data-loss edge case.
- **Zip writer offsets** `out.len() as u32` truncate past 4 GiB archives (`sketchist-export/src/zip.rs:86,124`) — corrupt output past ~4 GiB CBZ (not memory-unsafe). Writer-only, so no Zip Slip today; if a bundle reader with user file names is ever added, name validation must come with it.

**Performance / lifecycle**
- `_inlineEditController` / `_inlineEditFocus` never disposed (`home.dart:868-869`; dispose at `:2881-2918` has neither) and the `_onInlineTypeChanged` listener (`:3526`) is never removed.
- `PictureRecorder`s not disposed after `endRecording()` (`font_prewarm.dart:65-67`, `editor_widgets.dart:1288`).
- `_removePage` leaves stale `_cellsByPage`/`_bordersByPage` entries (`home.dart:790-809,2953-2957`); `_objUndo/_objRedo` snapshots unbounded (`:1011`).
- Stamp dialog retains every stamp's full PNG bytes and refetches library-wide after each save/delete (`stamps.dart:62-69,237,447,473`); `_tiles.dispose()` can race queued `_feedQ` uploads (`stamps.dart:341-345`).
- Non-lazy `ListView(children:)` in bounded dialogs (`book_sync_ui.dart:1066-1088`, `stamps.dart` page lists); `createTempSync` on UI isolate (`export.dart:268`); `_trace.join('\n')` rebuilt per dialog rebuild (`book_sync_ui.dart:685-686`).
- Per-op fresh current-thread tokio runtime + SFTP session (`providers.rs:1681`) — acceptable today; connection cost compounds once H2 offloading lands. Consider a shared runtime/session reuse.

---

## Checked and found solid (no findings)

- **PNG/tile decode bounds** (`sketchist-format`): 16 MB input cap *before* parsing, IHDR dimension gate before allocation, `checked_mul` area math, strict RGBA-only, exact-size buffer; tests cover the patched-IHDR 100000×100000 bomb.
- **Path handling:** `safe_rel` rejects empty/NUL/absolute/backslash/`..`/temp names; symlink-skipping recursive `list`; atomic temp+rename writes; all sync-down writes funnel through it (regression-tested `lib.rs:1167-1190`); `valid_id` gates book/doc/stamp/template ids; `bundle_to_local_path` prefix-checks manifest paths.
- **Host-key verification is real:** `SftpTofu::check_server_key` (`providers.rs:1552-1602`) always runs, pins SHA-256 on first contact, aborts on mismatch and refuses to connect if the pin file is unwritable; 0600 pin file; unit tests for verdict logic. No accept-any bypass exists.
- **TLS:** rustls + webpki roots, no `danger_accept_invalid_certs/hostnames` anywhere; timeouts set; `redirect::Policy::none()` — no cross-scheme Auth leak on redirect.
- **Drive query injection:** folder-id charset gate, percent-encoded query values, 100-page pagination cap.
- **Credential exclusion from sync** (`is_sync_excluded`, `providers.rs:1894-1904`); FFI DTOs carry no secrets (pass/token flow one-way UI→Rust, blank-preserved server-side); Dart password fields use `obscureText` and are never prefilled.
- **Font pipeline:** only 15 vendored `include_bytes!` fonts reach ttf-parser/ab_glyph; parse failures fall back gracefully; no user-supplied TTF; bounded glyph iteration. `fc-list` uses fixed argv, no shell.
- **TileGrid core:** pixel writes gated by `in_page`; bounds-checked + size-checked `set_tile`; AVX2 SIMD path guarded by `o + 32 > t.len()` with a masked merge and a bit-exact-vs-scalar equivalence test (`raster/mod.rs:780-857`, `simd_x86.rs`).
- **Selection FFI:** mask/clip DTOs validated (≤8192, `checked_mul` area, exact `data.len()`); `grow_mask` rejects non-finite radii, caps pad. Tool config clamped with finiteness checks (SEC-NEW-02.1).
- **serde_json recursion:** protected by serde_json's built-in 128-level nesting limit.
- **Export internals:** page sizes are constants; PDF scale finite-checked; webtoon canvas capped; `repeat.rs` clamps repeats/sides; `stamp_image_dab` mask indices clamped.
- **Dart tile pipeline** (`raster.dart`): integer tile keys, no stray pixel copies on the Dart heap, generation-stamped decode races, retired `ui.Image`s disposed post-frame — genuinely solid. `CanvasViewport` repaint-notifier design; no FFI calls inside any `build()`/`paint()`; lazy lists where it counts; timers/controllers disposed (except L-list items); no webview/JS-eval/telemetry anywhere; startup work is minimal pre-`runApp`.

---

## Suggested order of attack

1. **H1** — bounds check in `restore_tiles` + `checked_mul` in `idx()` (+ regression test with a hostile `history.json`). One-line-class fix for a hard crash.
2. **H2** — `async fn` migration for the heavy FRB surfaces (`providers`, `export`, `library.list/pages/cells`, `surfaceTiles`). Kills most of P-list jank in one architectural move; pair with M1/M3 caps so off-thread sync can't OOM either.
3. **Remote-axis batch** — M2 `remote_safe()` helper, M1 pre-read size checks, M6 address-based LAN trust.
4. **Input-clamp batch** — M4 export/cells clamps, M5 load-side caps, plus the Low FFI validation gaps (`checked_mul` in stamps/blend_overlay, stroke sample clamps, lock-poison `into_inner`, credential-file `create_new(0o600)`).
5. **PageEditor rebuild-scope surgery** — P1/P2/P3 (ants notifier, subtree extraction, painter memoization, paste loops into Rust).

Per project rules, each batch ships with tests, and anything touching behavior/format/scope updates DESIGN.md (decision-log entries warranted for: `async` FFI migration, remote-name validation policy, LAN-trust tightening, keyring-vs-plaintext decision if revisited).
