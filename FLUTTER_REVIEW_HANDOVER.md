# Flutter + Rust Review & Remediation Handover (Round 3)

**Audited commit:** `d0b0b35` on branch `flutter` (`9dc1d42..d0b0b35`, 20 commits across 60 files)  
**Audit date:** 2026-12-10 (date typo "2026-04-19" corrected 2026-12-12 — `d0b0b35` is dated 2026-12-10)  
**Focus areas:** Performance · Security · Correctness & Data Integrity · UI/UX & Feature Parity

> **Status (2026-12-12):** all three remediation phases landed 2026-12-10 (Phase N
> security/cloud hardening, Phase O canvas/persistence/input, Phase P export +
> first-run UX — see HANDOVER.md *Last updated* + DESIGN.md §11). The Phase P
> checkboxes below are checked to match; the round-3 gate numbers in §1.1 are the
> point-in-time audit state, not current (current gates: HANDOVER.md). Remaining
> follow-ups live in HANDOVER.md *Remaining*.

---

## 1. Executive Summary & Verification Gate Results

### 1.1 Verification Gates (Verified Live on `d0b0b35`)
- `cargo test --workspace` (debug): **PASS** (`172` passed: `109` `gpen-core` + `5` `gpen-export` + `30` `gpen-ffi` + `4` `gpen-format` + `24` `gpen-storage`; `1` ignored benchmark).
- `cargo test --release --workspace`: **PASS** (`172` passed, including `stroke_frame_budget_under_8ms` under parallel release execution).
- `cargo test --release -p gpen-ffi -- --ignored stroke_frame_budget_8ms_benchmark --nocapture`: **PASS** (`median 6.38 ms/frame`, under the `8.0 ms` budget).
- `cargo clippy --workspace --all-targets -- -D warnings`: **PASS** (`0` Clippy diagnostics; note 1 Cargo manifest warning: unused `[dependencies]` entry `gpen-format` in `rust/gpen-export/Cargo.toml:9` — move to `[dev-dependencies]`).
- `flutter analyze`: **PASS** (`No issues found!`).
- `flutter test`: **PASS** (`45` tests passed, including the non-mocked `flutter/test/real_ffi_test.dart` round-trip against `libgpen_ffi.so`).

### 1.2 Round-2 Scorecard (What Phases I–M + M7a–M7c Fixed Well)
All Round-2 security, performance, and correctness items from `9dc1d42` were addressed cleanly:
- **Storage & PNG hardening:** `LocalFsStore` now enforces `safe_rel`, skips symlinks, writes unique `.gpen-tmp-<pid>-<seq>` temp files, and walks only the `prefix` subtree in `list()`. `gpen-format` caps raw PNG bytes at `16 MB` before inflate, and `parse_tile_index` rejects non-numeric keys.
- **Raster/FFI performance:** Replaced global surface `Mutex` with `RwLock<HashMap<u32, Arc<Mutex<TileGrid>>>>`, added row-span blending (`TileGrid::blend_row`), `take_dirty_coords` + single-alloc `tile_bytes_premultiplied`, in-place `PagePersistence::mark_dirty` refresh, and `DirtyTile`/`SelEditDto` returns on `sel_*` endpoints.
- **Flutter rendering & testing:** `FfiTileImages` now keys by integer `(ty << 16) | tx`, decodes concurrently via `Future.wait` with a generation counter, defers `ui.Image.dispose()` via `addPostFrameCallback`, wires `CustomPainter(repaint:)` on `AntsPainter`, batches marching ants via `drawRawPoints`, carries dash phase around closed polygons, and exercises real `libgpen_ffi.so` in `real_ffi_test.dart`.
- **New M7a–M7c product slices landed:** `HomeGate` (`WelcomeScreen` → `BookshelfScreen` → `EditorShell`/`PageEditor`), `gpen-storage::providers` (WebDAV / Google Drive / iCloud probe + `sync_two_way`), and `gpen-export` (PNG / SVG / PDF + `share_plus`).

### 1.3 Round-3 High-Priority Blockers
Despite all unit/widget tests passing, the new M7a–M7c application, cloud-provider, and export slices contain **critical functional, security, performance, and UI/UX blockers** that break real interactive usage:
1. **`SEC-R3-01` (Critical Security):** Cloud credentials (`pass`, OAuth `token`) are stored in plaintext inside the library root (`settings/providers.json`) and **uploaded to remote WebDAV/Google Drive servers** by `providers_sync` (`sync_two_way(s, remote, "")`).
2. **`BUG-R3-01` & `UX-R3-01` (Critical Broken Drawing UX):** Reopening any saved page renders **100% blank** because `_openPage` creates an empty `FfiTileImages` without uploading the tiles `doc_page_open` loaded into Rust. Furthermore, `PageEditor` paints no `#F4F1EA` paper sheet behind the dark `#121316` scaffold (rendering black `#101014` ink nearly invisible), and neither `RasterPainter` nor `_CellOverlayPainter` listens to `Viewport` (`vp`), so **touch pan, pinch-zoom, and two-finger rotate never repaint the canvas**.
3. **`BUG-R3-02` (Critical Broken WebDAV):** `basic_auth()` omits the `"Basic "` scheme prefix (`Authorization: <base64>` → HTTP `401` on every WebDAV server), and `<d:href>` parsing fails on real server path-only hrefs (`/dav/book.json`) and `<D:href>`/`<DAV:href>` namespace prefixes.
4. **`BUG-R3-03` & `BUG-R3-04` (Critical Data Loss & Broken Stylus Input):** `surface_open` LRU eviction checks `has_dirty()` instead of `save_pending` (silently evicting unsaved strokes), while `PageEditor._feedSample` ignores `PointerEvent` fields and hardcodes `pressure: 1.0` and `PointerKindDto.pen` for every device, drops initial pointer-down taps and fast move samples while `begin()` is in flight, and lacks `onPointerCancel`.

---

## 2. Security Findings (`SEC-R3-*`)

### `SEC-R3-01` — CRITICAL: Plaintext Cloud Passwords & OAuth Tokens Stored Inside Synced Library Root and Exfiltrated to Remote Cloud Servers
- **Where:**
  - `rust/gpen-ffi/src/providers.rs:21, 86-100` (`PROVIDERS_KEY = "settings/providers.json"`, `save_file`)
  - `rust/gpen-ffi/src/providers.rs:172-186` (`providers_sync`)
  - `rust/gpen-storage/src/providers.rs:64-110, 580-613` (`ProviderConfig`, `sync_two_way`)
