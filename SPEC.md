# GutterPen SPEC — Migration Target Specification (Phase 1)

> Source of truth: the TypeScript monorepo at `/home/isaiah/dev/gutterpen` at commit `d91b672`
> (240 Vitest unit · 6/6 builds · 355/355 Playwright E2E across 16 specs). This document is the
> functional + mathematical contract the Flutter (Dart) UI and Rust (core engine) migration must
> reproduce **bit-for-bit where the product promises determinism** (brush rendering, undo/redo pixel
> identity, archive serialization) and behavior-for-behavior elsewhere. Every constant below was
> extracted from the live source, not from memory.

---

## 1. Platforms & scope

* Targets: iOS/iPadOS (primary tablet), Android, macOS, Windows, Linux. Dev host: Linux; iOS/macOS
  builds via CI macOS runners / rented Mac + TestFlight (DESIGN.md §8).
* UI: Flutter stable, `CustomPainter` + Impeller-friendly rendering; dirty RGBA tile textures uploaded
  as `ui.Image`; vector chrome (cell borders, balloons, handles, marching ants) drawn as GPU-clipped
  paths; zero widget rebuilds on the active stroke path.
* Core: Rust workspace (input stabilization, dab physics, tile raster, selection, geometry, spatial
  index, history, storage, serialization). FFI: `flutter_rust_bridge` v2 (zero-copy `Uint8List`
  dirty-tile buffers; async calls for autosave/export/thumbnails off the stroke path).
* Non-goals: browser bundle, Electron shell, OPFS/IndexedDB shims (see §14).

## 2. Domain model & schemas (exact)

### 2.1 Spaces & tiles
* Page space: **1600 × 2200 px** default sheet (`PAGE_W`, `PAGE_H`).
* Raster: `TileGrid` of **256 × 256** straight (non-premultiplied) RGBA tiles; cols/rows = ceil(size/256).
  * PERF-04 contract: tiles stored flat, `idx = ty * cols + tx`; `"tx,ty"` string keys exist **only** at
    `takeDirty()` / `endBatch()` / `snapshotTiles()` boundaries (Rust: integer-keyed maps internally,
    string keys only at the serialization seam).
* Working raster is treated as **300 dpi** (`BASE_DPI = 300`); `PT_PER_PX = 72/300`.

### 2.2 Input sample (`StylusSample`)
```
x, y            page-space coords (post-stabilization for rendering)
t               ms timestamp on the PointerEvent timeOrigin
pressure        0..1; 0.5 = "no sensor" sentinel (mouse/finger)
tiltX, tiltY    -90..90, 0 = no tilt hardware
altitudeAngle?  azimuthAngle?  twist?   (platform-dependent)
pointerType     "pen" | "mouse" | "touch" | ""
buttons         PointerEvent.buttons bitfield; barrel = bit 2, pen-eraser-end = bit 32
isPrimary
```
* Pen-eraser-end (button bit 32) routes to the eraser tool mid-stroke; barrel button (bit 2) is the
  rebindable secondary action.

### 2.3 Tool manifest (`ToolSpec`) — tools are data, not code
```
id, name, pack ("core" ships in-app)
renderer: "solid" | "textured" | "eraser" | "fill" | "spray" | "ribbon" | "stamp" | "smudge"
color {r,g,b} (0..255)
baseSize        px radius at full pressure
spacing         px between dabs (fraction of diameter when < 1)
textureJitter?  0..1 per-dab skip probability (grain)
dynamics {
  size: [min,max]        multiplier on baseSize
  opacity: [min,max]
  velocityTaper?: [startPxPerMs, minMultiplier]
}
smoothing?      0..0.95 streamline default
fillTolerance?, fillContiguous?
spray? {flow, density}   ribbon? {ratio}   stamp? {assetId?}
```
* `sizeFor(spec, pressure, v)`: `p = clamp(pressure==0.5 ? 0.5 : pressure)`; `m = smin + (smax-smin)*p`;
  with taper: `over = min(1,(v-start)/start); m = max(minMult, m * (1 - 0.5*over))`.
