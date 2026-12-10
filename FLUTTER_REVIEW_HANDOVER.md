# GutterPen — Flutter + Rust Refactor Review & Remediation Handover

**Reviewed branch / commit:** `flutter` @ `7ec917f` (`M7: decision-log entries...`)  
**Review date:** 2026-12-10  
**Scope:** Full audit of the refactored Rust workspace (`rust/gpen-{core,format,export,storage,ffi}`) and Flutter application (`flutter/lib`, `flutter/test`, platform runners) for correctness bugs, FFI/rendering defects, UI/UX issues, and parity gaps against `SPEC.md`, `ARCHITECTURE_PLAN.md`, and `DESIGN.md` (§1–§6.38i).

---

## 1. Executive Summary & Reality Check

### What Works Well
* **Rust algorithmic ports in `gpen-core` are clean and well-tested in isolation:** `104` unit tests pass in `0.02s` (release), covering bit-identical `blend_pixel` math, JS-exact `hash01` float64 rounding, all 8 dab renderers, scanline `flood_fill`, cell geometry (`offset_polygon`, `rotate_cell_view`, `build_repeat_cell`), `SelMask` bounded gap-bridging BFS + `grow_mask` shift clipping, and balloon/tail/lettering wrap math.
* **Static analysis & mocked test gates are green:**
  * `cargo test --workspace` / `cargo test --release --workspace`: **124 passed** (`gpen-core` 104, `gpen-ffi` 10, `gpen-storage` 9, `gpen-format` 1, `gpen-export` 0).
  * `cargo clippy --workspace --all-targets -- -D warnings`: **0 warnings**.
  * `flutter analyze`: **0 issues** (note: `deprecated_member_use: ignore` is globally suppressed in `flutter/analysis_options.yaml`).
  * `flutter test`: **32 passed** (all against fake Dart backends; **0 tests load the real Rust library**).

### Critical Reality Check
Despite commit messages labeled `M1` through `M7`, **the refactored Flutter application cannot currently run, draw, edit, save, or export**:
1. **Immediate runtime crash on launch / first touch (`BUG-FFI-01`):** `gpen-ffi` is not configured as a `cdylib`/`staticlib` in `Cargo.toml`, is not compiled or bundled into any Flutter platform runner (`linux/`, `android/`, `ios/`, `macos/`, `windows/`), and `RustLib.init()` is never called in `flutter/lib/main.dart`. Touching or moving the mouse over the window crashes immediately with an uninitialized `RustLib` `StateError`.
2. **`main.dart` is still the M1 blank sheet (`BUG-UI-01`):** `GutterPenApp` only mounts the M1 `CanvasPane` (an empty `1600×2200` off-white rectangle + `lab hz` text). None of `RasterPane`, `StrokeController`, `CellPane`, `CellEditView`, `AntsPainter`, or any toolbars/bookshelf/modals are mounted anywhere in the app.
3. **Broken live-drawing & undo plumbing in the unmounted modules (`BUG-FFI-02`, `BUG-RASTER-01`, `BUG-RUST-01`, `BUG-RUST-03a`):** Even if `StrokeController` and `RasterPane` were mounted today:
   * Every new stroke destroys the previous stroke's `TileGrid` and opens a blank one (`stroke_open` / `stroke_close`).
   * `FfiTileImages` caches the first decoded `ui.Image` per `"tx,ty"` forever and never invalidates dirty tiles, freezing each tile after its very first dab.
   * `Stabilizer` is recreated from scratch on every `stroke_push` pointer event, disabling smoothing on 1-sample pointer moves.
   * `TileGrid::restore_tiles` **panics** whenever undoing a stroke that touched an unallocated tile (`0`-byte slice copied into a `262,144`-byte tile).
4. **Major M4–M7 subsystems were skipped or left as stubs:** `gpen-export` is a 2-line comment stub; `gpen-format` has 1 function (`encode_tile_png`, no decode, no `.gpen`, no `.gtoolkit`, no `bounded_unzip`); `gpen-storage` has no `LocalFsStore`, no `PagePersistence::load`, and no remote connectors; `gpen-core` has no Undo/Redo history or document state; and ~95% of GutterPen's comic authoring UI/UX chrome is not yet built in Flutter.

> **Do NOT archive or delete the TypeScript app (`apps/`, `packages/`, `e2e/`)** until all P0/P1 bugs below are fixed and the P2 parity checklist passes real native integration tests.

---

## 2. P0 — Showstopper Runtime, FFI & Data-Loss Bugs

### `BUG-FFI-01` — Native Rust FFI library is never built, never bundled, and never initialized
* **Files:**
  * `rust/gpen-ffi/Cargo.toml:1-13`
  * `flutter/lib/main.dart:11`
  * `flutter/lib/bridge/frb_generated.dart:76-82`
  * `flutter/linux/CMakeLists.txt`, `flutter/android/build.gradle.kts`, `flutter/macos/`, `flutter/ios/`, `flutter/windows/CMakeLists.txt`
* **Problem:**
  1. `rust/gpen-ffi/Cargo.toml` omits `[lib] crate-type = ["cdylib", "staticlib", "rlib"]`. Cargo only builds a Rust `.rlib` — no `libgpen_ffi.so`, `.dylib`, `.dll`, or `.a` is ever emitted.
  2. `frb_generated.dart:79` looks for `ioDirectory: '../rust/gpen-ffi/target/release/'`, which is wrong even in local dev (Cargo workspaces output to `../rust/target/release/`) and nonexistent inside packaged desktop/mobile app bundles.
  3. None of the 5 Flutter platform runners invoke Cargo / Cargokit to build and bundle `gpen_ffi`.
  4. `main()` (`flutter/lib/main.dart:11`) runs `runApp(const GutterPenApp())` without calling `WidgetsFlutterBinding.ensureInitialized(); await RustLib.init();`. The first pointer event triggers `FfiStatsBackend.tick` → `labTick` → unhandled `StateError`.