- **Problem:**
  1. `ProviderConfig` serializes WebDAV Basic-Auth passwords (`pass`) and Google Drive OAuth bearer tokens (`token`) in plaintext JSON to `<storage_root>/settings/providers.json` with default umask (`0644` world-readable on Linux/macOS).
  2. `providers_sync(None)` runs `sync_two_way(s, remote, "")` over the **entire** `LocalFsStore` (`prefix = ""`). Because `s.list("")` enumerates `settings/providers.json`, syncing to WebDAV or Google Drive **uploads `settings/providers.json`—containing all configured WebDAV passwords and Google Drive tokens in plaintext—to the remote server** (and pulls remote `settings/providers.json` onto other synced machines, directly violating `DESIGN.md` §6.20 *"secrets stay local"*).
- **Fix:**
  1. **Never store credentials inside `<storage_root>`.** Store non-secret provider metadata in `<config_dir>/providers.json` (adjacent to `config.json`, outside the synced library root) with `0600` file mode on Unix (`std::os::unix::fs::OpenOptionsExt::mode(0o600)`), and ideally store `pass` / `token` in OS secure storage (`flutter_secure_storage` / platform keychain) passed into Rust at session init or sync time.
  2. Add an explicit denylist in `sync_two_way` (e.g. `settings/providers.json`, `.gpen-tmp-*`, any secret/credential keys) as defense-in-depth so credential files can never be pushed or pulled even if present on disk from an earlier run.

---

### `SEC-R3-02` — HIGH: Missing `valid_id` Enforcement Across Book/Page/Cell/Export Paths + Path Traversal & Temp-Dir Leak in `writeTempExport`
- **Where:**
  - `rust/gpen-storage/src/lib.rs:151-155, 290-335, 424-568` (`valid_id` only called in `PagePersistence::load` at line 571)
  - `rust/gpen-ffi/src/library.rs:219-349` (`library_pages`, `library_add_page`, `library_delete_page`, `library_cells`, `library_add_cell`, `library_delete_cell`, `doc_page_open`, `doc_page_save`)
  - `rust/gpen-ffi/src/export.rs:42-84` (`export_page`, `export_save`)
  - `flutter/lib/export.dart:80-86` (`writeTempExport`)
- **Problem:**
  1. `valid_id` was added in Round 2 (`gpen-storage/src/lib.rs:151`), **but is only called in `PagePersistence::load`**. `LibraryStore::load_book` / `save_book` / `delete_book`, `TemplateStore`, `CellTemplateStore`, `StampStore`, `PagePersistence::save_now`, `library_*`, and `export_*` never call `valid_id` on `book_id`, `page_id`, `cell_id`, `template_id`, or `stamp_id`. An ID containing `--` corrupts the `page_doc_id` / `cell_doc_id` namespace separator, and an ID containing `/` or `..` (e.g., from a malicious or corrupted synced `book.json`) alters storage keys.
  2. Worse, `export_page` (`rust/gpen-ffi/src/export.rs:81`) constructs `filename: format!("{book_id}-{page_id}.{}", format.ext())` from unvalidated inputs, and Dart's `writeTempExport` (`flutter/lib/export.dart:83`) executes:
     ```dart
     final file = File('${dir.path}/${f.filename}');
     await file.writeAsBytes(f.bytes, flush: true);
     ```
     If `book_id` or `page_id` contains `../` (for example, from a synced remote `index.json`/`book.json`), `File('${dir.path}/${f.filename}')` traverses out of `/tmp/gpen-export*` and **overwrites arbitrary user files** outside `LocalFsStore`!
  3. `writeTempExport` creates a fresh `Directory.systemTemp.createTemp('gpen-export')` on every local save or share and **never cleans up** old temp directories.
- **Fix:**
  1. Make `pub fn valid_id(id: &str) -> Result<(), StoreError>` public in `gpen-storage` and enforce it at entry in every `LibraryStore`, `TemplateStore`, `CellTemplateStore`, `StampStore`, `PagePersistence`, `library_*`, and `export_*` function.
  2. In `writeTempExport` (`flutter/lib/export.dart:81`), strip directory components (`final safeName = f.filename.split(RegExp(r'[/\\]')).last;`) and reject empty / `.` / `..` filenames before writing, and clean up temporary share files after `Share.shareXFiles` completes.

---

### `SEC-R3-03` — HIGH: Google Drive Query Injection (`SEC-05` Regression), Missing HTTP Timeouts / Unbounded Response Bodies, Cleartext WebDAV Basic Auth, & Arbitrary Storage Root Paths
- **Where:**
  - `rust/gpen-storage/src/providers.rs:36-58` (`LiveTransport::send`)
  - `rust/gpen-storage/src/providers.rs:112-135` (`ProviderConfig::validate`)
  - `rust/gpen-storage/src/providers.rs:347-351` (`DriveStore::enumerate`)
  - `rust/gpen-ffi/src/library.rs:90-97, 154-170` (`save_config`, `library_configure_storage`)
- **Problem:**
  1. **Google Drive query injection (`SEC-05` regression):** `DriveStore::enumerate` (`providers.rs:348`) formats `format!("'{}' in parents and trashed = false", self.folder)` without escaping `\` or `'` or validating `self.folder` against Drive folder ID syntax (`^[A-Za-z0-9_-]+$`), allowing query filter injection.
  2. **Infinite HTTP hang & OOM DoS:** `LiveTransport::send` builds `reqwest::blocking::Client::builder().build()` with **zero `connect_timeout` or `timeout`**, and calls `resp.bytes()` with **no size cap**. A hung WebDAV/Drive endpoint freezes the FFI worker thread (and the global `with_local_store` mutex!) indefinitely, and an oversized HTTP response causes an OOM crash.
  3. **Cleartext Basic Auth & unrestricted URL schemes:** `ProviderConfig::validate` only checks `!self.url.trim().is_empty()` for WebDAV (`providers.rs:116`). Accepting `http://` transmits the user's Basic Auth password in cleartext; accepting arbitrary URLs without scheme checking (`https://`, or explicit opt-in `http://localhost` / `http://127.0.0.1` for local dev) exposes SSRF/credential leak risks.
  4. **Unrestricted `library_configure_storage` & non-atomic `config.json`:** `library_configure_storage` (`library.rs:154`) accepts any filesystem path (e.g. `/`, `/etc`, `~/.ssh`) and `save_config` (`library.rs:95`) uses `fs::write` directly instead of atomic temp-file + rename.