* `opacityFor`: `omin + (omax-omin)*clamp(pressure,0,1)`.
* Core tools (12): `core.pen`(solid) `core.pencil`(textured) `core.brush`(solid) `core.eraser`(eraser)
  `core.fill`(fill) `core.pastel`(textured) `core.chalk`(textured) `core.flatbrush`(ribbon)
  `core.airbrush`(spray) `core.stamp`(stamp) `core.smudge`(smudge) `core.magic`(select-wand; produces
### 2.4 Cells (comic panels) — first-class vector
```
id, shape: {kind:"rect"|"ellipse"|"polygon"|"freehand", points: Pt[]}
border {style:"solid"|"dashed"|"calligraphy"|"jagged"|"none", width px, color rgb, texture: bool}
transform {x, y, scale, rotation}   cell-canvas view: q = s·R(θ)·(p − t)
canvasDocId, clipOverlying: bool
```
* Page content margin: **4%** of min(pageW, pageH) (`PAGE_MARGIN_FRAC = 0.04`; 64 px on stock sheet);
  cell shapes clamp inside it.
* Stock page templates: `blank`, `single`, `grid-2` (stacked), `grid-3x3`, `4koma` (vertical),
  `manga-4` (dynamic). Custom repeat-segment cells: `buildRepeatCell(spec)` tiles a saved segment
  (edges selector: all/top-only) at N×M repeats.
* `cellGap` (library setting, default **10**): behind-cell separation line; the gap line uses the
  BEHIND cell's border width+color; a borderless behind cell draws none (gap removable).

### 2.5 Book / page / objects
```
BookMeta {id, title, rtl, coverPageId, updatedAt}
BookFile  {meta, pageOrder: string[], pages: Record<pageId, PageVector>}
PageVector{id, background:{kind:"template",templateId}, cells: Cell[], objects: TopObject[]}
BalloonObject {kind:"balloon", shape:"ellipse"|"rect", x,y,w,h, rotation,
  fill {mode:"opaque"|"transparent", color, opacity?}, containInCell: bool,
  tail {anchor: Pt, style:"pointed"|"rounded"|"thought"|"shout", curvature, width},
  text?: LetteringStyle}
TextObject  {kind:"text", x,y,w,h, rotation, containInCell,
  parent?: {id, dx, dy},          // child lives in the balloon's UNROTATED frame
  text: LetteringStyle}
LetteringStyle {content, fontFamily, fontSize, color, bold, allCaps, smallCaps,
  align:"left"|"center"|"right", outline?: rgb, outlineWidth, autoFit: bool}
```
* Lettering layout math (golden-test exact): line height `lh = size*1.15`; first baseline
  `y = box.y + (box.h - lines*lh)/2 + size*0.82`; wrap at box width; `autoFit` shrinks the font via
  `fitFontSize` until the wrapped block fits (balloon inner box = `0.84·w × 0.78·h`, centered).
* Child-text lock: parented text boxes clamp inside the balloon inner box (shrink + clamp `dx,dy`) at
  commit and on corner-resize; dragging clear of the bubble **detaches** (free position frozen from
  the world frame). Caption creation measures text (`measureTextBlock`) — boxes never start oversized.
* Lettering presets: `Plain`, `Inked`, `SFX`, `Outline`.

### 2.6 Selection, stamps, templates
```
SelMask  {w, h, data: Uint8Array}            // per-pixel membership
Fuzzy select: tolerance (channel-sum, default 48), gap-bridge (default 6 px),
  inkAlpha (default 20); bounded gap-bridging wavefront (per-branch distances,
  no global idle reset — BUG-04)
Morphology: growMask/shrinkMask with explicit shift-clip (>= 0 always) + page clamp
Transforms: extract/erase/recolor/invert/flip/rotate/stretch (mask + pixels)
StampMask {width, height, data RGBA row-major}
CellTemplate {id, name, spec}   (repeat-segment specs, user library)
```

## 3. Input pipeline & gestures

* Normalization: raw pointer/coalesced samples → `StylusSample` (pressure sentinel 0.5 for
  sensor-less devices; velocity-taper fallback for finger/mouse).
* Streamline stabilizer: exponential smoothing, speed-adaptive:
  `follow = min(1, (1 - amount) + dist * 0.02)`; `pos += delta * follow`; `amount` 0 = passthrough,
  0.9 = heavy straightening. One state per active pointer; original pressure/t kept, x/y replaced.
* Palm rejection: touch ignored while pen is primary; multi-touch reserved for pan/pinch/rotate.
* Gesture contract (locked by E2E): tap = select · double-click = inline edit (caption/free text) or
  balloon-edit view (balloon body) · long-press 450 ms = context (knob → cell-outline popup;
  Add-page → page-template popup; bubble → bubble-edit view; tool button → tool settings) ·
  bubble tap in Draw mode jumps to Letter mode with the gesture in hand · multi-use cell knob:
  radial drag = grow, horizontal drag = rotate about center · Ctrl+=/Ctrl+- scale selected lettering ·
  pinch on a selected text scales its font (follow-up parity item).
* Shortcuts rebindable library-wide (`shortcuts.json`), conflicts rejected at capture time.

## 4. Raster engine (Rust)

* Blend math (bit-identical requirement; locked by `tileGrid.test.ts`):
  paint: `na = a + da*(1-a)`; `out_c = round((src_c*a + dst_c*da*(1-a)) / (na || 1))`;
  `out_a = round(na*255)`. eraser (destination-out): `out_a = round(da*(1-a)*255)`, rgb kept.
  `da = storedAlpha/255`. All writes clamp via u8 semantics; tiles allocated lazily on first touch.
* Dab stamping: soft round dabs, 1 px antialiased rim (`edge = min(1,(r-d)/max(0.9, r*0.35))`),
  core full; stroke = dab sequence at `spacing` intervals with pressure/velocity dynamics; deterministic
  hash `hash01(x,y,seed)` for grain/jitter (redo-safe: same inputs → same pixels).
* Renderers: solid (plain dab), textured (per-dab skip by `textureJitter` + uneven deposit
  `a *= 0.6+0.4*n`), spray (flow/density disk samples), ribbon (flat brush `ratio`), stamp (mask blit
  scaled to dab, mask colors modulated), smudge (drag samples existing pixels along the stroke),
  fill (scanline flood).
* floodFill: 4-connected scanline, per-channel tolerance (default 32), contiguous or global, optional
  region clip (cell binding: fill never crosses the cell boundary).
* Dirty tiles: per-tile before-images (`beginBatch`/`endBatch`) for undo; stroke-replay redo.
## 5. Vector geometry (Rust)

* Cell borders: `solid` / `dashed` / `calligraphy` (nib angle) / `jagged` (deterministic texture
  jitter) / `none`; drawn as stroked polygons with round joins.
* Z-order & overlap: cells paint in order; `clipOverlying` cells clip what's above; the behind-cell
  **gap line** (`offsetPolygon` even-odd separation, width = `cellGap`) uses the behind cell's border
  width+color; borderless behind ⇒ no line.
* Cell-canvas edit view: zoomed transform `q = s·R(θ)·(p − t)`; clip outline stays FIXED on screen
  (view counter-scales); alt-drag pans the cell view, alt-wheel zooms; rotation persists per cell.
* Balloons: ellipse/rect bodies; tails `pointed` (straight), `rounded` (curved), `thought` (bubble
  chain), `shout` (jagged star) — rounded/shout must be non-self-intersecting (BUG-10); tails drawn in
  page space (no double rotation); `containInCell` clips the balloon to the center cell (center-based
  clip, stack-balanced ctx save/restore — BUG-03).
* Hit-testing & dirty queries: spatial index (quadtree/R-tree) replacing the TS linear scans.
* Page rotation: whole-app 90° rotation with coordinate un-rotation at every pointer site
  (`canvasLocalPoint` parity — BUG-01).

## 6. Compositing, rendering & performance contracts

* Paint order: page raster → cells (borders + canvases through clips) → top objects (balloons, tails,
  lettering) → selection chrome (marching ants) → handles.
* Demand-driven frames (PERF-02): no perpetual rAF; schedule one frame on input, view change, model
  dirty (raster or vector), resize, visibility change; marching-ants timer (≈90 ms) only while a
  selection is live. Rust/Flutter equivalent: dirty-region invalidation + vsync-aligned repaints.
* Lettering layout memoized (bounded LRU ≈128) keyed by style+box; measurement off the paint ctx.
* Thumbnails (PERF-01): per-page revision counter; redraw only that page's thumb; downsample straight
  from live tiles (nearest-neighbour, no full-page temp buffer).
* Memory budgets (PERF-03): LRU cap on open surfaces (≈8), exempting the active page + its cells;
  evicted surfaces flush dirty tiles then evict GPU/canvas backing stores.
* Frame budget: <8 ms/frame at 120 Hz on active strokes; input-to-pixel < 1 frame; zero per-pixel
  allocation in stamping (PERF-04).

## 7. History / undo-redo

* Raster: per-tile before-images (batch) + deterministic stroke replay for redo; selection mask synced
  on undo/redo (BUG-09).
* Vector: scene JSON snapshots (`before`/`after`), merged when same page+label within **800 ms**
  (drag/slider = one step), capped at **80** entries per direction.
* Migration note: unify into one command stack in Rust (raster tile-diff commands + vector scene
  commands share undo/redo ordering); parity tests assert identical undo sequences to the TS app.

## 8. Persistence & storage

* Autosave: debounced **700 ms**; dirty tiles snapshotted at QUEUE time (crash-safe); never-clobber
  rule: a loaded empty surface never seeds a save over stored data; unmount `saveAll()` flushed and
  awaited before any reopen (module-scoped `lastFlush` — NEW-05/BUG-16).
* Stores: Local FS; WebDAV (desktop loopback proxy for CORS — replaced natively by Rust HTTP client);
  Google Drive (OAuth with `state` CSRF nonce — SEC-05); SFTP with **TOFU** host-key pinning
  (known-hosts file under userData, in-memory fallback, no /tmp — SEC-03).
* Library index: key-value tree (`LibraryStore`); backup ZIP includes library+books+docs and
  EXCLUDES credentials.
## 9. File formats & export (Rust serialization)

* `.gpen` v1 (docs/format-v0.md): ZIP container — `manifest.json` (book meta + page order),
  `pages/<id>.json` (PageVector, deterministic key order via `packages/format` stable serializer),
  `docs/<docId>/` tile PNGs (straight alpha). Round-trip must be byte-stable for unchanged content.
* `.gtoolkit` brush packs: manifest compiler + bounded ZIP import/export; reserved pack/tool IDs
  ("core" reserved — SEC-04); proto-safe asset names.
* PNG codec: lossless straight-alpha `pngStraight` with chunk/IHDR/dimension bounds
  (`maxDim` default 4096), IDAT-before-IHDR rejection, pre-bounded inflate (no zlib bombs), and a
  documented fallback path for RGB/grayscale/palette stamps (BUG-18/NEW-01).
* Exports: PNG page (scale × mime, JPEG quality tiers high 0.92 / medium 0.75 / low 0.55); PDF at
  72/150/300 dpi (scale = dpi/BASE_DPI, physical size constant) with progress callback; CBZ (one PNG
  entry per page, ordered names); Webtoon strip (width **1080**, long-book downscale cap);
  full-library backup ZIP (credentials excluded).
* Bounded unzip everywhere: ≤ **500** entries, ≤ **256 MB** expanded, before any allocation (SEC-04).

## 10. Security invariants (carry forward, SEC-01..05)

1. Static/file server: traversal-proof path resolution; 400 on malformed %-encoding.
2. Desktop/webview sandbox + URL-origin guards on navigation/window-open/IPC; request validation.
3. SFTP: TOFU host-key pinning with durable known-hosts store; memory-only fallback.
4. Archive/zip bombs: entry-count + expanded-byte caps; reserved IDs; proto-safe names.
5. Google Drive: OAuth `state` CSRF nonce; backslash-first query escaping.
Plus: PNG dimension/inflate bounds (§9); no credentials in backups or logs.

## 11. Parity & verification plan (hooks for Phase 2)

* Rust `cargo test`: port all 240 Vitest assertions — dab/render math (bit-identical buffers),
  stabilizer, floodFill, selection morphology/bounds, cell clip/gap/offsetPolygon geometry, lettering
  wrap/fit baselines, tile-diff undo pixel identity, stable serialization, zip/PNG/SFTP security.
* Flutter `flutter test` + integration: the 16 E2E user flows (bookshelf → draw → cells → custom cell
  → magic select → lettering → bubble view → export → storage sync → crash/unmount recovery),
  gesture contract (§3), rotation/orientation, a11y semantics.
* Cross-app fixture compatibility: `.gpen`/`.gtoolkit` written by Rust must open in the retired TS app
  (and vice versa) during parity windows; golden PNGs shared via fixtures dir.
* Performance gates: frame-time and memory budgets of §6 measured on-device (iPad primary).

## 12. Edge cases & invariants checklist

* pressure sentinel 0.5 passes as mid-pressure; pen-eraser-end (bit 32) mid-stroke tool swap.
* Empty-surface never seeds a save; unmount save awaited before reopen; hash-nav flushes unsaved ink.
* Selection mask survives undo/redo; rotate swaps mask dims and restores on undo.
* Contain-in-cell clip is stack-balanced across multiple balloons (BUG-03/03b).
* Gap line removable via borderless behind cell; gap=0 = shared border (no offset line).
* Bubble child text: parented ⇄ free transitions keep world position; delete parent deletes child in
  one undo step and restores both together.
* Idle frame count ≈ 0 without selection ants (PERF-02 lock).
* Zoom/rotate keeps anchored centers (cell view, balloon corners, caption frame).

## 13. Dropped web-specific workarounds (do not migrate)

React/Vite DOM shell; OPFS/IndexedDB shims (native FS instead); CSS `#root.rotated` 90° transform hack
(native orientation); SVG data-URI cursor workarounds (native cursors); Electron loopback HTTP server
+ CORS WebDAV proxy (Rust HTTP client); `fflate`/`pdf-lib` JS libs (Rust crates); `createImageBitmap`
fallbacks (Flutter image codecs); debug E2E scratch scripts (`e2e/debug-*.mjs`).

---

**Phase 1 gate:** this SPEC.md is the audit deliverable. Per `migration_handoff.md`, execution stops
here until the user explicitly approves moving to **Phase 2** (architecture plan →
`ARCHITECTURE_PLAN.md`), which then pauses again before Phase 3 implementation.
  a `SelMask`, not ink).