* **Recommendation:**
  * Add `[lib] crate-type = ["cdylib", "staticlib", "rlib"]` to `rust/gpen-ffi/Cargo.toml`.
  * Integrate **Cargokit** (the official `flutter_rust_bridge` v2 build hook across Linux CMake, Android Gradle, Windows CMake, and Apple Xcode/CocoaPods) or Dart `hook/build.dart` native assets so `flutter run` and `flutter build` automatically compile and bundle `libgpen_ffi`.
  * Call `WidgetsFlutterBinding.ensureInitialized(); await RustLib.init();` in `async main()`.
  * Add at least one Flutter integration test (`flutter/integration_test/`) that loads the real compiled `libgpen_ffi` rather than fake Dart mocks.

---

### `BUG-FFI-02` — Ephemeral per-stroke `TileGrid` wipes prior strokes + split-brain FFI registries
* **Files:**
  * `rust/gpen-ffi/src/stroke.rs:36-84, 171-175`
  * `rust/gpen-ffi/src/selection.rs:33-46`
  * `flutter/lib/raster.dart:131-168`
* **Problem:**
  1. `stroke_open` allocates a **fresh empty `TileGrid`** per stroke (`stroke.rs:78`), and `stroke_close` **drops that `TileGrid`** (`stroke.rs:174`).
  2. `StrokeController.begin()` (`raster.dart:136-140`) calls `await end()` (destroying the prior stroke's `TileGrid`) and opens a brand-new session. Consequently:
     * Every stroke draws onto an empty page — Stroke 2 cannot see Stroke 1's pixels.
     * `core.eraser`, `core.smudge`, and `core.fill` can never erase, smudge, or flood-fill existing ink.
     * Any stroke touching a tile previously painted by an earlier stroke overwrites that tile without the earlier stroke's pixels.
  3. `selection.rs` owns a **second, completely disconnected** `static REG` (`pages: HashMap<u32, TileGrid>`). Magic wand selection, copy/cut/paste, and selection transforms cannot operate on surfaces drawn via `stroke.rs`, and neither registry talks to `gpen-storage` (`BookFile` / `PagePersistence`).
* **Recommendation:**
  * Replace the disconnected `stroke.rs` and `selection.rs` static maps with **one unified `DocRegistry` / `SurfaceRegistry` in `gpen-ffi`** (matching `ARCHITECTURE_PLAN.md` §4):
    * Open surfaces (`page_doc_id` and `cell_doc_id`) own a persistent `Surface { grid: TileGrid, history: History, persistence: PagePersistence }` with an LRU memory cap (`PERF-03`).
    * `stroke_begin(surface_id, tool_dto)` attaches an active stroke (`Stabilizer` + `IncrementalDabber` + `grid.begin_batch()`) to the **existing** surface `TileGrid`; `stroke_end(surface_id)` commits the batch before-images to `History` and queues dirty-tile snapshots to `PagePersistence`.
    * `sel_flood`, `sel_erase`, `sel_flip`, etc., operate on that exact same `surface_id`, wrapped in `grid.begin_batch()` / `History` so selection edits are undoable (`BUG-09` parity) and return dirty tiles to Flutter.

---

### `BUG-RASTER-01` — `FfiTileImages` never invalidates dirty tiles after the first dab + double-FFI PNG overhead
* **Files:**
  * `flutter/lib/raster.dart:68-115, 143-161`
  * `rust/gpen-ffi/src/stroke.rs:133-145, 158-168`
* **Problem:**
  1. **Frozen tiles bug:** In `FfiTileImages.image(key)` (`raster.dart:85-87`):
     ```dart
     final hit = _loaded[key];
     if (hit != null) return Future.value(hit);
     ```
     When `StrokeController.feed` receives dirty tiles on sample #1, `imgs.image('0,0')` caches the `ui.Image` in `_loaded['0,0']`. On samples #2..#500 of the stroke, `imgs.image('0,0')` immediately returns the stale sample-#1 `ui.Image`! The user sees a single initial dot per tile and nothing else as they draw.
  2. **GPU texture leak on replacement:** When updating `_loaded[key]` with a newly decoded `ui.Image`, the previous `ui.Image` must be disposed (on the next frame after paint) instead of leaked.
  3. **Unnecessary double-FFI + PNG encode/decode per frame:**
     * `stroke_push` already copies `256 × 256 × 4 = 262,144` raw RGBA bytes per dirty tile across FFI in `DirtyTile.data`.
     * `FfiTileImages` ignores `DirtyTile.data`, makes a *second* FFI call `stroke_tile_png`, compresses RGBA to PNG in Rust, copies it to Dart, and runs `ui.instantiateImageCodecFromBuffer` PNG decompression on every frame.
     * Note: The comment in `DESIGN.md:956` and `gpen-format/src/lib.rs:4` (*"`dart:ui` has no raw-RGBA ctor"*) is incorrect — Flutter's `dart:ui` provides **`ui.decodeImageFromPixels(Uint8List pixels, int width, int height, ui.PixelFormat.rgba8888, void Function(ui.Image) callback)`**.
* **Recommendation:**
  * Add `Future<void> uploadDirty(List<DirtyTile> dirty, int tileSize)` to `TileImages` that decodes `DirtyTile.data` directly via `ui.decodeImageFromPixels(..., ui.PixelFormat.rgba8888, ...)`, swaps `_loaded[key]`, disposes the superseded `ui.Image`, and triggers a `ChangeNotifier` / `Listenable` passed as `CustomPainter(repaint: tileImages)` so `RasterPainter` repaints strictly on demand without rebuilding widget trees!
  * Keep `encode_tile_png` strictly for background disk persistence (`PagePersistence`), never on the 120 Hz live-stroke display path.

---

### `BUG-RUST-03a` — `TileGrid::restore_tiles` panics when undoing any stroke on a previously unallocated tile
* **File:** `rust/gpen-core/src/raster/mod.rs:131-137, 159-165, 244-257`
* **Problem:**
  * When `begin_batch()` is active and `set_pixel` or `blend_pixel` touches an unallocated tile (`self.flat[i].is_none()`), it records `let src = self.flat[i].clone().unwrap_or_default();` — an **empty `Vec<u8>` (`len == 0`)**.
  * When `restore_tiles(&before)` runs to undo that stroke, it calls:
    ```rust
    let t = self.get_tile_mut(tx, ty); // allocates 256*256*4 = 262,144 bytes
    t.copy_from_slice(data);           // PANICS: source slice length (0) != 262144!
    ```
  * The existing unit test (`raster/tests.rs:101-113`) missed this only because line 101 wrote a pixel to `(10, 10)` *before* calling `g.begin_batch()`.
* **Recommendation:**
  * In `TileGrid::restore_tiles`, when `data.is_empty()`, set `self.flat[i] = None;` (returning the tile to its unallocated zero-memory transparent state) and call `self.mark_dirty(i);`! Add a unit test covering `begin_batch()` on a fresh empty `TileGrid` → `set_pixel` → `end_batch()` → `restore_tiles()`.

---

## 3. P1 — Rust Engine, FFI Boundary & Storage Bugs

### `BUG-RUST-01` — Streamline `Stabilizer` resets on every `stroke_push` batch (0% smoothing on live input)
* **File:** `rust/gpen-ffi/src/stroke.rs:36-40, 111` and `rust/gpen-core/src/input.rs:154-161`
* **Problem:** `stroke_push` calls `s.spec.stabilize(&mut pts)`, which creates a brand-new `Stabilizer::new(self.smoothing)` on every call. `Stabilizer::apply` always passes its first point through unchanged (`if !self.started { return (x, y); }`). Since live pointer move events typically deliver 1 sample per frame (or 2–4 coalesced samples), recreating `Stabilizer` per event disables streamline smoothing and causes live drawing to diverge from full-stroke redo replay!
* **Recommendation:** Store `stabilizer: Stabilizer` inside the stroke `Session` struct (initialized once at `stroke_begin` with `spec.smoothing`), and run `(p.x, p.y) = s.stabilizer.apply(p.x, p.y)` incrementally per sample.

---

### `BUG-RUST-02` — `core.fill`, `core.stamp`, `core.magic`, tool overrides, and stylus metadata are broken/dropped in `stroke.rs`
* **Files:** `rust/gpen-ffi/src/stroke.rs:20-25, 61-130` and `rust/gpen-core/src/raster/tool.rs:166-181, 250-297`
* **Problems:**
  1. **`core.fill` is a total no-op over FFI:** `stroke_push` never branches on `DabRenderer::Fill` to call `fill_at(...)` (nor clips to the cell under the seed per `DESIGN.md` *"cell-bound fill"*). Because `core.fill` has `base_size: 0.0`, `stamp_dab` exits early at `radius <= 0.0`.
  2. **`core.magic` paints black ink if opened as a stroke:** `core.magic` has `DabRenderer::Solid, base_size: 8.0`. `stroke_open` / `stroke_push` should reject or no-op non-painting tools.
  3. **`core.stamp` never receives a `StampMask`:** `stroke.rs:125` hardcodes `None` for `stamp_mask`, so user stamps and `.gtoolkit` pack stamps can never render over FFI.
  4. **No per-tool overrides:** `spec_for(&tool_id)` clones immutable `CORE_PACK` defaults; user settings for brush size, RGB color, spacing, smoothing, texture grain, ribbon flatness, spray density, or fill tolerance cannot be passed across FFI.
  5. **`SampleDto` strips stylus metadata:** `SampleDto` only has `{x, y, t, pressure}` and hardcodes `PointerType::Pen`, `buttons: 0`, `tilt_x: 0, tilt_y: 0`, `altitude_angle: None, azimuth_angle: None` (`stroke.rs:100-107`). Finger/mouse velocity taper vs. pen pressure sentinel (`0.5`), barrel/eraser buttons, and tilt dynamics are lost.
* **Recommendation:**
  * Accept a full `ToolConfigDto` (base tool id + active color, size, spacing, smoothing, renderer-specific params, optional `stamp_id`) and a richer `SampleDto` (`pointer_kind`, `buttons`, `tilt_x`, `tilt_y`, `altitude`, `azimuth`).
  * Add a dedicated `surface_flood_fill(surface_id, x, y, color, tolerance, contiguous, clip_cell_id)` FFI endpoint (auto-recording undo in `History`).

---

### `BUG-RUST-03b..g` — Unchecked panics across FFI & geometry edge cases
Rust panics unwinding across or aborting FFI threads will crash the entire Flutter app. Audit found six panic sites:
1. **`sel_rotate` (`rust/gpen-core/src/selection.rs:556`):** `assert!(deg == 90 || deg == 180 || deg == 270)` panics if any other integer crosses FFI. Return `None` (or `Result::Err`) instead.
2. **`cell_offset_polygon` (`rust/gpen-ffi/src/cells.rs:167`):** `points.chunks(2).map(|c| Pt { x: c[0], y: c[1] })` panics with index-out-of-bounds if `points.len()` is odd! Use `points.chunks_exact(2)`.
3. **`shape_polygon` (`rust/gpen-core/src/cells/geometry.rs:9-25`):** Directly indexes `shape.points[0]` and `shape.points[1]` for `Rect` and `Ellipse`. Return `Vec::new()` if `shape.points.len() < 2`.
4. **`point_in_polygon` & `nearest_point_on_polygon` (`rust/gpen-core/src/cells/geometry.rs:38-41, 130-132`):** When `poly` is empty (`n == 0`, e.g., an empty `Freehand` shape or `<2`-point `Rect`), `let mut j = n - 1;` panics with `usize` underflow in debug (or OOB panic in release), and `poly[0]` in `nearest_point_on_polygon` panics! Guard `if poly.len() < 3 { return false; }` and `if poly.is_empty() { return None; }`.
5. **`cell_clip_mask` (`rust/gpen-ffi/src/cells.rs:190-191`):** `vec![0u8; w * h * 4]` has no `checked_mul` or max-dimension guard (`maxDim` cap per `NEW-01`/`BUG-18`), risking `usize` overflow on 32-bit Android or multi-GB OOM abort.
6. **`from_dto` / `clip_from_dto` (`rust/gpen-ffi/src/selection.rs:63-92`):** Does not validate `d.data.len() == (d.w as usize).checked_mul(d.h as usize)` (or `* 4` for `ClipDto`) before indexing `m.data[...]` in `selection.rs`.

---

### `BUG-STORAGE-01` — Incomplete, write-only `PagePersistence` & swallowed I/O errors
* **Files:** `rust/gpen-storage/src/lib.rs:148-203, 233-396` and `rust/gpen-format/src/lib.rs:6-17`
* **Problems:**
  1. **Write-only tiles (no `load` or PNG decoder):** `PagePersistence` writes `docs/{doc}/tiles/{key}.png`, but there is **no `PagePersistence::load`** and **no `decode_tile_png`** anywhere in `gpen-storage` or `gpen-format` (including the `NEW-01`/`BUG-18` dimension/bomb checks). Saved tiles cannot be loaded back!
  2. **Missing queue-time tile snapshots (`DESIGN.md:889` regression):** `PagePersistence` only records `pending: Vec<String>` keys and reads `grid.tile_bytes(tx, ty)` later at `save_now()` time, instead of snapshotting tile bytes when queued so asynchronous/debounced background saves remain race-free while the artist keeps drawing.
  3. **No `LocalFsStore`:** Only `MemoryStore` exists in `gpen-storage`. Nothing persists to disk.
  4. **Silent error dropping:** `LibraryStore::save_book`, `TemplateStore::save`, `CellTemplateStore::save`, and `StampStore::save` ignore `store.write(...)` `Result`s via `let _ = ...` and still mutate `index.json`, risking index entries pointing to missing/corrupt files on disk-full errors.
  5. **`encode_tile_png` panics (`gpen-format/src/lib.rs:12-14`):** Uses `.expect(...)` instead of returning `Result<Vec<u8>, FormatError>` when `size == 0` or `rgba.len() != (size * size * 4) as usize`.

---

### `BUG-RUST-04` — Minor `selection.rs` precision & coordinate-packing edge cases
* **Files:** `rust/gpen-core/src/selection.rs:52, 521, 613` and `flutter/lib/selection.dart:103-105`
* **Problems:**
  1. `blit_pixel` (`selection.rs:521`) and `paste_clip` (`selection.rs:613`) threshold `if a > 0.004`, which drops valid pixels with `alpha == 1` (`1 / 255.0 = 0.0039215 < 0.004`), whereas `deposit` uses `0.001` (or `src[i + 3] > 0`).
  2. `edges_of` packs `(px & 0xffff) << 16 | (py & 0xffff)` as `u32`, and Dart `maskEdgeOffsets` unpacks unsigned `& 0xffff`. If a mask ever has negative `ox`/`oy` (or coords ≥ 65,536), `-1` unpacks in Dart as `+65535`. Either unpack signed 16-bit `(e >> 16).toSigned(16)` in Dart or return a flat `Int32List` `[x0, y0, x1, y1, ...]`.

---

## 4. P1 — Flutter Canvas, Gesture & UI/UX Issues in Current Code

### `UX-01` — Broken rotated zoom, wrong rotation pivot, and missing desktop/coordinate transforms in `CanvasViewport`
* **Files:** `flutter/lib/viewport.dart:24-48` and `flutter/lib/main.dart:81-88, 132-134`
* **Problems:**
  1. **Pinch-zoom jumps wildly whenever `vp.rotation != 0`:** `_SheetPainter` applies `translate(offsetX, offsetY) → rotate(rotation) → scale(scale)`, meaning screen-to-page is $P = \frac{1}{s} R(-\theta)(S - T)$. However, `CanvasViewport.zoomAt` computes `px = (cx - offsetX) / scale` — ignoring `rotation` completely! Any zoom while the canvas is rotated teleports the page away from the pinch focal point.
  2. **Two-finger rotation pivots around page `(0,0)` instead of the fingers' focal center:** `vp.rotateBy(s.rotation - _lastRot)` increments `rotation` without adjusting `(offsetX, offsetY)` around `s.localFocalPoint`, swinging the canvas out of the viewport when twisting fingers near the center or bottom-right.
  3. **No `screenToPage` / `pageToScreen` methods:** There is no inverse transform helper to convert `PointerEvent.localPosition` into page coordinates `(0..1600, 0..2200)` for drawing, hit-testing cells/balloons, or magic-wand selection.
  4. **No desktop mouse/trackpad/keyboard viewport controls:** `Listener` ignores `PointerScrollEvent` (wheel zoom / trackpad pan) and modifier-panning (`Space`+drag, middle-mouse drag, `Alt`+drag).
* **Recommendation:** Store or derive an explicit `Matrix4` (or exact 2D similarity transform `{offsetX, offsetY, scale, rotation}` with `screenToPage(Offset)`, `pageToScreen(Offset)`, `zoomAt(factor, focalScreen)`, and `rotateAt(deltaRadians, focalScreen)` that both preserve `screenToPage(focalScreen)` invariant — add a unit test asserting `zoomAt` + `rotateAt` keep `focalScreen` pinned when `rotation != 0`!).

---

### `UX-02` — Zero palm rejection / stylus-vs-touch separation, 120–240 Hz `setState` rebuilds, and `Stopwatch` timestamp truncation
* **File:** `flutter/lib/main.dart:46-94`
* **Problems:**
  1. **Stylus & mouse pan the viewport instead of drawing:** `GestureDetector(onScaleUpdate: ...)` captures all single-pointer drags regardless of `PointerDeviceKind`, panning the canvas with the stylus and mouse!
  2. **2-finger pinch ink-blob hazard:** When drawing is wired up, a naive `Listener` starts a stroke on finger #1 down before finger #2 lands ~20–50 ms later for a pinch-zoom. Without `PointerDeviceKind` filtering (`stylus` + `mouse` draw; `touch` pans/pinches by default in Stylus-Only mode, or cancels/rolls back an uncommitted <60 ms tap if a second touch pointer arrives), every two-finger pinch leaves stray ink dots on the page.
  3. **Full widget rebuild on every pointer sample:** `_tickLab` calls `setState(() => _lab = s)` on every `onPointerDown` and `onPointerMove` (120–240 Hz on iPad Pro / desktop tablets), rebuilding the `CanvasPane` widget subtree on every input event — violating `DESIGN.md` §2.2.
  4. **Integer millisecond truncation & dropped stylus fields:** `_clock.elapsedMilliseconds.toDouble()` truncates sub-millisecond timestamps (reporting `0.0 ms` gaps for coalesced high-rate samples instead of reading `PointerEvent.timeStamp.inMicroseconds / 1000.0`), and drops `e.pressure` (with normalization when `e.kind == PointerDeviceKind.mouse || e.kind == PointerDeviceKind.touch` → `0.5` sentinel), `e.tilt`, `e.orientation`, `e.buttons`, and `PointerDeviceKind.invertedStylus` (pen eraser end).
* **Recommendation:**
  * Build a dedicated `CanvasInputRouter` (`Listener` on raw pointer events, bypassing Flutter's slow gesture-arena disambiguation delay for `PointerDeviceKind.stylus` so ink starts on frame 0!).
  * Drive both canvas repaints and the Stylus-Lab HUD via `ValueNotifier` / `ChangeNotifier` (`CustomPainter(repaint: ...)` and `ValueListenableBuilder`), achieving **zero `setState` calls during active strokes**.

---

### `UX-03` — Broken polygon closure, ignored border styles/colors, wrong `CellEditView` frame, and invisible marching ants
* **Files:**
  * `flutter/lib/cells.dart:124-144, 207-320`
  * `flutter/lib/raster_pane.dart:28-39`
  * `flutter/lib/selection.dart:112-132`
  * `rust/gpen-ffi/src/cells.rs:46-51, 116-124`
* **Problems:**
  1. **Every cell border is missing its closing 4th edge (`PointMode.polygon` bug):** `shape_polygon` in Rust returns **4 vertices** `[TL, TR, BR, BL]` for a `Rect` (and $N$ unclosed vertices for `Ellipse`, `Polygon`, and `build_repeat_cell`). `CellOutlinePainter` (`cells.dart:133`) and `CellEditPainter` (`cells.dart:315`) draw them with `canvas.drawPoints(PointMode.polygon, line, paint)`, which draws $N-1$ open segments and **never closes `line.last → line.first`**! Every rectangular panel is missing its left border!
     * *Fix:* Build a `ui.Path()..addPolygon(line, true)` (closed for solid/dashed/calligraphy/jagged closed loops) and call `canvas.drawPath(path, paint)`.
  2. **`BorderStyle.none`, `BorderStyle.dashed`, and border `color` are ignored:**
     * `BorderStyle::None` and `BorderStyle::Dashed` return `[poly]` from Rust `border_polylines`, and `CellOutlinePainter` strokes both as solid black! (`None` must not stroke; `Dashed` must dash along the path.)
     * `CellBorderDto` (`rust/gpen-ffi/src/cells.rs:46-51`) omitted `color` and hardcoded `#101014`, breaking colored panel borders.
  3. **`CellEditView` draws the wrong clip outline & cannot draw ink:**
     * `CellEditView` (`cells.dart:234-239, 318`) draws a black dashed rectangle around the *entire widget bounds* `(0, 0, maxWidth, maxHeight)` instead of stroking the edited cell's actual shape (`pageToCanvas(cell.shape)`) in mid-grey `#8a8f98` while compensating viewport pan/zoom so the cell's shape frame stays screen-fixed (`DESIGN.md` §3.1 & §11 line 914).
     * `CellEditView` has no raster surface/stroke routing and is not connected to `Cell.transform`.
     * Its `'Done'` button (`cells.dart:260-279`) is ~28 px tall (`Padding(horizontal: 12, vertical: 6)`), lacks `SafeArea` (collides with iPad status bar / notch), has no keyboard focus / `Escape` binding, and lacks `Semantics(button: true)` — violating `DESIGN.md` §6.26 (`≥44×44` touch targets + safe areas + a11y).
  4. **`AntsPainter` is invisible over dark ink and ignores zoom scale:**
     * `AntsPainter` (`selection.dart:113, 123-125`) draws `1×1` page-pixel `Color(0xFF000000)` black dots with no white halo and no `1 / vp.scale` sizing. Over GutterPen's default `#101014` black pen ink, black ants are invisible, and at zoomed-out page views `1×1` page-space pixels disappear via subpixel sampling.
     * *Fix:* Match `DESIGN.md` §6.37c/§6.38: draw a white halo pass + animated high-contrast blue (`#3B82F6`) pass sized in screen pixels (`strokeWidth = 1.5 / vp.scale`).
  5. **`RasterPainter` (`raster_pane.dart:28-39`) lacks viewport transform, cell/gap clipping, and crisp zoom filtering:** It paints tiles at raw page offsets with no `CanvasViewport` transform, no `clipOverlying` cell union clip, no `offsetPolygon(cellGap)` front-to-back cell-canvas exclusion clip, and default `FilterQuality.none` at all scales.

---

### `UX-04` — Mutable state side-effect inside `LayoutBuilder.builder` & wrong initial fit mode
* **Files:** `flutter/lib/main.dart:64-66` and `flutter/lib/viewport.dart:40-48`
* **Problem:**
  1. `if (vp.scale == 1 && vp.offsetX == 0 && vp.offsetY == 0) { vp.fit(...); }` mutates controller state directly inside `build()`, does not respond to window/orientation resizes once `scale != 1`, and produces negative `(vw - 40) / w` before clamping when constraints are momentarily `< 40 px`.
  2. `vp.fit(...)` fits the entire page height (`min(fitW, fitH)`), contradicting both its own comment (`// full-width fit on first layout`) and `DESIGN.md` §6.29 (which specifies **Fit Width, top-aligned** as the default open & orientation-change view, alongside explicit `Fit W`, `Fit H`, `−`, `10%–800%`, and `+` controls).

---

## 5. P2 — Unbuilt Application UI/UX & Engine Subsystems (Parity Checklist)

To actually replace the TypeScript app, the following features from `SPEC.md`, `ARCHITECTURE_PLAN.md`, and `DESIGN.md` still need to be implemented and wired together:

### A. Rust Engine, Format, Export & Storage Gaps
- [ ] **Unified Document State & Undo/Redo (`gpen-core::doc`):**
  - [ ] Port `History` (raster per-tile before-images + deterministic stroke-replay redo, `final_tip = false` live parity, `onUndo`/`onRedo` selection-mask sync per `BUG-09`, bounded depth).
  - [ ] Port `commitVector` / `undoVector` / `redoVector` (800 ms same-label gesture merge window, cap 80, mode-aware dispatch).
  - [ ] LRU surface memory cap (`PERF-03`: evict inactive page/cell `TileGrid`s after flushing dirty tiles).
- [ ] **Formats & Tool Packs (`gpen-format`):**
  - [ ] Straight-alpha PNG decoder with `NEW-01`/`BUG-18` security bounds (`IHDR` validation, `maxDim` check before alloc, pre-bounded inflate, non-RGBA stamp fallback).
  - [ ] Deterministic canonical JSON serializer + `.gpen` book ZIP reader/writer (`docs/format-v0.md`).
  - [ ] `.gtoolkit` brush pack manifest validator (`SEC-04`: `isFinite` checks, reject `core` / `core.*` collisions) + `bounded_unzip` (≤500 entries, ≤32 MB pack / ≤256 MB book).
- [ ] **Exporters (`gpen-export`, currently empty 2-line stub):**
  - [ ] Headless page compositor matching screen render order (paper → union-clipped page raster → z-ordered cell canvases with `offsetPolygon(cellGap)` exclusion clips + behind-cell separation lines → cell borders → topmost balloons/tails/parented lettering, respecting `containInCell`).
  - [ ] PNG page export, CBZ book export, PDF book export (72/150/300 DPI over 300 BASE_DPI, JPEG quality tiers, `onProgress(done, total)` stream), Webtoon 1080 px vertical strip export (with tall-book downscale cap), and full-library Backup ZIP (excluding `storage/config.json` credentials).
- [ ] **Storage Backends (`gpen-storage`):**
  - [ ] `LocalFsStore` (atomic temp-file + rename writes on Linux/macOS/Windows/Android/iOS app-documents directory) + `PagePersistence::load`.
  - [ ] Debounced `AutosaveActor` (queue-time tile snapshots, never-clobber-on-empty-restore, lifecycle flush on app pause/exit/route-leave per `BUG-16` / `NEW-05`).
  - [ ] `WebDavStore` (native Rust HTTP — no browser CORS proxy needed!), `SftpStore` (with durable + in-memory fallback TOFU `KnownHostsStore` per `SEC-03`), and `GDriveStore` (OAuth with constant-time `state` CSRF nonce per `SEC-05` and query escaping + `upload/drive/v3` multipart endpoint per `BUG-02`).

### B. Flutter UI/UX Shell & Comic Authoring Workflows
- [ ] **Routes & Centered Layout Shell (`DESIGN.md` §6.26–§6.30):**
  - [ ] **Bookshelf screen:** Book grid (`max-width: 1200`), create book with first-page template picker, cover thumbnails (downsampled directly from tiles per `PERF-01`), keyboard-operable cards, always-visible delete button on touch (`≥44×44` hit targets), links to Storage & Settings.
  - [ ] **Centered Editor shell:** `max-width: 1500` centered layout where full-height Left Sidebar, Topbar, and slim Bottom Bar wrap around the drawing canvas; portrait/narrow `<64rem` responsive mode with slide-over sidebar (`z-index` below bars) and topbar overflow menu; `SafeArea` insets on all edges.
  - [ ] **Whole-app ⟳ Rotation (§6.27):** `RotatedBox` / 90° layout lock following tablet portrait orientation automatically on touch devices + manual `⟳` toggle on desktop, with exact pointer coordinate mapping (`BUG-01`).
- [ ] **Left Sidebar & Tool Palette (§6.30–§6.38d):**
  - [ ] Scrollable Pages + Drawings list (`Page N` with `＋` add-cell shape/template popup & 450 ms long-press page-template popup; child `cell 1..k` rows with `⧉` duplicate & `−` delete, single-click navigate + select + center in Cells mode, double-click enter Cell Edit mode, `openSeq` race guard).
  - [ ] Bottom collapsible **Tools Accordion** containing mode switches (`Draw`, `Cells`, `Custom cell…`, `Letter`, `Select`), 12-tool GIMP-style square **Icon Grid** (`34px` desktop / `44px+` coarse, active ring + bold non-color state cue), right-edge slide-out `ToolOptionsPanel` + 450 ms long-press roomy tool settings popup, `StampEditor` modal (`160×160` CSS checkerboard, brush filter, auto-trim), and `.gtoolkit` pack import/export.
  - [ ] Custom tool-icon mouse cursors on desktop (`core.magic` uses normal arrow cursor per §6.38b).
- [ ] **Slim Bottom Bar (§6.29, §6.30):**
  - [ ] `Undo`, `Redo`, separator, `Fit W`, `Fit H`, `−`, `10%–800%` zoom dropdown, `+`.
- [ ] **Cells Designer & Custom Cell Builder (§6.31–§6.38g):**
  - [ ] Touch- and mouse-unified cell select/move/corner-resize/vertex-drag/freehand-draw gestures, clamped to 4% page content margins.
  - [ ] Multi-use blue knob (angular drag = shape rotate with `Shift` 15° snap; radial drag = scale 0.1–10×; `Alt`+drag = cell-view rotate; 450 ms long-press = `CellOutlinePopup` with Small[5]/Medium[15]/Thick[20] presets, custom width, color, style, `texture` jitter toggle, saved segment template replace, and `Draw new…` replace mode).
  - [ ] Z-order `⤒ Front` / `⤓ Back` + `cellGap` (`0–32`, library default `10`) overlap clipping and behind-cell parallel separation line.
  - [ ] **Custom Cell Builder modal:** `390×180` multi-stroke sketch canvas (pen-lift gated, latest stroke full ink, earlier strokes faint), Rect/Ellipse/Polygon + Triangle/Trapezoid presets, repeats, `edges` (`all four` vs `top only`), `rot` (`0/90/180/270`), and custom template save/load.
- [ ] **Magic Select & Selection Effects (§6.37–§6.38b):**
  - [ ] One-finger touch & mouse/pen wand tap in Draw mode (yielding cleanly in Cells/Letter modes per §6.38c), status-line feedback, white-halo + animated blue marching ants, floating `#selection-bar` (`grow`, `shrink`, real color picker `recolor`, `invert`, `flip H/V`, `rotate 90°`, `stretch X/Y`, `clear`), rectangle select mode, and cross-surface `Ctrl+C/X/V` + `Delete` + `Escape`.
- [ ] **Lettering, Parented Captions & Bubble-Edit View (§6.38h–§6.38i + Dec 8 batches):**
  - [ ] Tap-any-bubble in any mode jumps to Letter mode and starts dragging in the same gesture (mouse, pen, and touch).
  - [ ] Balloon move, corner-resize (area-ratio font & child scaling), rotate handle, and tail anchor drag (`pointed`, `rounded`, `thought`, `shout`); `Opaque` / `Transparent` fill; `containInCell` clip.
  - [ ] Parented `TextObject` captions (`+ Text` onto selected bubble auto-sizes & clamps via `clampTextInsideBubble`; drag-out detaches; drop-in parents).
  - [ ] **Bubble-Edit View** on double-click / long-press of balloon body (`Fit to bubble`, `Text…` font/color/justify popup, `Done` / `Escape` restoring prior page viewport) + inline text editor overlay.
- [ ] **Preferences, Shortcuts & Export Modal (§6.29, §6.35, §6.38):**
  - [ ] Tabbed Settings screen (`User defaults` / `Book overrides` / `Shortcuts & Cell Gap`) with conflict-checked key rebinding and `Escape` modal dismissal (`BUG-12`/`NEW-04` single-closer stack).
  - [ ] Export dialog with synchronous re-entry lock (`§6.35`), in-dialog progress text (`"Exporting PDF — page 3/12…"`), disabled buttons during export, storage target selector, and native Save/Share sheet integration.

---

## 6. Recommended Execution Plan (Next Steps in Order)

1. **Step 1 — Fix Native FFI Build & Real-Library Integration Test (`BUG-FFI-01`):**
   * Add `crate-type = ["cdylib", "staticlib", "rlib"]` to `rust/gpen-ffi/Cargo.toml`, wire Cargokit into `flutter/linux` + `flutter/android` (+ Apple/Windows templates), initialize `await RustLib.init()` in `flutter/lib/main.dart`, and add a real FFI smoke test under `flutter/integration_test/` so mocked Dart tests can never hide linkage failures again.
2. **Step 2 — Unify Rust Surface State, Fix Undo Panic & Stabilizer (`BUG-FFI-02`, `BUG-RUST-01..04`, `BUG-STORAGE-01`):**
   * Implement `LocalFsStore`, `decode_tile_png`, `PagePersistence::load` (with queue-time snapshots), and `gpen-core::doc` (`History` + vector command stack + `SurfaceRegistry` with LRU eviction).
   * Fix the `TileGrid::restore_tiles` 0-byte unallocated-tile panic (`BUG-RUST-03a`) and all 6 FFI boundary panic guards (`BUG-RUST-03b..g`), keep `Stabilizer` alive per stroke session, and expose `surface_flood_fill` + full `ToolConfigDto` / `SampleDto`.
3. **Step 3 — Fix Flutter Tile Upload, Viewport Math & Unified Page Compositor (`BUG-RASTER-01`, `UX-01..04`):**
   * Switch `FfiTileImages` to `ui.decodeImageFromPixels(..., ui.PixelFormat.rgba8888, ...)` directly from `DirtyTile.data`, invalidating & disposing superseded `ui.Image`s on every dirty batch and notifying `CustomPainter(repaint: ...)` with zero `setState`.
   * Fix `CanvasViewport` rotated `zoomAt`, focal-anchored `rotateAt`, `fitWidth`, mouse-wheel zoom, and `screenToPage` / `pageToScreen`.
   * Combine sheet background, cell-clipped page raster, z-ordered cell canvases (with `offsetPolygon` gap exclusion), closed `ui.Path` cell borders (honoring `None`/`Dashed`/color), topmost balloons/lettering, white-halo + blue `AntsPainter`, and selection handles into one coordinated `PageCanvas` with stylus-vs-touch palm rejection.
4. **Step 4 — Build Out the Comic Authoring UI Shell & Exporters (Section 5 Checklist):**
   * Land Bookshelf → Centered Editor Shell (Sidebar + Tool Accordion + Slim View Bar + Slide-out/Long-press Tool Options) → Cell Designer & Custom Cell Sketch Builder → Floating Selection Bar & Stamp Editor → Lettering & Bubble-Edit View → `.gpen`/`.gtoolkit` + PNG/CBZ/PDF/Webtoon exporters + WebDAV/SFTP/Drive storage → Tabbed Settings & Shortcuts.
5. **Step 5 — Parity Verification Before Archiving TypeScript:**
   * Verify all 16 user workflows from `e2e/*.mjs` pass as Flutter integration tests against the real Rust library and verify on-device 60–120 fps stylus latency before moving `apps/`, `packages/`, and `e2e/` to `legacy/`.

---

## 7. Remediation log (2026-12-10 session, branch `review_handoff`)

Gates at time of writing: `cargo test --workspace` green (core 108, ffi 14, storage 9, format 1),
`cargo clippy -D warnings` clean, `flutter analyze` 0 issues, `flutter test` 32/32.
Commits: `f4b45d9` (Phase A), `037c44c` (Phase B), `93bb6fc` (Phase C), `7c0163b` (Phase E-partial).

### Fixed
- **BUG-FFI-02** (split-brain registries / per-stroke grid wipe): new `gpen-ffi::surface` is the
  single owner of persistent `TileGrid`s; `stroke_open(surface, tool_id)` attaches sessions to an
  existing surface (unknown handle → 0); every `sel_*` endpoint operates on the same registry via
  `with_grid`/`with_grid_ro`; Dart `RasterBackend`/`StrokeController` are surface-backed and
  `end()` closes only the session. Stroke N now sees stroke N−1's pixels; eraser/smudge/fill can
  act on prior ink.
- **BUG-RASTER-01** (frozen tiles + double-FFI PNG): `stroke_push` drains dirty tiles as
  PREMULTIPLIED RGBA; Dart `FfiTileImages.uploadDirty` feeds them straight into
  `ui.decodeImageFromPixels(..., PixelFormat.rgba8888, ...)`, swaps `_loaded[key]`, retires the
  superseded `ui.Image` (disposed one generation later so a mid-paint frame never touches a
  disposed handle) and notifies a `ChangeNotifier` that drives `ListenableBuilder` around
  `CustomPaint` — zero `setState`, no PNG codec on the 120 Hz path. `stroke_tile_png` remains for
  disk/debug only.
- **BUG-RUST-01** (stabilizer reset per batch): `Session.stabilizer` lives for the whole stroke;
  `stabilize_with` applies it incrementally per batch.
- **BUG-RUST-03a** (`restore_tiles` panic): empty before-images return the tile to unallocated
  (`flat[i] = None`) + mark dirty; regression test batches over a fresh grid.
- **BUG-RUST-03b..g** (panic sites): `rotate_mask` returns `None` for non-90/180/270; `cell_offset_polygon`
  uses `chunks_exact`; `shape_polygon` guards <2-point boxes; `point_in_polygon` guards <3 rings;
  `nearest_point_on_polygon` returns `Option`; `cell_clip_mask` caps dims (8192) + `checked_mul`;
  `from_dto`/`clip_from_dto` validate payload lengths before indexing.
- **BUG-RUST-04** (Rust half): blit/paste alpha gate 0.004 → 0.001 so alpha==1 survives.
- **BUG-FFI-01 (partial)**: `gpen-ffi` now declares `crate-type = ["cdylib", "staticlib", "rlib"]`
  (verified: `target/debug/libgpen_ffi.so` builds); `main()` is async and awaits
  `WidgetsFlutterBinding.ensureInitialized()` + `RustLib.init()`; `just ffi-lib` builds the host lib.

### Fixes D–H (this session, all gate-green)

- **D — BUG-STORAGE-01**: `gpen-format` gains fallible `encode_tile_png` (→ `FormatResult`) and
  `decode_tile_png` with NEW-01/BUG-18 bomb bounds (IHDR validated + allocation bounded before
  inflate; only Rgba accepted; `MAX_DIM` ceiling). `gpen-storage`: queue-time tile snapshots
  (`mark_dirty(grid, keys)` captures bytes at queue time), `PagePersistence::load` restores docs
  from PNG tiles, `TileGrid::set_tile`, `LocalFsStore` (atomic temp+rename, recursive list), and
  store writes now propagate errors so `index.json` never references missing files.
- **F — UX-01/04**: `CanvasViewport` gains `screenToPage`/`pageToScreen`, rotation-aware focal-pinned
  `zoomAt`, new `rotateAt` (pivots on screen focal, not page origin), width-bound top-aligned `fit`
  (DESIGN §6.29) with tiny-constraint clamp; main.dart refits on resize until the user transforms and
  never fits sub-120px constraints.
- **G — UX-03**: cell borders stroke as CLOSED `ui.Path`s (the missing last→first edge is back),
  `dashed` support plumbed from `BorderStyle`, `CellEditPainter` takes a color + mid-grey
  screen-fixed `framePolygon` (cell shape) instead of the widget-bounds rect; `AntsPainter` draws a
  white halo + #3B82F6 dashes sized in screen px; `maskEdgeOffsets` unpacks signed 16-bit halves
  (Dart half of BUG-RUST-04).
- **H — BUG-RUST-02 + UX-02 partial**: `ToolSpec.paints` rejects `core.fill`/`core.magic` at
  `stroke_open`; new `surface_flood_fill(FloodFillDto)` endpoint; `ToolConfigDto` overrides
  (color/size/spacing/smoothing/jitter); `SampleDto` carries pointer kind/buttons/tilt; lab readout
  moved to a `ValueNotifier` (no whole-pane rebuild per sample) and lab timestamps are µs-precision.

### Remaining (planned, not yet fixed)
- **BUG-FFI-01 rest**: Cargokit/build-hook bundling per platform runner; the generated io directory
  (`../rust/gpen-ffi/target/release/`) is wrong for the cargo workspace (output is
  `../rust/target/release/`); an `integration_test` that loads the real `libgpen_ffi`.
- **UX-02 rest**: the pointer input router (palm rejection, device-kind gating, pressure sentinel for
  mouse/touch) lands with stroke-input wiring in the authoring shell; `RasterPainter` viewport
  transform + cell clipping.
- **P2 checklist** (§5): history/undo port, authoring UI shell, exporters, storage backends, `.gpen`
  zip container, parity verification before TS archival.