- **Fix:**
  1. Validate Google Drive `folder` as empty (meaning Drive root / app folder) or strict `^[A-Za-z0-9_-]{1,128}$` (and escape `\` / `'` whenever building Drive `q` strings).
  2. Configure `connect_timeout(Duration::from_secs(10))` and `timeout(Duration::from_secs(60))` on `reqwest::blocking::Client`, and read response bodies via `.take(MAX_HTTP_RESPONSE_BYTES + 1)` (e.g. `32 MB`).
  3. Require `https://` for remote WebDAV URLs (allowing `http://` only for loopback `localhost` / `127.0.0.1` / `[::1]` or an explicit `allow_insecure_http` toggle with a UI warning).
  4. Canonicalize and reject dangerous system roots in `library_configure_storage`, and write `config.json` atomically via temp-file + `fs::rename`.

---

## 3. Correctness & Data-Loss Bugs (`BUG-R3-*`)

### `BUG-R3-01` — CRITICAL: Reopened / Switched Pages Render Completely Blank (Loaded Disk Tiles Are Never Uploaded to Flutter)
- **Where:**
  - `rust/gpen-ffi/src/library.rs:327-340` (`doc_page_open`)
  - `rust/gpen-storage/src/lib.rs:568-600` (`PagePersistence::load`)
  - `flutter/lib/home.dart:433-452` (`_PageEditorState._openPage`)
- **Problem:**
  1. When opening or switching to a page, `_openPage` calls `widget.library.pageOpen(bookId: ..., pageId: ...)`, which calls `PagePersistence::load(grid, store, &doc)` in Rust. `PagePersistence::load` decodes saved tile PNGs into Rust's `TileGrid` and clears `grid.take_dirty()` (`gpen-storage/src/lib.rs:598`).
  2. Next, `_openPage` (`home.dart:437`) creates a **fresh, empty `final tiles = FfiTileImages();`** and mounts `RasterPane(tiles: _tiles, ...)` — **without ever fetching the populated tiles from Rust into `tiles`!**
  3. **User impact:** Draw on Page 1 → add/switch to Page 2 → switch back to Page 1 (or exit to Bookshelf and reopen the book). **Page 1 appears 100% blank!** The pixels exist inside Rust's `TileGrid`, so drawing a new stroke over an invisible old stroke suddenly makes that 256×256 tile pop back into view while the rest of the page stays invisible.
- **Fix:**
  1. Add an FFI endpoint `surface_tiles(surface: u32) -> Vec<DirtyTile>` (returning `DirtyTile { tx, ty, rgba: grid.tile_bytes_premultiplied(tx, ty) }` for all allocated `grid.tile_coords()`) or have `doc_page_open` return `(u32, Vec<DirtyTile>)`.
  2. In `_PageEditorState._openPage`, immediately `await tiles.uploadDirty(initialTiles)` before (or right after) mounting `tiles` so saved artwork appears on open.
  3. Add an end-to-end test: draw stroke → `pageSave` → close surface → `pageOpen` into a new `FfiTileImages` → verify `tiles.imageAt(tx, ty) != null`.

---

### `BUG-R3-02` — CRITICAL: WebDAV Fails Against Every Real Server (`Authorization` Missing `"Basic "` Prefix + Broken `<d:href>` Parsing)
- **Where:**
  - `rust/gpen-storage/src/providers.rs:142-170, 209-216` (`basic_auth`, `WebDavStore::auth_headers`)
  - `rust/gpen-storage/src/providers.rs:265-309` (`WebDavStore::propfind_recursive`)
- **Problem:**
  1. **Missing `"Basic "` auth scheme:** `basic_auth("alice", "secret")` returns `"YWxpY2U6c2VjcmV0"`, and `auth_headers` (`providers.rs:213`) sets:
     ```rust
     ("Authorization".into(), self.auth.clone())
     ```
     sending `Authorization: YWxpY2U6c2VjcmV0` instead of RFC 7617 `Authorization: Basic YWxpY2U6c2VjcmV0`. **Every real WebDAV server (Nextcloud, ownCloud, Apache `mod_dav`, Nginx, Caddy, SabreDAV) rejects this with `401 Unauthorized`.**
  2. **Broken `PROPFIND` status check, XML namespace handling, and href stripping:**
     - `propfind_recursive` (`providers.rs:280`) never checks `(200..300).contains(&resp.status)` (e.g. `207 Multi-Status`), silently treating `401`/`403`/`500` HTML error pages as empty directories (`Ok(())`).
     - It splits on literal `"<d:href>"` (`providers.rs:282`), which fails completely on servers using uppercase `<D:href>` (Apache `mod_dav`), `<DAV:href>`, or default-namespaced `<href xmlns="DAV:">`.
     - Real WebDAV servers return **path-only** `<d:href>` values (e.g., `/remote.php/dav/files/alice/gpen/books/b1/book.json`, URL-percent-encoded), NOT full `https://cloud.example.com/remote.php/...` URLs! `raw.trim_start_matches(&self.base)` fails to strip anything because `self.base` starts with `https://...`. As a result, `rel` becomes `"remote.php/dav/files/alice/gpen/books/b1/book.json"`, doubling the URL path on subsequent `PROPFIND`/`GET` calls, failing percent-decoding (`%20`), and risking infinite recursion without a `visited` set or depth limit!
- **Fix:**
  1. Prefix the header value with `"Basic "`: `format!("Basic {}", basic_auth(&cfg.user, &cfg.pass))`.
  2. Check `(200..300).contains(&resp.status)` on `PROPFIND` (returning `StoreError::Io` on `401`/`403`/`404`/`5xx`).
  3. Parse XML href elements case/prefix-insensitively (matching `<*:href>` / `<href>`), percent-decode href paths, strip either full `self.base` OR the URL path component of `self.base`, track a `HashSet<String>` of visited directories + max depth (`<= 16`), or issue a single `Depth: infinity` `PROPFIND` with `Depth: 1` fallback.
  4. Add unit tests simulating Nextcloud (`<d:href>/remote.php/dav/files/user/gpen/...</d:href>`) and Apache (`<D:href>/dav/...</D:href>`) `207 Multi-Status` payloads and verifying the `"Basic "` prefix on requests.

---

### `BUG-R3-03` — CRITICAL DATA LOSS: `surface_open` LRU Eviction Drops Unsaved `save_pending` Ink, While `PagePersistence::load` Marks Every Clean Disk Tile as `save_pending`
- **Where:**
  - `rust/gpen-core/src/raster/mod.rs:193-204, 240-258, 300-310` (`TileGrid::set_tile`, `has_dirty`, `take_save_pending`)
  - `rust/gpen-ffi/src/surface.rs:66-80` (`surface_open` eviction)
  - `rust/gpen-storage/src/lib.rs:592-600` (`PagePersistence::load`)
- **Problem:**
  Two opposite bugs exist in the split between `dirty` (GPU upload queue) and `save_pending` (disk persistence queue):
  1. **Silent data loss on LRU eviction:** During live drawing, `stroke_push` / `stroke_close` calls `drain_dirty` (`stroke.rs:146`), which empties `grid.dirty` while **`grid.save_pending` still contains all unsaved tiles** until `doc_page_save` runs. However, `surface_open` (`surface.rs:70`) evicts the oldest surface where `!g.has_dirty()` — checking only `self.dirty.is_empty()` and **ignoring `self.save_pending`**! If >32 surfaces are opened (e.g. pages + per-cell canvases), `surface_open` silently evicts surfaces with unsaved `save_pending` strokes and **permanently destroys the user's unsaved artwork**.
  2. **Redundant disk re-encoding of clean loaded tiles:** `PagePersistence::load` (`gpen-storage/src/lib.rs:594-598`) populates the grid via `grid.set_tile(tx, ty, tile.rgba)` (which inserts `(tx, ty)` into **both** `dirty` and `save_pending`) and then only clears `grid.take_dirty()`! Every tile loaded from disk remains in `save_pending`, so `doc_page_save` re-encodes and rewrites **all 63 PNG tiles** on disk even if the user didn't draw a single pixel!
- **Fix:**
  1. In `PagePersistence::load`, also call `let _ = grid.take_save_pending();` (or add `TileGrid::load_clean_tile`) so freshly loaded pages start with `save_pending.is_empty()`.
  2. Add `TileGrid::has_unsaved(&self) -> bool { !self.dirty.is_empty() || !self.save_pending.is_empty() }` and forbid `surface_open` from evicting any surface where `g.has_unsaved()` is true (and explicitly call `closeSurface` when switching pages / disposing `PageEditor` so surfaces don't leak in the first place — see `BUG-R3-04`).

---

### `BUG-R3-04` — HIGH: `PageEditor` Hardcodes `pressure: 1.0` & `PointerKindDto.pen`, Drops Initial Down Taps & Fast Early Move Samples, Lacks `onPointerCancel`, and Leaks/Races on `dispose()`
- **Where:**
  - `flutter/lib/home.dart:505-514` (`_PageEditorState.dispose`)
  - `flutter/lib/home.dart:560-576, 618-641` (`_feedSample`, `Listener`)
  - `flutter/lib/main.dart:283-315` ( note: `StylusLabPage._toSample` already converts `PointerEvent` properly, unlike `PageEditor`!)
- **Problem:**
  1. **Real stylus pressure, tilt, mouse sentinel, and barrel/eraser buttons are dead in `PageEditor`:** `_feedSample(Offset localPos)` (`home.dart:560`) takes only `Offset` and hardcodes:
     ```dart
     pressure: 1.0,
     pointerKind: PointerKindDto.pen,
     buttons: 0,
     tiltX: 0.0,
     tiltY: 0.0,
     ```
     Apple Pencil / Wacom pressure modulation, tilt ribbons, mouse `0.5` sentinel handling, and `PointerDeviceKind.invertedStylus` auto-eraser switching do not work at all in the actual app editor!
  2. **Race between unawaited `_ctrl?.begin(tool)` and `_feedQ` + missing initial pointer-down sample:**
     - In `onPointerDown` (`home.dart:619-630`), `_ctrl?.begin(tool)` is **not awaited and not queued on `_feedQ`**, and `onPointerDown` **never feeds the down `PointerDownEvent` sample**!
     - Tapping to place a dot without moving draws **nothing**.
     - Worse: when `onPointerMove` fires before the async `beginStroke` FFI call finishes, `_feedQ` executes `c.feed([s])` while `c._session` is still `null` (`raster.dart:118: if (s == null || samples.isEmpty) return;`), **silently dropping the start of every fast stroke!**
  3. **Missing `onPointerCancel`:** `Listener` (`home.dart:618`) defines `onPointerDown`, `onPointerMove`, and `onPointerUp`, **but no `onPointerCancel`**. When iPadOS/Android cancels a touch/pen sequence (palm rejection takeover, system swipe, incoming notification), `_drawing` stays `true` and the stroke session hangs open.
  4. **Surface leak & save race on `PageEditor.dispose()` (`BUG-16`/`NEW-05`):** `dispose()` (`home.dart:505-514`) fires unawaited `widget.library.pageSave(...)` without queueing behind `_feedQ`, without ending an active `_ctrl`, and **never calls `widget.raster.closeSurface(s)`** (nor does `_openPage` close the previous `_surface` when switching pages!). Every page switch leaks a `TileGrid` in Rust's 32-slot `SURFACES` map, and popping to `BookshelfScreen` and immediately reopening races the unawaited `pageSave`.
- **Fix:**
  1. Extract `_toSample(PointerEvent e, Viewport vp)` into a shared input helper used by both `StylusLabPage` and `PageEditor`, mapping `PointerDeviceKind.stylus`, `invertedStylus` (auto-selecting `'core.eraser'`), `mouse` (`pressure: 0.5` when `e.pressureMin == e.pressureMax`), `touch`, `buttons`, and `tilt` → `(tiltX, tiltY)` degrees.
  2. Queue `c.begin(tool)` **on `_feedQ`** right before `c.feed([downSample])` in `onPointerDown`, and wire `onPointerCancel` to finish/abort `_drawing` and queue `c.end()` on `_feedQ`.
  3. Before switching pages in `_openPage` or popping `EditorShell` (`PopScope` / back button), await `_feedQ` + `c.end()` + `library.pageSave(...)` + `raster.closeSurface(oldSurface)`.

---

### `BUG-R3-05` — HIGH: Export Pipeline Bugs — Ignores Unsaved Open Surface (`BUG-05`), Missing Paper Background / Cells / Balloons / Lettering, Single-Page PDF Only, and Broken Export Destinations
- **Where:**
  - `rust/gpen-ffi/src/export.rs:42-97` (`export_page`, `export_save`)
  - `rust/gpen-export/src/lib.rs:12-40, 44-96, 108-222` (`compose_page`, `encode_png`, `encode_svg`, `encode_pdf`)
  - `flutter/lib/home.dart:1007-1166` (`_ExportDialogState._run`)
- **Problem:**
  1. **Exports stale/blank page if current strokes haven't been flushed to disk (`BUG-05` regression):** `export_page` (`rust/gpen-ffi/src/export.rs:53-55`) reads tiles exclusively from `LocalFsStore` via `PagePersistence::load(&mut grid, store, &doc)`. Because `PageEditor` only calls `pageSave` on page switch or widget `dispose()`, clicking **Export** right after drawing on a page exports a **completely blank or stale image**! `_ExportDialog` (or `EditorShell` before opening `_ExportDialog`) must flush `pageSave` first (or pass the live `surface` handle).
  2. **Missing `#F4F1EA` / `#FFFFFF` paper background, cell clipping, cell borders, cell canvases, and lettering/balloons:**
     - `compose_page` copies raw transparent `TileGrid` pixels (`[0, 0, 0, 0]` where unpainted). PNG and SVG exports therefore have a transparent background instead of comic paper, **zero panel borders**, **zero per-cell canvases (`cell_doc_id`)**, **zero cell clipping**, and **zero speech balloons or lettering**.
     - `encode_pdf` (`gpen-export/src/lib.rs:116`) emits a **single-page** PDF (`export_page` takes one `page_id`) rather than a multi-page book PDF (see `DESIGN.md` §5.3).
  3. **Input validation & resampling bugs in `gpen-export`:**
     - `scale.clamp(0.1, 1.0)` (`gpen-export/src/lib.rs:120`) panics or propagates `NaN` in Rust if `scale` is `f32::NAN` (`f32::NAN.clamp(...)` returns `NaN`, turning `(w as f32 * s) as u32` into `0`, `.max(1)` into `1`, and `sx` division carefully avoiding 0 only by luck — always guard `if !scale.is_finite()`).
     - `encode_png` and `encode_pdf` do not return an error when `rgba.len() != (w as usize).saturating_mul(h as usize).saturating_mul(4)` (`encode_pdf` indexes `rgba[idx + 3]`, which **panics out-of-bounds** if a caller passes a shorter buffer).
     - `encode_pdf` downsamples at `< 1.0` quality via point/nearest-neighbor sampling (`gpen-export/src/lib.rs:133-135`), which completely drops thin 1–2 px black comic line-art strokes! Use box/area averaging when downsampling `< 1.0`.
  4. **Broken Local & Remote export destinations in `_ExportDialog` (`home.dart:1069-1087`):**
     - Selecting `Destination: Local` calls `widget.exporter.saveLocal(file)` (`writeTempExport`), which silently drops the file into `/tmp/gpen-export<rand>/...` with **no OS file-save dialog** (and on iPadOS/Android, `/tmp` is completely inaccessible to the user!).
     - Selecting a specific remote destination (e.g., `_dest = 'webdav'` or `'gdrive'`) calls `await widget.providers.sync()` (with `kind: null`), which syncs the **active** provider rather than `_dest`! If the active provider is still `'local'`, `sync()` returns `errors: ["provider is not available"]`, which `_ExportDialog._run` completely ignores (`home.dart:1079`) while displaying `"Saved to exports/..."` as if the remote upload succeeded!
- **Fix:**
  1. Flush `await _flushActivePageSave()` before opening/running `ExportDialog`.
  2. Composite the page paper fill, clipped raster layers (including per-cell canvases), panel border polylines, balloons, and lettering in the export compositor; add multi-page book PDF export (`export_book_pdf`).
  3. Guard `!scale.is_finite()` and buffer length `rgba.len() == w * h * 4` in `gpen-export`, and use box-filter averaging when downsampling PDF images.
  4. Pass `kind: _dest` to `widget.providers.sync(kind: _dest)` and surface `syncResult.errors` in `_status`; for `Destination: Local`, invoke a native Save-As picker (or `Share.shareXFiles` / platform Downloads directory) so users can actually access the exported file.

---

### `BUG-R3-06` — MEDIUM: Duplicate `cell-N` IDs, Incompatible Cell JSON Schema, Orphaned Deleted-Page Tiles (`BUG-13`), & Google Drive Store Edge Cases
- **Where:**
  - `rust/gpen-ffi/src/library.rs:254-303` (`library_delete_page`, `library_add_cell`)
  - `rust/gpen-storage/src/providers.rs:347-485` (`DriveStore`)
- **Problem:**
  1. **`library_add_cell` ID collision & incompatible JSON schema (`library.rs:289-301`):**
     - Generates `let id = format!("cell-{}", page.cells.len() + 1);`. If a page has `[cell-1, cell-2]`, deleting `cell-1` leaves `[cell-2]` (`len() == 1`), so adding a new cell generates **`cell-2` again** — creating duplicate cell IDs (so `library_delete_cell("cell-2")` deletes **both** cells at once!).
     - Serializes `shape: { "kind": "rect", "x": x, "y": y, "w": w, "h": h }` without `border`, `transform`, `clipOverlying`, or `canvasDocId`, whereas `gpen-core::cells::CellShapeDto::Rect` and TypeScript `.gpen` books use `points: [{x, y}, {x: x+w, y: y+h}]` and enforce the 4% page content margin (`clamp_shape_to_box`). Also `PageEditor._addCell()` (`home.dart:541`) places every cell at `(120, 120, 600, 800)` on top of one another.
  2. **`library_delete_page` orphans raster tiles on disk and in cloud sync (`BUG-13` regression, `library.rs:254-266`):**
     - `library_delete_page` removes the page entry from `book.json`, **but never deletes `docs/<book_id>--<page_id>/...` or `docs/<book_id>--<page_id>--<cell_id>/...` tiles from `LocalFsStore`**! Those orphaned PNGs stay on disk forever and get uploaded during cloud sync.
  3. **`DriveStore` bugs (`providers.rs:347-485`):**
     - **Empty `folder` fails:** `ProviderConfig::validate` marks `folder` optional for Google Drive, so leaving `Folder ID` blank sends `' ' in parents` (`'' in parents`) and `"parents": [""]` to Drive v3 API, which fails with HTTP `400`/`404`! Default empty `folder` to `"root"`.
     - **No pagination (`nextPageToken`):** `DriveStore::enumerate` fetches at most 1 page (`pageSize=1000`); comic libraries with >1,000 tile PNGs (~20+ detailed pages) silently lose files during `list`/`sync_two_way`!
     - **`list(prefix)` missing `/` boundary check (`IMP-03` regression, `providers.rs:475`):** `p.starts_with(&pre)` matches `books/b10/...` when listing `books/b1`! Check `p == pre || p.starts_with(&format!("{pre}/"))` (just like `LocalFsStore` and `WebDavStore`).
     - **Non-injective `'~'` path encoding (`providers.rs:328`):** `encode_name` replaces `'/'` with `'~'`, colliding if any filename legitimately contains `'~'`. Percent-encode `'~'` (`%7E`) and `'/'` (or mirror real Drive folder hierarchies).
- **Fix:**
  1. Generate monotonic/UUID cell IDs (`new_id("cell")`), clamp new cell shapes to `content_box(page.width, page.height, DEFAULT_MARGIN_FRACTION)`, and persist canonical `Cell` JSON matching `gpen-core::cells` / TypeScript `.gpen` format.
  2. In `library_delete_page` and `library_delete_cell`, purge all keys under `docs/<page_doc_id>/` and `docs/<cell_doc_id>/`.
  3. Fix `DriveStore` empty-folder default (`"root"`), `nextPageToken` loop (with safety page cap, e.g. 100 pages), segment-boundary prefix filter in `DriveStore::list`, and injective tilde escaping.

---

## 4. Performance Findings (`PERF-R3-*`)

### `PERF-R3-01` — HIGH: Severe Network & Global-Lock Bottlenecks in Cloud Sync (`LiveTransport`, `DriveStore`, `WebDavStore`, and `with_local_store`)
- **Where:**
  - `rust/gpen-storage/src/providers.rs:36-45, 224-239, 422-485, 580-613`
  - `rust/gpen-ffi/src/providers.rs:172-186` (`providers_sync`)
  - `rust/gpen-ffi/src/library.rs:103-117` (`with_local_store`)
- **Problem:**
  1. **Global `LOCAL_STORE` `Mutex` held for the entire cloud sync (`providers.rs:181`):** `providers_sync` executes `sync_two_way(s, remote.as_ref(), "")` **inside** `with_local_store(|s| ...)`, holding the global `Mutex<Option<(PathBuf, LocalFsStore)>>` across hundreds of synchronous network requests. Every local FFI call (`library_list_books`, `doc_page_open`, `doc_page_save`, `export_page`) blocks completely until the entire network sync finishes or times out!
  2. **Brand-new `reqwest::blocking::Client` built on every single HTTP request (`providers.rs:41-43`):** `LiveTransport::send` constructs `reqwest::blocking::Client::builder().build()` per request — re-initializing the TLS root store, DNS resolver, and TCP+TLS handshake on **every** tile read/write/MKCOL with zero HTTP keep-alive reuse!
  3. **$O(N^2)$ full-listing queries in `DriveStore` (`providers.rs:423, 434, 466`):** `DriveStore::read`, `DriveStore::write`, `DriveStore::remove`, and `DriveStore::list` each call `self.enumerate()`, re-fetching the entire remote file list on **every single file read and write** during `sync_two_way`! Syncing 500 tile PNGs triggers >500 full Drive directory listings.
  4. **Full-payload remote downloads in `sync_two_way` (`providers.rs:599`) & redundant `MKCOL`s (`providers.rs:226-231`):** `sync_two_way` downloads the full bytes of **every** remote file in the entire library (`remote.read(&path)`) on every sync just to compare `rbytes == lbytes`, and `WebDavStore::write` sends 3–4 `MKCOL` HTTP requests per tile write (`docs`, `docs/book--page`, `docs/book--page/layers`, `docs/book--page/layers/L0`) without remembering already-created parent directories in-session.
- **Fix:**
  1. Never hold `LOCAL_STORE` across network I/O: clone `root: PathBuf` under the lock and instantiate a lightweight `LocalFsStore::new(root)` for `providers_sync` (since `LocalFsStore` holds only `root: PathBuf` and uses atomic temp-file writes).
  2. Reuse a single `reqwest::blocking::Client` (stored on `LiveTransport` or via `OnceLock<reqwest::blocking::Client>`) configured with connection pooling and timeouts.
  3. Cache `name -> file_id` inside `DriveStore` (`RefCell`/`Mutex<Option<HashMap<String, String>>>`) across a sync session, updating entries on `write`/`remove`, and cache created parent dirs in `WebDavStore`.
  4. Track content hashes/ETags/sizes in a local sync manifest (e.g. `.sync-state.json`, excluded from remote upload!) so `sync_two_way` only uploads locally modified files and only downloads changed remote files (and flags true two-sided edits as conflicts instead of silently leaving stale local files whenever both sides exist!).

---

### `PERF-R3-02` — MEDIUM: `compose_page` Allocates 16.5 MB of Blank Tile Buffers & Copies Byte-by-Byte Instead of Using `TileGrid::copy_tiles_into`
- **Where:**
  - `rust/gpen-export/src/lib.rs:12-40` (`compose_page`)
  - `rust/gpen-core/src/raster/mod.rs:451-479` (`TileGrid::copy_tiles_into`)
- **Problem:**
  `compose_page` loops over all `(tx, ty)` (`7 × 9 = 63` tiles on a `1600×2200` page) and calls `grid.tile_bytes(tx, ty)` — allocating a fresh `262,144`-byte zeroed `Vec<u8>` even for unallocated empty tiles (`63 × 256 KB = 16.5 MB` of throwaway heap allocations) — and copies pixels 4 bytes at a time in nested `(row, col)` loops. `TileGrid` **already has** `grid.copy_tiles_into(&mut out, w)` (`raster/mod.rs:451`), which skips unallocated tiles in $O(1)$ and `copy_from_slice`s entire scanline rows!
- **Fix:**
  Replace the manual nested tile/row/col loop in `compose_page` with `let mut out = vec![0u8; total]; grid.copy_tiles_into(&mut out, w); out`. Also move `gpen-format` from `[dependencies]` to `[dev-dependencies]` in `rust/gpen-export/Cargo.toml:9` to eliminate the Cargo unused-dependency warning.

---

## 5. UI/UX Issues & Feature Parity Gaps (`UX-R3-*`)

### `UX-R3-01` — CRITICAL: Invisible Dark-on-Dark Drawing Canvas & Broken Touch Pan/Zoom/Rotate Repaints in `PageEditor`
- **Where:**
  - `flutter/lib/home.dart:645-674, 822-849` (`PageEditor` canvas `Stack`, `_CellOverlayPainter`)
  - `flutter/lib/raster_pane.dart:36-77` (`RasterPainter`)
- **Problem:**
  1. **No paper sheet drawn in `PageEditor`:** Unlike `StylusLabPage` (`main.dart:382`, which paints `_SheetPainter` with `#F4F1EA` cream paper and subtle border), `PageEditor` mounts `RasterPane` directly over the dark Material theme scaffold (`#121316`). Default ink is `#101014` (near-black) and cell borders are `#1A1A1E` — **the artist is drawing near-black ink on a near-black background with zero visible page boundaries!**
  2. **Touch pan, pinch-zoom, and two-finger rotate NEVER trigger a repaint in `PageEditor`!**
     - In `PageEditor.build` (`home.dart:651-657`), `GestureDetector.onScaleUpdate` mutates `vp.panBy(...)`, `vp.zoomAt(...)`, and `vp.rotateAt(...)`. `vp` (`Viewport`) notifies its listeners, **not `setState`**.
     - Look at `RasterPainter` (`flutter/lib/raster_pane.dart:42`): `super(repaint: tiles.notifier)` — **it does NOT listen to `viewport` (`vp`)!**
     - Look at `_CellOverlayPainter` (`flutter/lib/home.dart:823, 848`): **no `super(repaint: vp)` at all**, and `shouldRepaint` only checks `old.borders != borders`!
     - **Result:** Two-finger pan, pinch-zoom, and rotation update `vp`'s internal numbers while **the rendered raster tiles and cell borders stay completely frozen on screen** until the user draws a new stroke!
- **Fix:**
  1. In `RasterPainter` (`flutter/lib/raster_pane.dart:42`), pass `super(repaint: viewport == null ? tiles.notifier : Listenable.merge([tiles.notifier, viewport]))`.
  2. Paint the `1600×2200` `#F4F1EA` paper sheet (with drop shadow / border) under `RasterPane` inside `PageEditor` (sharing `SheetPainter` across `main.dart` and `home.dart`, listening to `repaint: vp`), and pass `super(repaint: vp)` to `_CellOverlayPainter`.
  3. Add a widget test in `home_test.dart` verifying that `vp.panBy` / pinch-zoom triggers a repaint of `PageEditor`'s paper sheet, `RasterPane`, and `_CellOverlayPainter`.

---

### `UX-R3-02` — CRITICAL (Mobile/Tablet First Launch) & HIGH (Accessibility / Ergonomics): First-Run Path Trap on iOS/Android, Tiny Touch Targets, Unconfirmed Book Delete, Raw Epoch Timestamps, & Blank `StorageDialog`
- **Where:**
  - `rust/gpen-ffi/src/library.rs:74-84` (`default_data_root`) & `flutter/lib/home.dart:93-155` (`WelcomeScreen`)
  - `flutter/lib/home.dart:285-312` (`BookshelfScreen`)
  - `flutter/lib/home.dart:677-817` (`_ToolStrip`, `_PageStrip`)
  - `flutter/lib/home.dart:854-994` (`StorageDialog`)
- **Problem:**
  1. **First-run `WelcomeScreen` bricks on iPadOS / iOS / Android & forces raw path typing (`library.rs:74-84`, `home.dart:137-143`):**
     - `default_data_root()` checks `XDG_DATA_HOME` then `HOME`, falling back to relative `".gutterpen-data"`. On Android and iOS/iPadOS, `HOME` is unset or points to a non-writable bundle container root while `cwd` is `/`, so clicking **"Use this folder"** attempts `fs::create_dir_all("/.gutterpen-data")`, fails with `"Could not create that folder"`, and asks an iPad artist to type a Unix sandbox path by hand!
     - Fix: Resolve the platform app documents directory in Dart (`path_provider` `getApplicationDocumentsDirectory()`, with a clean pure-Dart fallback for headless tests) and pre-fill / auto-default that writable directory, plus offer a native folder picker on desktop.
  2. **Touch targets & accessibility violate `DESIGN.md` §6.26 (`home.dart:702-715, 769-789`):**
     - Color swatches in `_ToolStrip` are `22×22 dp` `GestureDetector` dots spaced `8 dp` apart (`DESIGN.md` §6.26 mandates `≥ 44×44 pt` hit boxes, a non-color selection ring/checkmark, and `Semantics` labels — currently screen readers announce 4 unlabeled taps, and the `#FFFFFF` white swatch has an almost invisible `Colors.white24` border when unselected).
     - Page-delete close icons inside `_PageStrip` (`Icon(Icons.close, size: 16)`, `home.dart:782`) sit `4 dp` next to the page label with a `16×16 dp` tap area — one stray thumb/stylus tap while switching pages **immediately deletes the page with zero confirmation or undo**!
  3. **One-tap unconfirmed book deletion & raw Unix millisecond timestamps on `BookshelfScreen` (`home.dart:292-301`):**
     - Subtitle displays raw epoch ms: `'Updated 1776624000000'` (`b.updatedAt` is `u128::to_string()`). Format as human-readable relative/local date (`"Updated 2m ago"` / `"Updated Apr 19, 2026"`).
     - Tapping the trailing `Icons.delete_outline` button on a book card **immediately and permanently deletes the entire comic book and all its raster pages** without a confirmation dialog! Always require an `AlertDialog` confirmation for book and page deletion.
  4. **`StorageDialog` loses saved config fields & allows activating `[unavailable]` iCloud (`home.dart:871-904, 922-938`):**
     - Reopening `StorageDialog` initializes empty `TextEditingController()`s instead of populating the saved `url`, `user`, and `folder` for the selected provider, forcing users to re-type everything (or failing validation if they just click "Save & activate").
     - Selecting `iCloud [unavailable]` on Linux/Android/Windows still enables **"Save & activate"**, letting users switch their active provider to an unavailable backend. Disable `DropdownMenuItem` (or disable "Save & activate") when `!p.available && p.kind != 'local'`.
  5. **Desktop mouse/keyboard navigation & Undo/Redo missing in `PageEditor` (`home.dart:611-674`):**
     - Because `PointerDeviceKind.mouse` is treated as a drawing pointer (`_isDrawKind`), **desktop mouse users have zero way to pan or zoom the page** (no mouse-wheel zoom (`PointerScrollEvent`), no middle-mouse / Space+drag pan, and no `Fit W` / `Fit H` / `+` / `-` / `⟳` view controls).
     - **No Undo / Redo (`Ctrl+Z` / `Ctrl+Shift+Z` / two-finger tap)** exists anywhere in `PageEditor` or `gpen-ffi`! Drawing a single stray stroke or deleting a cell cannot be undone.

---

### `UX-R3-03` — MEDIUM: Remaining Editor UI Wiring to Complete TypeScript Parity
The Rust core crates (`gpen-core`, `gpen-ffi`) already implement almost all underlying algorithms (`12` brush/tool presets, `cells_*` geometry/clip masks/templates, `sel_*` flood/transform/paste, `lettering` balloons/tails/text wrap), **but `PageEditor` (`flutter/lib/home.dart`) currently wires only a minimal 2-tool prototype**:
1. **Tool & Brush Controls:** `_ToolStrip` only exposes `Pen`, `Eraser`, and 4 hardcoded color dots — missing the remaining 10 core tools (`core.pencil`, `core.brush`, `core.pastel`, `core.chalk`, `core.flat-brush`, `core.airbrush`, `core.stamp`, `core.smudge`, `core.fill`, `core.select`), brush size / opacity / stabilizer sliders, full color picker, and Undo / Redo tile-snapshot history.
2. **Cell Clipping, Cell Selection/Manipulation & Custom Cell Designer:** `PageEditor` draws cell border polylines and adds a hardcoded `(120, 120, 600, 800)` rectangle, but strokes in `PageEditor` do **not** clip to cell masks (`cells_clip_mask`), users cannot select/move/resize/rotate/restyle cells or apply stock page templates (`cells_stock_templates`), and the Custom Cell Builder / per-cell canvas mode are not mounted.
3. **Selection Workflow & Lettering/Balloons:** `SelectionOverlay` (`flutter/lib/selection.dart`) exists as a standalone widget with tests, and `gpen-core::lettering` exists in Rust, but neither is wired into `PageEditor` (and `gpen-ffi` does not yet expose `lettering_*` endpoints).

---

## 6. Recommended Remediation Order for Next Pass

### Phase N — Critical Security & Cloud Provider Fixes (`SEC-R3-01`..`03`, `BUG-R3-02`, `PERF-R3-01`)
- [x] Move provider credentials out of `<storage_root>/settings/providers.json` into `<config_dir>` (`0600` on Unix / secure storage) and denylist secret/internal paths in `sync_two_way` (`SEC-R3-01`).
- [x] Enforce `gpen_storage::valid_id` across all `LibraryStore`, `TemplateStore`, `CellTemplateStore`, `StampStore`, `PagePersistence`, `library_*`, and `export_*` entry points; sanitize `f.filename` and clean up temp dirs in `writeTempExport` (`SEC-R3-02`).
- [x] Prefix WebDAV `Authorization` with `"Basic "`, check `2xx` status on `PROPFIND`, handle case/namespace-insensitive `<*:href>` and path-only percent-encoded hrefs with loop protection (`BUG-R3-02`).
- [x] Validate/escape Google Drive `folder` (defaulting empty to `"root"`), paginate `nextPageToken`, fix `DriveStore::list` segment-boundary matching and `'~'` escaping (`SEC-R3-03`, `BUG-R3-06`).
- [x] Enforce `https://` (except explicit loopback dev), add `reqwest` connect/read timeouts + response byte cap, reuse a shared `reqwest::blocking::Client`, cache Drive `enumerate()` / WebDAV `MKCOL` directories per sync, and release `LOCAL_STORE` mutex before network I/O (`SEC-R3-03`, `PERF-R3-01`).

### Phase O — Critical Canvas Rendering, Persistence & Input Fixes (`BUG-R3-01`, `03`, `04`, `UX-R3-01`)
- [x] Upload populated tiles into `FfiTileImages` on `doc_page_open` / `_openPage` so saved pages actually render when opened or switched (`BUG-R3-01`).
- [x] Clear `save_pending` at the end of `PagePersistence::load`, guard `surface_open` eviction with `has_unsaved()`, and explicitly flush + `closeSurface` on page switch and editor exit (`BUG-R3-03`, `BUG-R3-04`).
- [x] Paint the `1600×2200` `#F4F1EA` paper sheet behind `RasterPane` in `PageEditor`, and wire `vp` into `RasterPainter` (`Listenable.merge([tiles.notifier, viewport])`) and `_CellOverlayPainter` (`super(repaint: vp)`) so pan/zoom/rotate actually repaints (`UX-R3-01`).
- [x] Share real `PointerEvent` → `SampleDto` conversion (`pressure`, `tilt`, `mouse` 0.5 sentinel, `invertedStylus` eraser) with `PageEditor`, queue `begin()` + initial pointer-down sample together on `_feedQ`, and handle `onPointerCancel` (`BUG-R3-04`).

### Phase P — Export, First-Run Mobile Storage & Core Editor UX (`BUG-R3-05`, `06`, `PERF-R3-02`, `UX-R3-02`, `03`)
- [x] Flush active page save before exporting, use `grid.copy_tiles_into` in `compose_page`, composite paper background + cells + balloons/lettering, add multi-page book PDF export, validate `scale`/`rgba.len()`, box-filter PDF downsampling, sync against `_dest` (reporting `syncResult.errors`), and use a real file-save picker/share flow for local exports (`BUG-R3-05`, `PERF-R3-02`) — *landed 2026-12-10 (Phase P parts 1–2) except **balloons/lettering export compositing** (the compositor paints paper + cells + borders, not top objects — open, HANDOVER Remaining #5).*
- [x] Purge `docs/<page_doc_id>*` tiles on `library_delete_page` / `library_delete_cell`, use unique cell IDs, and align cell JSON with `gpen-core::cells` (`BUG-R3-06`) — *landed 2026-12-10 (Phase P part 1; cell JSON unified in gap-fix A).*
- [x] Resolve writable app storage directory on iOS/Android/desktop (`WelcomeScreen`), format `updatedAt` timestamps cleanly, add delete confirmation dialogs for books & pages, enlarge swatches/buttons to `≥ 44×44 dp` with `Semantics` + active ring, pre-populate `StorageDialog` fields, and add mouse-wheel zoom / pan + Undo/Redo (`UX-R3-02`) before wiring the remaining tools, cell clipping/templates, selection bar, and lettering (`UX-R3-03`) — *landed 2026-12-10→12 (Phase P part 2 bundle + gap-fixes A/C/E/I + M5 lettering) except **first-run writable-directory resolution on iOS/Android** (open, HANDOVER Remaining #5).*
