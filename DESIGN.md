# GutterPen — Design & Plan

Cross-platform comic drawing app. Target platforms: **iPadOS tablets, Android tablets, modern browsers, and desktop** (web app in a native wrapper). First build/test target is always **the browser, locally**; iPad comes later (no local Mac — plan is to rent one for builds/signing when needed).

> This document is the living plan. Keep it, the tutorials under `docs/`, and the tests **updated with every change** — see `AGENTS.md`.

---

## 1. Vision

A comic artist opens GutterPen, sees a **bookshelf**, opens a **book**, and draws pages: blank or started from a **template of pre-drawn cells (panels)**. Cells are first-class objects — designable, resizable, reshaped, edited in their own zoomed canvas, and everything drawn on a page can be clipped to them. Balloons, captions, and lettering sit on top. Tools (pens, pencils, pastels, chalk, brushes, stamps, airbrush) ship as **tool packs**, and users can make their own packs, stamps, and textures. No account required; an optional GutterPen account (future server project) adds sharing, read-links, discovery, and backup.

Guiding principles:
- **Offline-first.** A complete app with zero network and zero account.
- **Web core everywhere.** One TypeScript codebase; native layers are thin shells + capability plugins.
- **Stylus-grade input.** Pressure everywhere; tilt/azimuth/coalescing/hover where the platform allows.
- **Extensible by design.** Tools, templates, and storage backends are plugins/registries from day one.

---

## 2. Platform & framework decision

**Decision (2026-12-06): Web core (TypeScript + Vite monorepo), custom canvas engine, React UI shell, Capacitor for iPad/Android, Electron for desktop.**

### 2.1 Why not the alternatives

| Option | Verdict | Why |
|---|---|---|
| **Flutter** | ❌ | Strong canvas, but its web target is the weakest (bad fit: browser is our primary dev/test target), stylus APIs are thinner than Web Pointer Events (no coalesced/predicted samples, limited tilt), and desktop is awkward. Tool-pack/plugin story would be custom. |
| **React Native + Skia** | ❌ | Great mobile perf, but "web" is a second, separate rendering stack (`react-native-web` does not give us Skia). Two engines to keep in sync. |
| **Pure PWA only** | ❌ (as the end state) | Fine for dev and for reading shared links, but app-store presence, file-provider integration (iCloud), and stylus-friendly fullscreen kiosk behavior need native shells. PWA stays as a free bonus channel. |
| **Tauri v2 everywhere (desktop+mobile)** | ⚠️ Deferred | One toolchain for all four targets is tempting and Tauri mobile is stable since 2.0 (2024-10). But mobile plugin ecosystem is younger than Capacitor's, plugins need Rust, and we need mature native file/share/pencil plugins soon. Electron gives us Node for SFTP/backup connectors with zero Rust. Revisit desktop → Tauri later if bundle size (~85–150 MB for Electron) becomes a problem. |
| **Excalidraw / tldraw SDK as base** | ❌ | Whiteboard paradigm, licensing friction (tldraw SDK watermark terms), and neither has a real paint/brush engine. We'd outgrow them immediately. Steal ideas, not code. |

### 2.2 The chosen stack

```
┌────────────────────────────────────────────────────────┐
│ UI shell: React + TypeScript (bookshelf, toolbars,     │
│   cell designer, dialogs). NOT on the drawing hot path │
├────────────────────────────────────────────────────────┤
│ Engine: framework-agnostic TS package (@gutterpen/     │
│   engine): scene graph, brush/stamping engine,         │
│   tiled raster, hit-testing, transforms, undo          │
├────────────────────────────────────────────────────────┤
│ Persistence: .gpen format + StorageProvider interface  │
├────────────────────────────────────────────────────────┤
│ Platform adapter (one impl per target):                │
│   web │ capacitor-ios │ capacitor-android │ electron   │
│   → files, share sheet, fonts, storage connectors,     │
│     stylus extras (double-tap/squeeze), updates        │
└────────────────────────────────────────────────────────┘
```

Key technical calls:

- **Language: TypeScript.** All initial testing in the browser matches the user's requirement and keeps one language across every shell (including Electron main process).
- **UI: React.** Biggest ecosystem, best agent/tooling support; UI framework choice is low-risk *because the engine is isolated from it*. (Svelte is a fine later swap.)
- **Rendering: hybrid custom engine.**
  - **Raster layers** (the paint): stamp-based dab engine. Tile the layer bitmap (e.g. 512 px tiles) and composite into the viewport; redraw dirty tiles only. Render path starts on **Canvas2D with OffscreenCanvas workers**, behind a `Renderer` interface so a **WebGL2** path (textured-stamp instancing) can replace it for heavy brushes without touching document semantics.
  - **Vector overlay** (cells, balloons, text, shapes): scene-graph objects with exact paths; used for hit-testing, clipping, and crisp rendering at any zoom.
  - Never re-rasterize vector objects into the paint layer unless the user explicitly flattens (keeps cells editable forever).
- **Monorepo** (`pnpm` workspaces): `packages/engine`, `packages/format`, `packages/ui`, `apps/web`, later `apps/mobile` (Capacitor), `apps/desktop` (Electron).
- **State**: plain classes in the engine + `zustand` for UI store. React re-renders are never allowed to touch per-frame draw code.

### 2.3 Stylus & input capability plan

Input goes through a single **input pipeline** (in `@gutterpen/engine`):
`pointerdown/move/up (touch-action:none, non-passive) → split coalesced samples → per-pointerType filter (stylus-only mode = palm rejection) → smoothing/stabilizer → tool dynamics → dabs`

| Capability | Browser reality (verified Dec 2026) | GutterPen handling |
|---|---|---|
| Pressure | Universal (Pointer Events, Safari 13+/Chrome/Firefox). iOS touch reports constant 0.5 — ignore for fingers. | Core input; fingers use speed-based taper instead. |
| `tiltX/tiltY` | Safari 13+, Chrome 55+, Firefox 59+ | Ribbon/angle brushes. |
| `altitudeAngle`/`azimuthAngle` | **Safari 18.2+**, Chrome, Firefox | Preferred tilt source when present (physically correct for Apple Pencil). |
| `getCoalescedEvents()` / `getPredictedEvents()` | **Safari 18.2+** (Dec 2024), Chrome 58+, FF 59+ | Coalesced for fidelity; predicted for drawn-ahead stroke tip (erase predictions on correction). Degrade: plain events still draw fine. |
| Apple Pencil hover | Safari 16.1+, capable iPads only (M-series etc.) | Capability-probed hover cursor/ghost stamp. |
| Pencil double-tap / squeeze, Pencil Pro barrel roll | **Not in web APIs** — UIKit only | Capacitor native plugin surfaces double-tap/squeeze → swap tool (setting). Graceful absence on web/desktop. |
| Multi-touch pinch/rotate/pan | Universal | Two-finger = viewport gesture, never draws. `pointerType` bookkeeping keeps pen strokes uninterrupted. |
| Palm rejection | No reliable web API | "Stylus only" toggle (filters `pointerType==="touch"` for drawing) + size/speed heuristic; recommend iPadOS "Draw using Apple Pencil Only". |
| Refresh rate | Safari honors ProMotion (rAF up to 120 Hz) | Budget: input-to-pixel ≤ 1 frame; no synchronous work in `pointermove`. |
| **Desktop stylus & graphics tablets** | Wacom/Huion/XP-Pen (pen tablets **and** pen displays), Surface/convertible pens arrive via the OS driver as `pointerType:"pen"` with pressure + tilt in Chrome/Edge/Firefox (all OSes) and Safari (macOS). **Windows: driver must have Windows Ink enabled** (Wacom "Use Windows Ink", Huion/XP-Pen equivalents) or the pen arrives as a mouse with pressure stuck at 0.5. **Linux: reliable on X11/XWayland; native Wayland depends on the compositor *and* browser implementing the `wp_tablet` protocol — Chrome/Firefox are the likely-good paths; verify per-machine in stylus-lab.** Electron = same Chromium behavior as Chrome. | First-class drawing target, identical engine pipeline — desktop is not second-class. stylus-lab prints a driver-remediation hint when pressure is stuck at 0.5. |
| `pointerrawupdate` (unthrottled high-rate input) | Chrome/Edge 77+, Firefox 148+, **not Safari** — and secure context only (https/**localhost**). | Feature-detected: when present, listen on raw events instead of rAF-aligned `pointermove` for lower ink latency (never both for the same pointer — duplicates samples). Handler must stay fast or it backfires. |
| Pen barrel buttons & eraser end | PointerEvent `buttons` bits: barrel = secondary button; pen-eraser-end arrives via driver (bit 32 where supported) | User-configurable mapping: eraser-end ↔ return to previous tool (like desktop apps); barrel → eraser/eyedropper/pan. |
| System cursor over canvas | OS cursor is wrong for drawing | Hide it over the canvas; render brush-tip cursor (brush size/shape) + hover ghost where hover exists. |

**Escape hatch (only if evidence demands it):** if the Chromium Pointer Events path proves insufficient on some desktop (rate/precision), an Electron native module (Wacom ICBT SDK / XInput2 raw reading) can feed the same input-pipeline entry point. Not built unless stylus-lab measurements justify it.

**M0 deliverable is a stylus probe page** (`apps/stylus-lab`): a tiny Vite app that draws with/without coalescing, logs pressure/tilt/hover availability, and measures latency. It becomes our device-test matrix tool forever (we'll open it on real iPads/Androids via TestFlight-bundled build or just Safari).

**Minimum browser floor:** Chrome/Edge/Firefox current, Safari ≥ 16 (core features), full stylus fidelity needs Safari ≥ 18.2 (i.e., recent iPadOS — state this in app store listings).

---

## 3. Document model

```
Library (bookshelf)
└── Book
    ├── metadata (title, author, size/preset, page order, RTL flag)
    ├── Cover (a special Page flagged cover; front, optional back/spine later)
    └── Pages[]
        ├── background: blank | templateId
        ├── PaintLayers[]      (raster: line art, colors, …)
        ├── Cells[]            (vector objects, see below)
        ├── TopObjects[]       (balloons, captions, text, SFX, images)
        └── page-local assets
```

### 3.1 Cells
- A **cell** = a closed vector path + a **cell canvas** (its own raster/vector drawing surface) + a viewport transform `{offset, scale, rotation}` into that canvas.
- **Cell edit mode** (the user's "full size page"): opens the cell canvas full-size; on exit the page shows the transformed, clipped result. Page pinch-zoom/rotate/pan of the *view transform* decides what portion of the drawing is visible through the cell — independent from editing what's drawn.
- **Clip-window outline** (cell edit mode): a grey dashed rectangle/shape shows the cell's visible window inverse-mapped into the canvas (`pageToCanvas(cellShape)`), so the artist sees exactly what will show through the cell and what gets clipped. Pan/zoom in cell edit mode keeps this outline **fixed on screen** while the drawing slides/zooms beneath it (the gesture changes `cell.transform`; the viewport is compensated so the outline is a stable frame) — "change what is shown relative to the cell."
- **Clipping**: drawings under a cell are clipped to it by default (setting, on by default, per cell).
- **Cell designer**:
  - Create on a blank page or select an existing cell (template page or in-progress page) → edit only in cell-edit mode.
  - **Page-bound**: cells live inside the page content area — the page inset by a 4% margin (`PAGE_MARGIN_FRAC`, engine `pageContentBounds`/`clampShapeToBox`/`clampPointToBox`). Move drags translate the cell but stop at the margins; resize corners and vertex drags clamp to the content box; freehand cells drawn in the margin band get pulled back to it. Stock templates already sit inside the box (unit-tested). Bleed/full-bleed panels are a future page-preset concern (§10.10), not the default.
  - **Segment-stamp builder** (Repeat cell… in the cells toolbar): draw ONE segment in a small window, pick a shape (rect / ellipse / polygon), set repeats (rect: tiles across the sides; ellipse: curve repeats around the circumference; polygon: tiles along each of N sides), and stamp the result — a real vertex-editable cell, placed page-bound. Recipes save to a **custom cell-template library** (`CellTemplateStore`, library-wide like user templates) for reuse across books.
  - **Shape**: rectangle, oval, circle, polygon set (triangle/hex/…), **freehand** path, and **point-editable** shapes — every vertex draggable, with add/remove vertex and straight↔curve (bezier handles) per vertex.
  - **Border line styles**: solid, weight variants, **calligraphy** (angle nib), **lightning-bolt / jagged / rope / sketchy** generated styles; line color, width, dash; per-edge widths later.
- Cells can be added **over existing drawings** (clip on by default) or drawn around (templates).

### 3.2 Balloons, captions & text
- **Text tool**: normal + stylized (SFX) text, any rotation/free orientation, per-text font/color/size/outline/shadow; SFX styles are just preset generators fed from the same style registry as line styles.
- **Balloons**: resizable; live-editable text; fill modes **opaque** or **transparent** (show-through: no fill, content underneath shows); select + pinch-scale + rotate + drag anywhere.
- **Tail**: draggable anchor point at the speaking character; tail length, direction, curvature, and style (pointy, rounded, thought-puffs, shout-zigzag) all editable; the whole balloon drags independently of the tail.
- **Contain in cell** property: default **off** (balloon floats over cell borders — standard comics behavior); when on, the balloon clips to the cell path.
- Balloons/text are always topmost (their own stacking order on top of everything).
- Lettering niceties: all-caps default with small-caps option, auto-fit/balance text inside balloon (re-wraps as you resize), max-font auto-shrink.

### 3.3 Selection & clipboard
- **Normal select**: rect, lasso, ellipse. **Smart select**: magic-wand by color/anti-aliased region, and "select the stroke I tap" (hit-test stroke objects).
- Copy/cut/paste **across any drawings** (page canvas, any cell canvas, clipboard carries both raster selection and vector objects), duplicated copies can be recolored/flipped before commit.
- Transform on selection: move, scale, rotate, **flip H/V**, skew; recolor (line color, fill); opacity.
- **Drawings menu (side menu)**: the user's hub — lists every page and cell drawing; open any one, select/copy/paste into any other.

### 3.4 Undo, autosave, recovery
- Command-pattern undo/redo across **every** edit surface (paint strokes, cell design, text edits, transforms, page ops), with merged coalesced operations (a slider drag = one undo step).
- Raster undo: dirty-tile before-images, compacted to snapshots when history gets long.
- Autosave continuously (debounced writes of changed chunks); crash-recovery journal so a kill never loses >2 s of work; per-book **version history** (last N snapshots, restorable).

---

## 4. Tools, tool packs, stamps & textures

### 4.1 Initial tool set (bundled pack "core")
Inking pens (smooth, taper, pressure-width/opacity), pencils (graphite + colored), **pastels/chalk** (grainy textured dabs), brushes (round, flat, loaded-wash, dry), erasers (pixel, cell-aware), **stamps** (hard and soft-edge), **airbrush** (flow-based spray), smudge/blender, fill bucket (tolerance, contiguous), gradients, eyedropper, line/shape drawing modes.

### 4.2 Tool pack architecture (from day one)
- A tool pack = **declarative manifest** (JSON) + optional assets:
  `{ id, tools: [{ id, name, icon, dabRenderer: "solid|textured|spray|ribbon|smudge", textureAsset?, dynamics: {size/opacity/flow/color ← pressure|velocity|tilt|azimuth|time}, stabilizer: {streamline}, defaults }] }`
- Everything the shipped tools are, third-party packs can be — pencils, chalk, and stamps are all just the `textured`/`spray` renderers with different parameters.
- **No third-party JS execution in v1** (security/sandbox cost not worth it); declarative packs cover brushes. Reserved `runtime` field for a sandboxed (iframe/worker, permissioned) JS plugin API later.
- Packs are files (`.gtoolkit` zip) importable/exportable; shareable like books.

### 4.3 User-created stamps & textures
- In-app editor: draw/select any selection → "Save as stamp / texture" (auto-trim, choose soft/hard edge, grayscale-height vs alpha mode, tileable flag for textures).
- Saved into the user's library, usable by the stamp tool and as texture sources for other brushes; stored as assets in `.gpen`-adjacent user library and synced with backups.

---

## 5. Storage, accounts & sharing

### 5.1 StorageProvider interface (local-first)
```ts
interface StorageProvider {
  id; displayName; requiresAccount: false;
  list(prefix); read(path); write(path, bytes); delete(path);
  watch?(path, cb);        // capability-optional
}
```
Backends (phased):
1. **Browser local** — OPFS (Origin Private File System) via File System Access API; **IndexedDB fallback implemented** for origins where OPFS cannot exist (non-secure contexts — plain http on a LAN IP, the tablet-testing case); memory only as last resort.
2. **Device files** — Capacitor Filesystem (mobile), real fs (Electron). User-visible `.gpen` files.
3. **WebDAV** — one protocol covers Nextcloud/Koofr/many hosts; cheap. **Browser caveat:** web fetch is CORS-bound — PROPFIND/PUT + `Authorization` trigger a preflight the server must answer (most servers don't; native clients ignore CORS). The Electron shell proxies through its main process (`desktop:dav-fetch`, Node fetch) so desktop needs no server config; browser use needs server CORS (snippets on the storage page) or a proxy. Fetch failures carry an actionable CORS/mixed-content/cert message.
4. **Google Drive** — OAuth + Drive API (appdata folder so files are invisible to other apps but restorable). Per-user client-ID setup is optional: a build can bundle one (`VITE_GDRIVE_CLIENT_ID`, created once by the app author — client IDs are not secrets), reducing end users to a single Connect click. **API-key-free path:** any sync client (Google Drive for Desktop, rclone, Syncthing) + the local-folder backend — the provider's own client does the syncing.
5. **iCloud Drive** — iOS: document-picker/`NSDocument` integration via Capacitor plugin (no account needed).
6. **SFTP** — desktop only (Node `ssh2` in Electron main). Later: any desktop-side provider.

Sync rules: last-write-wins per page with conflict snapshots kept (no silent data loss); books are content-addressed chunks so partial sync is cheap.

### 5.2 `.gpen` file format
- Zip: `manifest.json` (schemaVersion, appVersion, timestamps), `book.json` (metadata, page order), `pages/<id>/page.json` (vector scene: cells, objects, layer stack), `layers/<id>/` (tile PNG/WebP set or full-layer image), `assets/` (stamps/textures used), `previews/`.
- **Versioned schema + migrations from v0.** Deterministic JSON (stable ordering) → diffs, dedupe, future CRDT-lite sync.
- Book export/import = `.gpen`; page export = PNG (transparent option); book export = **PDF** + **CBZ**.

### 5.3 Accounts (server = future separate project — design so it bolts on)
- App is fully functional unsigned-in. Everything keyed by **UUIDs + change-log entries** so a future sync server has something to sync; account layer is a provider behind `AuthContext`.
- Account features (later): cloud backup, **share books**, **read-only links that work without an account** (reader view: page-flip or vertical-scroll webtoon mode, optional watermark, link expiry/revocation), **discovery** (public gallery, opt-in, selective per book), selective privacy everywhere.

### 5.4 Export & targets
- **PDF export** with user quality controls: DPI presets, image quality/quantization, per-target size budget (e.g. "email < 10 MB" auto-searches quality), trim/bleed/crop marks, page-range. (pdf-lib in browser; rasterize at chosen DPI via engine renderer in a worker.)
- **Send to**: system share sheet (mobile), default email client with attachment attached via `mailto:` (small) or share (big), desktop "send to…" (Electron). Email + "other targets" are destinations behind one `ShareTarget` registry.

---

## 6. Missing features & criteria (additions to the original brief)

**Drawing fundamentals** (the brief omitted these; they're table stakes):
1. **Undo/redo** everywhere, consistent semantics across modes.
2. **Layers** on pages (and later inside cells): stack, visibility, opacity, blend modes.
3. **Stroke stabilizer / streamline** (per-tool smoothing) — the single biggest "does it feel good" factor.
4. **Zoom & pan** on the page canvas (pinch on tablet, wheel/keys on desktop), with an infinite-feeling viewport around the page bounds.
5. **Eyedropper**, recent colors, saved **palettes/swatches** (incl. comic standards like Copic sets as importable packs).
6. **Fill/bucket + gradients**; erase modes.
7. **Rulers & guides**: straight guides, radial, symmetry drawing (vertical/horizontal mirror — faces!), snapping to guides and cell edges.
8. **Import images/photos** as layers or references (trace-over workflows).
9. **Flood of small quality-of-life**: rotate canvas (tilt the tablet/desk workflow), spacebar pan, tool-velocity taper for fingers.

**Comic-specific**:
10. **Page presets & standards**: US comic (with trim/bleed/safe areas), manga B5/A4, A4/Letter, 4-koma, square, webtoon vertical strip. Crop-mark export.
11. **RTL books** (manga reading direction: page order + balloon tail defaults mirrored). Cheap to do at the format level, expensive to retrofit.
12. **Page management UI**: thumbnail strip / grid, drag-reorder, duplicate page (keeps cells), "apply template to page", spread view (2-page).
13. **Template library**: stock template packs (grid comics, 4-koma, manga, BD album) shipped as files, user-savable templates ("make this page a template").
14. **Cover handling**: cover page flagged in book (special page sizes), plus a **story/notes layer** (hidden on export) for lettering notes per page.
15. **CBZ export** (comic trading standard alongside PDF) and **webtoon vertical-strip export**.
16. **Balloon text auto-fit/balance** (re-wrap on resize; comics lettering convention), all-caps lettering default.

**Robustness / product criteria**:
17. **Autosave + crash recovery + version history** (see §3.4).
18. **Performance budget as a hard requirement**: 60 fps drawing on a mid-tier iPad at typical page sizes; input-to-pixel < 1–2 frames; document the budget and test it in stylus-lab.
19. **iOS WKWebView memory limits** are the main technical risk → tiling + managed texture budgets are not optional; verify early on a real iPad (M0).
20. **Accessibility**: keyboard shortcuts + command palette (desktop), large touch targets, reduced-motion, colorblind-safe UI; canvas gets a textual description hook for screen readers.
21. **Keyboard/mouse/pen ergonomics on desktop/browser**: modifier-key tool switching (alt=eyedropper, [ ] size), scroll pan/zoom, **configurable pen barrel-button and eraser-end mappings** (desktop equivalent of the Pencil double-tap workflow), brush-tip custom cursor.
22. **Import story**: open older `.gpen` (schema versioning), import PDF/PNG pages as references.
23. **Font licensing discipline**: system fonts + Google Fonts (OFL) built-in; warn on commercial-use restrictions for user-imported fonts; fonts are referenced, never embedded, in `.gpen`.
24. **Privacy**: no telemetry by default; all storage local until the user picks a provider; share links expirable/revocable.
25. **Monetization hooks (decide later, don't block)**: tool-pack sharing format ready; "pro" feature split TBD.

**Explicit non-goals for v1** (to keep scope honest): animation, real-time multi-user co-editing, 3D/poseable references, halftone/screen-tone engine (strong v2 candidate — it's the classic comic need; design layers so it can be added), story/dialogue management scripts, OCR lettering.

### 6.26 Portrait tablet UI — M6 design spec (audited 2026-12-07)

The current web shell (`apps/web/index.html` CSS + UI components) audited against the **platform-design-skills** rule packs (Apple HIG → `ipados`, Material 3 → `android`, WCAG 2.2/web → `web`; installed at `~/.claude/skills/`). Rule IDs cite those packs. The M6 Capacitor builds must meet this spec; the browser stays the dev/test target (AGENTS #5) — every change below is web tech, no native-shell-specific code.

**Audit — current state vs rules** (verified 2026-12-07 @ `47e40b5`):

| # | Current state | Rule | Verdict |
|---|---|---|---|
| 1 | viewport meta: `maximum-scale=1, user-scalable=no` | web 2.6: never — breaks pinch-zoom (WCAG 1.4.4) | ✗ CRITICAL |
| 2 | no `viewport-fit=cover`, zero `env(safe-area-inset-*)` | ipados 1.5; android R3.6/3.7 (edge-to-edge) | ✗ CRITICAL — toolbar sits under the iPad home indicator / Android gesture bar |
| 3 | buttons ≈32px tall (6px pad + 13px font); drawings buttons ≈25px; book ✕ ≈22×19px | ipados HIG 44pt; android R6.5 (48dp); web 2.5 (44px; 24px AA floor); DESIGN §6 item 20 | ✗ CRITICAL |
| 4 | book delete ✕ is `opacity:0` until `:hover` | web 9.4 (no hover-only); ipados 9.3 (hover never sole cue) | ✗ CRITICAL — unreachable on touch |
| 5 | multitasking never enabled/tested; fixed 170px `#side`; zero `@media` queries | ipados §2 CRITICAL ("never opt out"), 1.1 (never hardcode), anti-patterns | ✗ CRITICAL |
| 6 | `#topbar` 40px with 8+ items, no overflow handling | ipados 1.3 (744–834pt portrait widths); web 2.4 | ✗ HIGH — cramped/clipped on iPad portrait |
| 7 | fixed-px typography (no rem); inputs 13px | ipados 9.2 (Dynamic Type); android R6.9; iOS auto-zooms focused inputs <16px | ✗ HIGH |
| 8 | active tool/mode = background color only | android R6.8 (never color-only) | ✗ HIGH |
| 9 | canvas has no accessibility description | DESIGN §6 item 20; ipados 9.1 | ✗ MEDIUM (backlog hook) |
| 10 | `#view` has `touch-action:none` | web 9.1 (canvas/map: disable browser gestures) | ✓ |
| 11 | Ctrl **and** Cmd shortcuts (1–0 tools, Ctrl+Z/Y/S/C/X/V, C/L/S modes, Del, Esc); no system-shortcut conflicts | ipados keyboard checklist | ✓ |
| 12 | pressure + tilt plumbed through; Scribble works (standard inputs, unblocked); Pencil double-tap already tracked as M6 tail | ipados 6.3 / 6.1 / 6.2 | ✓ / ◐ |
| 13 | bookshelf grid `auto-fill minmax(160px,1fr)`; `body overflow:hidden` | web 2.7 (reflow at 320px, no horizontal scroll) | ✓ |
| 14 | modals are centered floating panels (max-w 520, 82vh, scrollable) | ipados anti-pattern: popovers ≠ full-screen sheets | ✓ |
| 15 | contrast: `#7d8694` on `#14171c` ≈ 4.9:1; body text high | android R6.7 (4.5:1) | ✓ (11px labels still small) |

**Target spec** (portrait-first, tablets 744–1366pt; content-based breakpoints per web 2.4 / android 3.1 size classes):

1. **Viewport & safe areas** — `width=device-width, initial-scale=1, viewport-fit=cover`; drop `maximum-scale`/`user-scalable` **only after** form controls go 16px (removes the iOS focus auto-zoom that motivated the hack). `#topbar` gets `padding-top: env(safe-area-inset-top)`; `#toolbar` `padding-bottom: env(safe-area-inset-bottom)`; horizontal insets in landscape. Canvas keeps `touch-action:none` so pinch/pan stay app-owned (already true). Capacitor: status bar + edge-to-edge configured per platform (android R3.6).
2. **Touch targets** — ≥44×44 CSS px on every toolbar/topbar/modal/thumbnail control (48dp on Android, R6.5); ≥24px spacing between targets (web 2.5); enlarge hit area via padding or `::after` without changing visual size.
3. **Layout breakpoints** — ≥64rem: current desktop layout, side panel open. 48–64rem (iPad portrait 744–834pt, Android tablet portrait): side panel **collapsed by default**, toggle opens it as an overlay; toolbar horizontal scroll (existing). <48rem: phone — bookshelf only / degraded editor, no v1 polish, never horizontal-scroll (web 2.7).
4. **Topbar** — below 64rem collapse secondary page ops (Duplicate / Template… / Save as template / − Remove page) into an overflow menu; keep ← Library, title (ellipsis ✓), Export…, status.
5. **Typography** — rem-based sizes so OS text scaling works (ipados 9.2 Dynamic Type; android R6.9 bold text); form inputs ≥16px on touch; 11px labels → ≥12px on coarse pointers.
6. **Non-color state cues** — active tool/mode gets a marker (inset ring + weight, or a dot) in addition to the background color (android R6.8).
7. **Touch-only delete** — `@media (pointer: coarse)` → book ✕ always visible (or long-press menu); never hover-only (web 9.4).
8. **Multitasking** — enable Split View / Slide Over / Stage Manager in the Capacitor iOS build; fluid layout (no fixed widths); verify at 1/3, 1/2, 2/3 + Slide Over compact (ipados §2 + checklist). Never full-screen-only.
9. **Orientation** — both supported (ipados 1.6); side-panel default adapts per orientation; canvas ResizeObserver already handles resizes; verify 744×1133 / 820×1180 / 834×1194 portrait + 1024–1366 landscape + one Android tablet.
10. **Pencil** — double-tap → tool switch (ipados 6.2; already the M6 tail item); hover brush preview optional M6+ (6.4); pressure/tilt ✓ existing.
11. **Accessibility** — ✓ quick wins landed 2026-12-07 (locked by `e2e/a11y-keyboard.mjs`, 26 checks): aria-label on icon-only buttons (book/storage delete, overflow ⋯); canvas `role="img"` hook (§6 item 20); `:focus-visible` ring (web 1.4/9.3); dialog role+label on all six modals; book cards keyboard-operable; placeholder-only inputs labeled. Reduced-motion trivially satisfied (no animations today). M6 backlog: focus trap + restore, landmark semantics (main/nav), dynamic canvas page-description.
12. **No scope creep** — no phone-first redesign, no PencilKit (the custom engine is the product), no native chrome duplication (AGENTS #5).

**M6 acceptance checklist** (mirrors into `docs/testing/device-matrix.md` when M6 runs):

- [ ] pinch-zoom enabled on bookshelf/modals; canvas gestures unaffected
- [ ] no chrome under the home indicator / gesture bar, portrait + landscape
- [ ] all primary controls measure ≥44px hit area
- [ ] book delete reachable without hover
- [ ] side panel collapsed on iPad portrait; toggle works; nothing clipped
- [ ] Split View 1/2 + Slide Over: layout adapts, drawing still works
- [ ] both orientations × the reference devices above
- [ ] OS larger/bold text doesn't break the chrome
- [ ] iPad keyboard Cmd shortcuts work; no system conflicts
- [ ] Pencil double-tap switches tools
- [ ] 60 fps drawing at typical page size on a mid-tier iPad (§6 item 18 budget)

**Status (2026-12-07): browser-verifiable subset implemented** — viewport zoom unlocked + `viewport-fit=cover`; safe-area insets on topbar/toolbar/side (`env()`, effective in the Capacitor shell); 44px coarse-pointer targets + 56px bars (`@media (pointer: coarse)`); book delete always visible on touch; topbar overflow menu below 64rem (native `<details>`); 16px form inputs on touch (the zoom unlock depends on it); active state = color + inset ring + bold. Covered by the new E2E spec `e2e/tablet-ui.mjs` (11 checks; CDP touch emulation flips `(pointer: coarse)`). The pass also fixed a latent bug the new checks exposed: topbar/toolbar buttons lacked `flex:none`, so over-wide bars compressed buttons into two-line boxes instead of scrolling. Remaining for M6: side-panel collapse below 64rem, rem/Dynamic-Type conversion (coarse-pointer font bumps are the interim), Capacitor multitasking config + device verification, Pencil double-tap, a11y labels + canvas description hook.

### 6.27 Whole-app rotation — browser-side screen-rotation lock (2026-12-08)

The layout is **landscape-native**; on a device held the other way the whole UI turns 90° instead of reflowing (user decision 2026-12-08: rotate, not reflow).

- **Mechanics**: `#root.rotated { position:fixed; top/left:50%; width:100dvh; height:100dvw; transform:translate(-50%,-50%) rotate(90deg) }` — the swapped axis sizes let the landscape layout fill a portrait screen exactly (verified: rotated root's bounding box == viewport). The transform also makes `#root` the containing block for `position:fixed` descendants, so modals rotate with the app. State lives in `lib/orientation.ts`; the root class + `<html data-app-rotation>` mirror it for CSS and E2E.
- **Who decides**: coarse-pointer devices (tablets/phones) **follow the orientation** — portrait window aspect (or `screen.orientation`) ⇒ 90°, so turning the device to landscape reads upright; a physical orientation change drops any manual override. Desktop (fine pointer) stays upright and the **⟳ button** (editor topbar + bookshelf) toggles an explicit override that survives window resizes. Headless Chromium reports `landscape-primary` regardless of the emulated viewport, so the window aspect (`matchMedia`) is the signal that is testable and that actually determines how the layout fills the window.
- **Canvas**: the ResizeObserver-driven `resize()` refits the drawing canvas when the root rotates (locked by `e2e/rotation.mjs`: rotated canvas backing store == wrap client size × dpr).
- **Not done (deliberate)**: safe-area insets are not swapped under rotation (device-specific polish, untestable headless); rotation is session-only (no persistence); stylus-lab app unaffected.
- **Lock-in**: `e2e/rotation.mjs` (11 checks): upright default, exact viewport fill, content turn, aria-pressed, canvas refit, modal-rotates-with-app, toggle-back, override survives fine-pointer resize, tablet 768×1024 auto-90 + fill, tablet 1024×768 auto-0.

### 6.28 Centered composition — controls wrapped around the drawing area (2026-12-08)

User request: "the app should be centered in the page with the controls wrapped around the drawing area." (A clarifying question about the intended end-state was asked; the answer was lost in a conversation migration, so the literal reading was implemented — centered app composition + controls wrapping the drawing area. The alternative reading — canvas dead-center with topbar/toolbar/sidebar as *floating* panels hugging it — was considered and not chosen; revisit if the user meant that.)

- **Editor**: `#editor` becomes a CSS grid — `grid-template-areas:"side top" / "side main" / "side tool"` — with `max-width:1500px; margin:0 auto; border-inline:1px solid #262b33`: a centered column on the page background on wide screens, full-bleed below the cap. `#side` moves out of `#main` (Editor.tsx DOM) to a full-height left column spanning all three rows; `#topbar`/`#toolbar` (`grid-area:top/tool`) span only the drawing column, so the controls **wrap around the drawing area** (above / below / left) instead of stretching edge-to-edge.
- **Bookshelf**: `#shelf` gets `max-width:1200px; margin:0 auto` — the app reads centered on the page on every route.
- **Unchanged deliberately**: the initial pan/zoom view stays `{scale:0.35, ox:20, oy:20}` (page top-left). Centering the drawing on open would rewrite ~25 hardcoded view computations across six green specs; logged as a follow-up candidate, not a silent regression.
- **Lock-in**: `e2e/layout.mjs` (7 checks): shelf/editor centered + capped with equal margins, topbar+toolbar start at the sidebar's right edge, sidebar full-height, drawing area between the bars, canvas refits after the reflow, cap lifts on a narrow viewport with the wrap structure intact.

### 6.29 View controls, portrait wrap & keyboard shortcuts (2026-12-08)

- **View state lifted** into `lib/view.ts` (singleton `ViewTransform` + `setViewportSize` fed by CanvasView's ResizeObserver) so chrome can command the canvas: toolbar gets **Fit W / Fit H / − / percent dropdown / +** (`.viewctl`, pinned right), percent options 10–800 with a dynamic "current" entry for off-list zooms, and every mutator notifies subscribers so the dropdown stays in sync.
- **Full-width mode is the default**: on open (and on orientation change) the sheet's width spans the drawing area, top-aligned, bottom overflowing (user request). `__gpen.viewReset()` restores the deterministic 0.35/(20,20) test view the e2e coordinate math assumes.
- **Portrait wrap**: `<html class="app-portrait">` (set by `orientation.apply()` when rotated 90° or the window is portrait-shaped) switches `#editor` to a single column, lets topbar/toolbar `flex-wrap` into rows around the drawing area, and turns `#side` into a slide-in overlay; the bars get `z-index:7` above the overlay (`z-index:6`) — without that the overlay covered the topbar and ate its clicks (caught by tablet-ui's 800×1180 portrait context). `#editor.side-closed` (▤ button in the topbar, `p` shortcut) hides the column in landscape / slides the overlay out in portrait.
- **Keyboard shortcuts** (`lib/shortcuts.ts`): registry of defaults covering edit (undo/redo/save/copy/cut/paste/delete), modes (c/l/s), tools (1…0, first ten registry tools) and view (fit W `[`, fit H `]`, zoom `=`/`-`, rotate `r`, panels `p`). Editor's keydown is now registry-driven (Escape stays built-in). Combos normalize to lowercase single chars with Ctrl==Cmd and Shift dropped for Ctrl+single-letter (so Ctrl+Shift+Z still redoes via the undo action's shift branch); the **config page** (`#/settings`, linked from the bookshelf) lists every action grouped, captures a rebind on click (Esc cancels), rejects conflicts with a message, and offers per-row + global reset; rebinds persist library-wide at `shortcuts.json` and are reloaded by the editor on mount.
- **Lock-in**: `e2e/viewcontrols.mjs` (13 checks): config listing + rebind + conflict rejection, full-width default, fit H, zoom ±, percent 50, rebound key, `=` zoom, `r` rotate, side toggle, portrait wrap (class + wrapped bars + overlay sidebar). The seven coordinate-math specs now call `viewReset()` after every editor open (m2's first open lacked the hook — caught by its clip checks).

### 6.30 Sidebar tool accordion + slim bottom bar (2026-12-08)

- **User request**: "move the tool buttons from the bottom to a collapsible
  accordion panel at the bottom of the left page/cell bar; only the undo/redo
  and fit stuff should be at the bottom of the drawing area."
- **Tool palette** (modes Draw/Cells/Repeat/Letter/Select, cell-view "Back to
  page", the tool buttons, stamp picker / ＋Stamp… / Packs… / ⚙ Tool options…,
  LetterControls, select/cell hints and the selected-cell border controls)
  renders as `ToolPalette` inside `<details id="tools-accordion" open>` pinned
  to the **bottom of `#side`** (native `<details>`, same pattern as the topbar
  overflow menu: keyboard-accessible, zero state machinery, open by default so
  every existing selector/click keeps working; collapsed state is DOM-owned).
- **`#side` becomes a flex column**: `#side-list` (pages + drawings) scrolls;
  the accordion is `flex:none` with `max-height:48%` + its own scroll, so the
  palette stays reachable while the list scrolls. Coarse-pointer rule gives the
  summary a 44px touch target.
- **Bottom bar (`#toolbar`)** keeps only **Undo / Redo / separator /
  ViewControls** (Fit W, Fit H, −, percent, +) — a slim history+view strip.
- **Lock-in**: `e2e/layout.mjs` +4 checks (accordion inside `#side` and open by
  default with a tool button inside it; bottom bar has undo + view controls and
  **no** `[data-tool]` buttons; collapse hides the tools; re-open works).

### 6.31 Cell management, touch designer gestures, gap & intersection (2026-12-08)

- **User request**: manage cells from the sidebar (delete/duplicate per cell,
  add via a shape picker on the parent page row); every cell selectable,
  movable and resizable — "currently I can't move any of them"; a configurable
  space between cells (down to zero, which then shares one border line); on
  intersection, choose which cell is in front, clip the one behind, and draw a
  line following the front cell's curve with the applicable space.
- **Drawings-menu management**: cell rows carry `−` (delete) and `⧉`
  (duplicate) mini buttons, page rows carry `＋` (add cell → popup); all with
  `title` tooltips + aria-labels. Ops go through `commitVector` (undoable) and
  persist with the book.
- **Add-cell popup**: stock Rect / Ellipse / Polygon (regular hexagon), a
  dropdown of saved custom templates (`CellTemplateStore` → `buildRepeatCell`),
  and a "Create custom…" link into the repeat-cell builder. New cells land
  page-centred with a cascade offset and are selected immediately.
- **Touch designer gestures**: the touch branch of `onDown` sent *every* single
  finger to pan/pinch, so cells could not be moved at all on touch devices (the
  tablet regression behind "I can't move any of them"). The designer
  interaction is now pointer-type agnostic: `beginCellsInteraction` (hit-test +
  drag start), `applyCellDrag` (move/resize/vertex application) and
  `finishCellDrag` (commit) are shared by the mouse/pen and touch paths — in
  cells mode a finger on a cell selects + moves/resizes it, a finger on empty
  space pans, and a second finger commits any in-flight drag and takes over
  pinch/twist.
- **Z-order + gap**: the tool palette (cells mode) gains ⤒ Front / ⤓ Back
  (reorder the cells array = paint order; undoable) and a `gap` number input
  (0–32 page px, persisted as `book.meta.cellGap`).
- **Intersection rendering** (`paintPage`): every cell layer is clipped by the
  complement of each in-front cell's `offsetPolygon(shape, gap)` (Path2D +
  evenodd exclusion), so a behind cell's ink stops `gap` short of the front
  cell's border; the offset outline is then stroked in the front border's
  colour as a hairline (1 device px via the `hairline` opt) — the visible gap
  line. At gap = 0 the stroke coincides with the front border: the shared-border
  look. Borders draw inside each layer's clip so back-cell borders don't bleed
  into the front cell's gap. Page raster keeps the plain union clip (documented
  limitation: gap clipping applies to cell canvases, not page ink).
- **Engine**: `offsetPolygon(poly, d)` — round-join outward offset,
  winding-independent, four unit tests; `BookMeta.cellGap?`.
- **Lock-in**: `e2e/cells-manage.mjs` (10 checks): row buttons + tooltips,
  popup contents, add/duplicate/delete counts, touch move, gap=8 line vs
  gap=0 none, send-to-back.

### 6.32 Icon tool grid + slide-out tool-options panel (2026-12-08)

- **User request**: "instead of words on the tool buttons, lets do grid of
  small square buttons with a picture of the tool, like the way every art app
  (eg gimp) does it. can we have a slide out vertical side panel on the right
  with settings for the current tool (color, shape, thickness, textures,
  etc…)".
- **Icon grid**: the palette's word-labeled tool buttons become
  `.tool-grid` — square buttons (34px desktop / 44px coarse) each holding a
  `ToolIcon` SVG silhouette (pen nib, pencil, brush pad, eraser block, bucket,
  pastel/chalk sticks, chisel tip, airbrush + spray dots, stamp; droplet
  fallback for imported-pack tools). Tooltips (`title`) + `aria-label` +
  `aria-pressed` keep them identifiable; the grid wraps with
  `repeat(auto-fill, …)` so packs append cleanly.
- **Slide-out panel**: the ⚙ Tool options *modal* is replaced by
  `ToolOptionsPanel` — a vertical panel docked to the **right edge of the
  drawing area** that slides in via transform (canvas never reflows; a thin
  ⚙ edge tab opens it when closed, ✕ closes). It carries the current tool's
  size / color / spacing / smoothing plus its renderer-specific control
  (grain, flatness, density, tolerance) and reset — the same persisted
  per-tool overrides (`tools/overrides.json`), now live-editing while you
  draw instead of behind a dialog. Closed state is `inert` so its controls
  leave the tab order, and `#main { overflow:hidden }` clips the slid-off
  panel so collapsed it is fully **invisible** (user follow-up: it used to
  keep painting past the drawing area's right edge, unclickable but visible)
  — the ⚙ edge tab remains as the expand control.
- **Lock-in**: `e2e/m3-tools.mjs` +3 (square icon buttons with no words;
  edge tab slides the panel open; close slides back) and the override
  section repointed from modal selectors to `data-open` transitions.

### 6.33 Custom cell rename, gap default 10 + config, bigger builder, pen lift (2026-12-08)

- **User requests**: rename "Repeat cell builder" → **Custom cell**; default
  cell overlap gap **10** instead of 0, remembered and resettable in the
  configuration page; the builder's segment drawing area **1.5× larger** both
  ways; and pen-lift in segment drawing ("once you click to draw, it doesn't
  stop drawing when you unclick").
- **Rename**: palette button "◫ Custom cell…", builder modal title/aria-label
  "Custom cell", add-cell popup hint updated. (`data-repeat-cell` / component
  names unchanged — selectors stay stable.)
- **Gap as a library setting**: `DEFAULT_CELL_GAP = 10` and
  `CELLS_CONFIG = "settings/cells.json"` in `lib/editor.ts`; `BookEditor`
  carries the effective `cellGap` (loaded on mount, exported to the renderer
  and the page exporter). The palette input and a new **Cells** section on
  `#/settings` both edit and persist the single library-wide value; the
  settings section has **Reset to 10**. `book.meta.cellGap` is gone (it was
  per-book and defaulted to 0).
- **Builder window**: segment canvas 260×120 → **390×180** (1.5×), modal
  widened to fit. HiDPI rule honoured (CSS size + dpr backing store).
- **Pen lift**: the segment canvas added points on *every* pointermove once a
  stroke existed — releasing the button never stopped it. A `penDown` ref now
  gates `onPointerMove` (plus `onPointerUp`/`onPointerCancel`), so a stroke
  only draws while the button/pen is down; pressing again **continues** the
  segment (Clear starts over).
- **Lock-in**: `e2e/repeat-cell.mjs` +1 (button-less moves don't draw);
  `e2e/cells-manage.mjs` +4 (default 10 in the palette; edit persists to
  settings/cells.json; config page shows the stored value; config reset
  returns 10).

### 6.34 Sketch-area strokes + wrapped segment tiling + rotation option (2026-12-08)

- **User requests**: (1) the segment drawer must be a *normal sketch area* —
  lifting the pen and starting elsewhere must not connect a line between the
  strokes; (2) when constructing a cell the vertical lines should be the
  segment rotated 90°, wrapping clockwise (right → top → left → …), with the
  rotation selectable as an advanced option.
- **Sketch strokes**: the builder keeps `strokes: Pt[][]`; every press starts
  an independent stroke and moves only append to the *last* stroke while the
  button/pen is down, so no connector can ever appear between strokes. All
  strokes render (latest in full ink = the active segment; earlier strokes
  faint as history); `spec.segment` is the latest stroke; Clear wipes all;
  loading a custom template seeds a single stroke from its spec.
- **Wrapped tiling**: `buildRepeatCell`'s rect kind previously tiled only the
  top edge (mirrored bottom, straight verticals). Now **all four edges** tile
  the profile in edge-local coordinates (run along the edge, bump along the
  inward normal), traversed clockwise — so the vertical sides read as the
  segment rotated 90° and the band wraps corner-to-corner. Deviations span ±
  half a tile, so the built box grows by one tile per axis (documented in the
  unit tests; page-bound clamping still keeps cells inside the page).
- **Rotation option**: `RepeatCellSpec.rot` (advanced select on the builder:
  0 / 90° / 180° / 270° clockwise) rotates the built polygon about its centre
  after tiling; default 0 keeps current behaviour.
- **Lock-in**: engine unit tests (four-edge tiling count + bbox; rot swaps the
  bbox at 90°); `e2e/repeat-cell.mjs` +3 (second stroke independent via
  `data-stroke-count`, create enabled with two strokes, rotation selector
  offers 0/90/180/270) and the rect point-count check updated to 4·R·48.

### 6.35 Export feedback + re-entry guard (2026-12-08)

- **User report**: exporting to PDF gave no indication it was working, so the
  button was clicked repeatedly and the browser warned about duplicate
  downloads of the same file.
- **In-dialog feedback**: `runExport(label, fn)` now tracks an in-flight
  export; the Export modal shows a progress line ("Exporting PDF — page 3/12…
  buttons are disabled until it finishes.") fed by a new
  `PdfOptions.onProgress(done, total)` hook in the exporter, and **every
  export button disables** while one is in flight (the backdrop also stops
  closing the modal mid-export).
- **Re-entry guard**: `runExport` returns immediately when an export is in
  flight, checked through a **synchronous ref** (`exportingRef`) because React
  state flushes after the tick — an impatient double-click in one task must
  not start two exports.
- **Lock-in**: `e2e/m5-export.mjs` +4 (progress line appears; buttons +
  `data-exporting` busy state; buttons re-enable after completion; a
  same-task double-click yields exactly one download).

### 6.36 Long-press tool settings popup (2026-12-08)

- **User request**: "add an addition way to set the drawing tools settings.
  when long press on the tool button, open a popup with that tool's settings
  (make sure it's large enough to be comfortably usable), when you click off
  the popup it closes."
- **Gesture**: holding a tool-grid button 450ms without moving >10px opens
  that tool's settings; a quick tap still selects the tool (the click that
  follows a fired long-press is suppressed, so long-press never switches
  tools). `contextmenu` is suppressed on the buttons so the OS long-press menu
  can't steal the gesture. Works with touch, pen and mouse.
- **Popup**: roomy dialog (`min(92vw, 560px)`, two-column auto-fit grid, 44px
  coarse targets) with size / colour / spacing / smoothing + the renderer-
  specific control (grain, flatness, density, tolerance) + reset — the same
  persisted per-tool overrides as the slide-out panel, edited live. Closes on
  backdrop click ("click off the popup"), Escape, ✕ or Done; controls inside
  stay usable while it is open.
- **Build guard**: apps/web's `build` now runs `tsc --noEmit` before vite
  (the root `typecheck` script always assumed builds typechecked). This caught
  two real defects: a prop added to a component's type but not its
  destructured params (the long-press callback was undefined at runtime), and
  union-narrowing errors left by the §6.31 drag refactor (fixed with a const
  capture in `applyCellDrag`).
- **Lock-in**: `e2e/m3-tools.mjs` +4 (quick tap selects with no popup;
  long-press opens that tool's popup; it does not switch the active
  tool; clicking off closes it).

### 6.37 Magic select + smudge; GIMP palette mapping (2026-12-08)

- **User requests**: a GIMP-like magic select that grabs a shape's perimeter so
  complex shapes can be copied and pasted; and "mirror the tool pallet of
  gimp — I think that we are missing the smudge tool".
- **Magic select** (`core.magic`, wand icon): a tool, not a mode. CanvasView
  intercepts its pointerdowns (before any paint path): the topmost cell shape
  under the pointer becomes `editor.selectionShape`, drawn as a dashed blue
  perimeter; a miss clears it; rect drags replace it. Ctrl+C/Ctrl+X route
  through the new `copyShapeSelection` (engine `extractShape` / `eraseShape`:
  tight straight-alpha clip of the pixels inside the polygon, or erase-inside
  for cut); Ctrl+V pastes as usual. The renderer never runs — the spec ships
  with a harmless solid renderer so registry/pack plumbing stays uniform.
- **Smudge** (`core.smudge`, fingertip-swirl icon): new `"smudge"` dab
  renderer — each dab copies the disk behind it (along the stroke direction)
  and source-over blends it at the dab, pushing pixels like GIMP's smudge.
  Stateless (direction comes from the dab angle) so live drawing and redo
  render identically; `RENDERERS` + smoke test updated (smudge needs existing
  ink to push) plus a unit test asserting the ink centroid shifts with the
  drag.
- **GIMP palette mapping** (current state): brush family = pen/pencil/brush/
  pastel/chalk/flatbrush/airbrush/stamp; eraser = Eraser; bucket = Fill
  Bucket; smudge = Smudge (new); fuzzy select / wand = Magic Select (new);
  rectangle select = select-mode rect drag; text = Letter mode; move =
  select/cells-mode drags; zoom/pan = view controls + gestures. **Not yet
  mapped (roadmap)**: free/lasso select, path tool, dodge/burn, blur/sharpen,
  sponge, clone, colour picker, measure, crop, transform, align.
- **Lock-in**: engine unit test (smudge centroid shift); `e2e/m3-tools.mjs` +4
  (both tools in the grid; magic click sets the perimeter selection; magic
  copy+paste duplicates ink; smudge drag shifts the ink centroid). The m3
  pixel helpers gained an alpha gate — transparent canvas margin was being
  counted as ink and drowned the centroid signal.

### 6.37b Magic-select touch fix + Delete/Escape parity (2026-12-08)

- **Bug (user-reported: "magic select isnt doing anything")**: the touch
  branch of `onDown` returned before the magic intercept — on a tablet a
  finger tap with the wand just panned the view, so the tool appeared dead.
  The intercept is now a `tryMagicSelect(e)` helper called from **both** the
  one-finger touch path (before the cell-move/pan gestures claim the tap;
  two-finger pinch/zoom still win) and the mouse/pen path.
- **GIMP-parity additions**: Delete/Backspace erases everything inside the
  perimeter (`eraseShapeSelection` — cut without the clipboard); Escape
  clears the selection; Ctrl+C/X on an empty interior now says
  "no ink inside the selection" instead of silently doing nothing.
- **Spec-geometry note**: the m3 smudge re-seed stroke must CROSS the smudge
  drag — re-seeding on the drag's own line re-blends ink in place and moves
  no centroid (this is what briefly turned the smudge check red).
- **Lock-in**: `e2e/m3-tools.mjs` +3 (Escape clears; finger tap with the wand
  selects; Delete erases the interior).

### 6.37c Magic-select visibility, touchpad diagnosis, tool-icon cursors (2026-12-08)

- **User report**: laptop **touchpad** (which the browser should treat as a
  mouse) still selected nothing with the wand; plus "is it possible to use the
  tool icon as the mouse cursor?"
- **Diagnosis**: the headless mouse path verifiably works (selection state +
  outline screenshot-checked), so the gap is input-type + diagnosability: some
  Linux touchpad/driver configurations deliver taps as `pointerType: "touch"`
  (BTN_TOUCH), which the pre-§6.37b build panned on instead of selecting.
  After §6.37b both pointer types select; to make any future failure
  self-explanatory:
  - **status-line feedback** — new `notify` prop on CanvasView: every magic
    click reports "shape selected — copy, cut or Delete it" / "no shape under
    the pointer" / "panel selected".
  - **marching ants** — the perimeter outline now animates (`lineDashOffset`
    from a `performance.now()` timestamp) over a white halo, so a live
    selection is unmistakable.
  - **wand inside a cell canvas** selects the cell being edited (the tool sync
    effect re-applies the wand to the new surface on `version` bump).
- **Tool-icon cursors**: new `apps/web/src/ui/toolCursors.ts` renders each
  tool's glyph as a 24×24 **SVG data-URI cursor** (white halo pass + dark ink
  pass, per-tool hotspot at the contact point — wand tip, pen nib, …).
  CanvasView swaps `canvas.style.cursor` whenever the active tool changes.
  SVG cursors render in Chromium + Firefox; Safari falls through to
  `crosshair` (the CSS fallback chain).
- **Lock-in**: `e2e/m3-tools.mjs` +2 (status-line feedback; cursor is an
  `data:image/svg` URI).

### 6.38 Content-aware magic select + selection effects (2026-12-08)

- **User clarification**: the wand must NOT select the whole cell — "it should
  select the perimeter of the drawn line/object inside of the cell… if there
  was a line drawing of a house, a sun, and a tree and I clicked anywhere on
  the house… it would select the perimeter of just the house and let me copy,
  paste, and apply effects (shrink, grow, change color, stretch, invert,
  rotate, flip) to the selected object".
- **Engine** `raster/selection.ts`: `SelMask` (page-space per-pixel mask +
  tight bounds + precomputed boundary pixels for the ants); `floodSelect` =
  GIMP fuzzy select — seeded 8-connected BFS over ink matching the seed
  colour (tolerance 48), then **gap bridging**: a frontier dilation crosses
  empty gaps ≤ 6 px and then follows contiguous same-colour ink indefinitely
  (a house drawn in near-touching roof/wall lines selects as one object;
  different colours stay separate). Morphology `growMask`/`shrinkMask`
  (iterated 3×3); pixel ops `extractMask`/`eraseMask`/`recolorMask` (keeps
  per-pixel alpha so soft edges survive)/`invertMask`/`flipMask`/
  `rotateMask` (90/180/270)/`stretchMask` — all dirty-rect tracked; the
  transform ops read the bbox to scratch, erase, and write the mirrored /
  rotated / scaled pixels back.
- **App**: `editor.selectionMask`; the wand click floods the grid under the
  pointer (miss = clear + status message); copy/cut/paste, Delete and Escape
  all route through the mask; marching ants draw from the precomputed edge
  pixels (white halo + animated blue dashes, screen-space pass).
- **Selection toolbar** (`#selection-bar`, floats over the canvas while a
  selection exists): ⤢ grow · ⤡ shrink · 🎨 recolor with the current tool
  colour · ◐ invert · ⇄/⇅ flip · ⟳ rotate 90° · ↔/↕ stretch · ✕ clear.
- **Bugs found while locking this in**: (1) `growMask`/`shrinkMask` returned
  the mask in scratch coordinates (`tighten(0,0,…)`) instead of page coords —
  a grown mask jumped to the page corner and the following flip operated on
  empty space; the unit tests now pin positions, and the dilation scan is
  full-range (edge rings used to be skipped). (2) The m3 harness clicked with
  viewport coords and no canvas-rect offset — the old shape-based check had
  passed by luck (the cell is huge); content-based selection exposed it.
  (3) The Delete check now asserts grid-pixel alpha instead of the canvas ink
  count — marching-ants pixels (blue + halo) pollute a paper-diff scan.
- **Lock-in**: engine `selection.test.ts` (10 tests: flood separation /
  bridging / colour tolerance, grow+shrink positions and counts, extract/
  erase, recolor/invert, flip, rotate, stretch); m3 e2e 44→47 (+selection bar
  appears, +grow expands, +flip moves the ink; the copy/paste, Delete, Escape
  and touch-tap checks re-pointed at the mask).

### 6.38b Recolor colour-chooser + wand pointer cursor (2026-12-08)

- **User requests**: the selection bar's 🎨 button "doesn't bring up a color
  chooser to select the color to change it", and "when I click the select
  button the mouse cursor should change to the normal pointer icon".
- **Colour chooser**: the 🎨 button (which silently applied the current tool
  colour) is replaced by a native `<input type="color">` styled as a toolbar
  button (`#selection-color`, swatch shows the active tool's colour); picking
  a colour recolors the selection immediately (alpha-preserving, so soft
  edges survive).
- **Wand cursor**: `toolCursors.ts` drops the magic glyph — `core.magic` now
  resolves to `default` (the normal pointer); painting tools keep their
  icon cursors. Selection tools read better with the system arrow.
- **Lock-in**: m3 e2e 47→49 (pen keeps an SVG-icon cursor; the wand computes
  to `default`; driving the colour input recolors the ink at the stroke to
  red on the grid).

### 6.38c Cell creation lands in the designer; the wand stops blocking cell gestures (2026-12-08)

- **User report**: "I created a cell on the third page but I can't select and
  move it." Two compounding causes, both fixed:
  1. **Add-cell left the mode alone**: `AddCellModal.add()` set
     `selectedCellId` but the editor stayed in **draw** mode — where the
     selection chrome never renders (it is cells-mode-only) and a drag only
     paints. Creating a cell now switches to **cells** mode, so the new cell
     is visibly selected and draggable immediately.
  2. **The wand swallowed the designer's pointer**: the page tool persists
     across modes (the tool grid is draw-mode/cell-canvas-only by design), so
     with the wand active from magic-select testing, every pointerdown in
     cells mode hit the magic intercept before `beginCellsInteraction` —
     cells could not be moved even in the right mode. `tryMagicSelect` now
     returns false in cells/letter modes (the mode's own gestures win), and
     the cell-canvas branch got an explicit "the wand never paints" guard.
- **Repro notes**: the magic intercept runs before the mode dispatch in
  `onDown` (both mouse and touch paths); hit-testing a drag needs
  `viewReset()` first (fit-width leaves a different scale — the debug
  harnesses kept tripping on this).
- **Lock-in**: `e2e/cells-manage.mjs` +2 (adding a cell lands in cells mode;
  with the wand as the persisted tool a touch drag still moves the cell
  exactly +100px). 14→16 checks.

### 6.38d Cell-row navigation, shape presets, builder aspect fix + edges scope (2026-12-08)

Four user requests in one pass:

1. **Child cell rows show just the cell number** — the Drawings menu rows for
   cells were labelled "Page N · cell"; they now read "cell 1", "cell 2"…
   (the 1-based index within the page). The page row keeps its page label.
2. **Clicking a cell row navigates** — instead of opening the cell's drawing
   canvas, a row click now opens the cell's PAGE, switches to cells mode,
   selects the cell and centres it in the viewport (`centerOnPageRect` in
   lib/view — pans, keeps the zoom), i.e. ready to move / resize / edit
   vertices and borders. The cell's own canvas is still one double-click away
   on the canvas itself.
3. **Triangle + trapezoid cells** — the add-cell popup offers △ Triangle and
   ▱ Trapezoid presets (vertex-editable polygons) next to rect/ellipse/
   polygon. (Line thickness + pattern were already editable: select the cell
   in cells mode → the palette's border controls.)
4. **Custom-segment tiling fixed + scope control** — the "strange wrapping"
   was an aspect bug: `unitProfile` normalised the deviation by the drawn
   bbox HEIGHT, so tiling amplified it by spanX/spanY — a gentle 10:1 wave
   became a ±0.5-tile zigzag tangle. It now normalises by the drawn WIDTH
   (clamped ±0.5), so tiles are laid end to end **as drawn**. The builder
   also gains an **edges** selector for rect cells: "all four" (the §6.34
   wrap, default) or "top only" — the segment tiled along one edge and
   closed with straight sides (`RepeatCellSpec.edges?: 1 | 4`).
- **Lock-in**: engine cells.test.ts +2 (aspect regression: a 200×20 wave
  stays ≤0.06 of the tile; edges=1 builds 3×48+2 points with a flat bottom);
  repeat-cell e2e +2 (edges selector offers 4/1; top-only creation has the
  straight return); cells-manage e2e +2 (row label is just the number; row
  click selects + enters cells mode + centres — verified via screenToPage at
  the viewport centre; the section restores viewReset for the pixel-scanning
  sections that follow).

### 6.38e Deterministic row navigation; visible resize corners; shape-rotate handle (2026-12-08)

- **User reports**: "scrolling to a page or cell using the buttons in the list
  is pretty flakey" + "I still dont see how to resize a cell or rotate it".
- **Navigation**: (1) `BookEditor.openPage`/`openCellCanvas` now take an
  `openSeq` generation — rapid successive row clicks land on the LAST clicked
  page, not whichever load finished last, and both return a boolean so callers
  bail out when superseded. (2) A **page** row click now `fitWidth()`s after
  opening (deterministic full-width landing) instead of keeping whatever pan
  the previous page had. (3) A **cell** row click fits first, then centres the
  cell (`centerOnPageRect`), so the landing is reproducible.
- **Resize, visible**: selected rect/ellipse cells now draw **four white corner
  squares** (polygon/freehand vertices were already drawn by the
  designVertex pass). A grab on the selected rect/ellipse's corner/edge now
  resizes **even when the point sits exactly on the outline** —
  `pointInShape` is ambiguous at the boundary and the corner handles are drawn
  centred on it; without the `nearCellEdge` fallback for the selected cell,
  grabbing a corner spawned a stray freehand cell instead (found by the new
  e2e check, which grabs the exact corner).
- **Rotate, real**: the blue top-centre handle turns the cell's VIEW (the
  drawing inside the panel — kept, m2 depends on it). The new **orange disc
  beyond the top-right corner** rotates the cell SHAPE about its centre
  (engine `rotateCellShape`; rect → its four rotated corners, ellipse → a
  sampled rotated outline, polygon/freehand → rotated points; Shift snaps to
  15°; the gesture rides the `cellDrag` system so it commits one undo step
  and saves like the others).
- **Lock-in**: engine cells.test.ts +3 (rotateCellShape rect/polygon/ellipse);
  cells-manage e2e +2 (corner-handle drag resizes exactly +100/+100; orange
  handle rotates the rect into 4 freehand corners with the centroid pinned to
  the pivot). 18→20 checks.

### 6.38f Multi-use knob, outline popup, textured borders (2026-12-08)

- **User requests**: make the blue knob multi-use ("glick and reacg left to
  right to rotate, towards and away to shring and grow") so the orange one is
  not needed; keep the vertex handles; and long-press the knob without moving
  to open a popup for outline thickness/color/pattern/texture, switching to a
  saved segment template, or drawing a new one.
- **Multi-use knob** (the orange handle is retired): a plain drag decomposes
  into the **angular** component (rotate the shape about its centre, Shift
  snaps 15°) and the **radial** component (grow/shrink, factor clamped
  0.1–10) — both applied to the gesture-start shape, so no drift. A pure
  radial drag keeps the kind (a scaled rect is still a rect:
  `rotateCellShape` no-ops at ≈0). **Alt+drag on the knob keeps the legacy
  cell-VIEW rotation** — and the knob hit is exempted from both alt-pan
  blocks in `onDown` (the cell-view pan and the page pan), which used to
  swallow it. Vertex handles unchanged.
- **Cell-outline popup** — long-press the knob (450ms, <10px movement, the
  tool-button pattern): thickness, colour, pattern (solid/dashed/calligraphy/
  jagged/none), **texture** (new `CellBorder.texture` flag → deterministic
  hash jitter in `borderPolylines`, so it flows through render AND export),
  a saved **segment template** (its built shape replaces the outline, fitted
  to the current box via `fitShapeToBox`), and **"Draw new…"** which opens
  the repeat builder in **replace mode** (Create fits the sketched segment
  over the cell's existing box instead of adding a cell). Every edit commits
  one undo step.
- **Engine additions**: `scaleCellShape`, `fitShapeToBox`, the zero-angle
  guard, `CellBorder.texture` + `textured()` jitter.
- **Lock-in**: engine cells.test.ts +3 (scale about pivot, fit-to-box,
  textured borders deterministic + differ from smooth); cells-manage e2e 20→25
  (knob-outward grow to the exact computed box, knob-sideways rotation with
  the centroid pinned, long-press opens the popup, thickness/pattern/texture
  land on the border, template apply = 4·3·48 points, Draw-new replace fits
  the old box); m2's view-rotation checks re-pointed at the Alt+knob drag.

### 6.38g Overlap gap lines belong to the behind cell; bubbles verified above/outside (2026-12-08)

- **User requests**: when a cell infiltrates another, "the under one should
  draw a line parallel to the shape with the under cell's border width and
  the default gap. The gap should be removable which would result in no
  border line for the under cell." Plus: word bubbles resizable/moveable like
  cells, able to be outside of and above cells.
- **Gap line (§6.38g)**: it used to be a 1px hairline in the FRONT cell's
  colour — easy to miss and not the behind cell's. Now the BEHIND cell draws
  the separation line: `lineWidth` = the behind cell's border width, colour =
  its border colour, path = the front cell's outline offset by
  `gap + width/2` so the whole line sits just outside the clip hole (outside
  the gap band) at full width. `gap = 0` (the existing 0–32 setting) or a
  borderless behind cell draws **no** line — the gap is removable.
- **Bubbles**: move/resize already worked in Letter mode (drag the body,
  corner handles, rotate knob, tail anchor — verified by probe before any
  change), the lettering layer draws OVER cells, and `containInCell`
  defaults off, so bubbles can sit outside cells and cross their edges. The
  request became a lock-in instead of a rewrite: two pixel checks prove a
  straddling bubble renders pure-white OUTSIDE the cell and OVER the cell's
  border (the "in cell" checkbox remains the opt-in clip).
- **Probe fixes found while locking in**: the old gap e2e sampled the line's
  antialiased rim after the geometry change (dark=0) — moved to the stroke's
  solid core; the bubble "outside" sample sat on the page outline, which
  strokes over everything — moved inside the page.
- **Lock-in**: cells-manage +2 (line takes the behind cell's width+colour;
  borderless behind draws none); m4-letter +2 (outside the cell; above the
  border).

---

### 6.38h Bubble click jumps to Letter with the gesture; lettering scales; long-press page templates (2026-12-08)

`CanvasView.onDown`: on any mode except Letter, a pointerdown that hits a top
object (`hitTestTopObjects`) flips `editor.mode` to `"letter"` and falls through
to the letter branch, which selects the object and starts the drag — the gesture
the user started IS the manipulation (no mode-button round trip). The touch path
got the same grab (a finger on a bubble selects + starts an object drag), and
the object-drag apply loop was extracted into `applyObjDrag(e)` shared by the
mouse and touch move paths — bubbles are draggable/resizable by finger now.
Corner-resizing a bubble scales `text.fontSize` by the width ratio computed from
the gesture-start object (`drag.orig`, no drift, clamp 6–200); move/rotate
already carried the lettering via the rotated frame. `SidePanel` +
`PageTemplatePopup`: long-press (450 ms, <10 px) a page thumb or the ＋Add page
button opens the stock page-template modal (Blank included); from the button it
creates a new page via `editor.addPage(tplId)`, from a thumb it re-templates
that page in one undo step (`commitVector`); a quick click/tap keeps its normal
action (the long-press sets a `fired` flag the click handler swallows).

### 6.38i Text objects are children of bubbles (2026-12-08)

`TextObject.parent?: { id, dx, dy }` — centre offsets in the parent bubble's
**unrotated** frame, so every bubble transform carries the text with it (move
and rotate need no extra code; the local frame *is* the parentage).
`compositor.ts`: `textWorldFrame` / `textCenter` / `syncTextParent`; child text
draws inside the bubble's rotated frame and hit-tests in it. Parentage
lifecycle: `+ Text` onto a bubble parents at creation; dragging a text clear of
its bubble detaches it (world position frozen); dropping a free text into a
bubble parents it (`onUp` runs `syncTextParent` before the undo commit, so one
Ctrl+Z reverts); dragging a child moves it in the bubble's local frame;
corner-resize scales children's offsets and font sizes by the same no-drift
ratio. E2E note: with a child mid-bubble a centre pointerdown grabs the *child*
(topmost wins) — correct UX; the carry check grabs the bubble clear of it.

## 7. Testing & quality (kept current per AGENTS.md)

| Layer | What | Tooling |
|---|---|---|
| Unit | format round-trip, scene math, hit-testing, undo algebra, dynamics mapping | Vitest |
| **Golden-image stroke tests** | fixed input-event recordings → rendered output vs. stored PNG (brush engine regressions catch real-world breakage) | Vitest + node-canvas/headless Chrome |
| Input replay | recorded Apple Pencil / S Pen `.ptrace` sessions replayed through the pipeline; assert dab output | custom, in `packages/engine/testdata` |
| E2E | bookshelf→book→page→draw→cell→export happy paths; **synthetic PointerEvents with pressure** | Playwright (Chromium + WebKit) |
| Perf | stylus-lab latency harness; frame budget assertions; memory ceiling on 100-page books | custom + trace review |
| Device matrix | real iPad Safari/WKWebView (TestFlight build with stylus-lab), Android tablet, Chrome/Firefox/Safari desktop | manual, checklist in `docs/testing/device-matrix.md` |

Recorded device traces from the iPad (M6) get committed as regression fixtures.

---

## 8. Build & distribution

- **Dev**: browser only (`pnpm dev`). Linux dev box — Android builds need nothing extra.
- **Android**: `apps/mobile` Capacitor → APK/AAB from Linux. Play Console $25 one-time.
- **iPad**: needs Apple Developer Program ($99/yr) + a Mac for Xcode build/signing. No local Mac → **rented Mac** options: GitHub Actions macOS runners (build+sign via fastlane; private repo minutes ~$0.08/min), or on-demand Mac rental (Scaleway/MacinCloud/MacStadium) for interactive debugging. First iPad test = **TestFlight build of `apps/stylus-lab`** before the app itself ships anything.
- **Desktop**: Electron (auto-update, share targets, SFTP). Tauri migration evaluated post-v1 if size matters.
- CI: **planned local-first (user decision 2026-12-07): a local git server on the user's NAS plus a self-hosted runner/server from the same NAS** — no cloud dependency; offline-first all the way down. The committed `.github/workflows/ci.yml` (GH Actions syntax) is the starting point: it ports to Gitea Actions as-is if the NAS runs Gitea, and should grow an E2E job (browser inside the runner image — the repo `Dockerfile` shows the pattern) beyond today's install+build+test. GitHub-hosted Actions remain an optional mirror; the rented-Mac macOS job for iPad builds stays manual until then.
- Monorepo layout: `apps/web`, `apps/stylus-lab`, `packages/engine`, `packages/format`, `packages/ui`, later `apps/mobile`, `apps/desktop`.

---

## 9. Roadmap

- **M0 — Foundations (browser):** ✅ code-complete 2026-12-06 — pnpm monorepo scaffold, CI, `apps/stylus-lab` probe page (smoke-tested in Chromium: capabilities, pen sample flow, stats, export all verified), `.gpen` v0 format + 23 unit tests green. ⏳ pending: live runs on user's stylus hardware + browsers (fills device matrix).
- **M1 — Engine core:** ✅ complete 2026-12-06 — input pipeline (coalesced expansion, streamline, incremental dabbing with cross-event spacing carry), tiled RGBA raster (256px tiles, software stamping), brush v1 core pack (pen/pencil/soft brush/eraser/fill, declarative `ToolSpec` dynamics incl. velocity taper + grain), tile-diff undo/redo, debounced incremental autosave with OPFS crash recovery (PNG codec). Verified: 49 unit tests + deterministic browser E2E (stroke → save → reload → restore, canvas pixel-identical). ⏳ pending: stylus-lab latency recheck with the real pipeline on hardware (folds into M0's device runs).
- **M2 — Books & cells:** ✅ complete 2026-12-06 — bookshelf (create/delete books, cover thumbs, first-page templates), book editor (page thumbs, add/duplicate/remove pages, apply/save user templates), cell designer (select/move/resize/drag-vertex/edit, freehand cells by dragging empty space, border styles solid/calligraphy/jagged/dashed, per-cell clip toggle), cell edit mode (double-click or drawings menu → cell's own canvas; drawings compose back through the cell transformed+clipped), cell view transform (alt-drag/alt-wheel, touch 1-finger/2-finger pinch), drawings side menu (every page + cell canvas). Verified: 76 unit tests + 23-check headless-Chromium E2E (`pnpm test:e2e`): draw→clip→save→reload→restore, cell canvas→composite→transform→persist cycles. M2 leftovers closed 2026-12-07: cell view **rotation** (rotate-handle drag about the cell center, Shift snaps 15°; touch two-finger twist composed with pinch-zoom; engine `rotateCellView` is anchor-invariant + unit-tested) and border **width/color + calligraphy nib-angle** toolbar controls (vector-undoable) — verified: 153 unit tests + 36-check M2 E2E (124 total).
- **M3 — Toolset:** ✅ complete 2026-12-06 — full core pack (10 tools: pen/pencil/soft brush/eraser/fill + **Pastel, Chalk, Flat Brush, Airbrush, Stamp**), three new deterministic software dab renderers (spray/ribbon/stamp-image), declarative **tool-pack format** (validated manifest → ToolSpec, `ToolRegistry`, `.gtoolkit` zip import/export via fflate — third-party packs need no JS), **stamp maker** (scratch-canvas editor → auto-trim → PNG + meta via `StampStore`, picker wired to the stamp tool), pack import adds working tools to the toolbar. Verified: 98 unit tests (22 new) + 22-check E2E (`pnpm test:e2e` runs the M2 + M3 specs, 45 checks total).
- **M4 — Lettering:** ✅ complete 2026-12-06 — letter mode (`L`): balloons (ellipse; opaque/**transparent** fill; border+lettering; **fill/border color controls**) and text objects; **tails** (pointed/rounded/thought/shout, deterministic geometry, draggable anchor); lettering styles (size/color/bold/all-caps/align/auto-fit/outline) + **style presets** (Plain/Inked/SFX/Outline — pure generators per §3.2 "preset generators fed from the same style registry"); selection + move + corner-resize + rotate + tail-anchor manipulation; **inline text editing** (double-click → textarea overlay); **contain-in-cell** clip; **clipboard across drawings** (select-mode rect: Ctrl+C/X/V raster copy/cut/paste into any page or cell canvas; object clipboard page→page with fresh ids); Ctrl+S save. Verified: 137 unit tests + 34-check E2E (M4 18 + M4b 16). Deferred (HANDOVER): flip H/V (visually inert for symmetric balloon shapes), auto-balance niceties (re-wrap-on-resize already satisfied by draw-time auto-fit), raster-paste undo.
- **M5 — Output & storage:** ✅ export + storage providers complete 2026-12-06 — **PNG page / CBZ book / PDF book / webtoon vertical strip** exports (dpi presets 72/150/300, JPEG quality presets, §6.15 strip) + **storage systems** (`#/storage` setup page): unlimited configurations of local disk (default; OPFS, optional real Documents folder via File System Access API), WebDAV (full client, tested against a real server), Google Drive (OAuth client-ID config + drive.file scope; connect flow wired), iCloud (iOS-gated, ships with M6). External systems ask for the target directory (default `gutterpen`), test-connection creates it; export dialog + full backup have a destination dropdown, an add-storage link, and email/share-as-zip (Web Share, download fallback). Verified: 129 unit tests + 16-check storage E2E (CBZ/backup asserted server-side on a live test WebDAV server). ⏳ remaining: real-GDrive-credentials validation (needs a Google OAuth client), iCloud + mobile GDrive auto-suggest (M6), share/reader view (hosting decision). DESIGN §5.
- **M6 — Mobile:** Capacitor Android → iPad via rented Mac + TestFlight; stylus-lab on real devices; device matrix green. **UI spec ready: §6.26** — portrait-tablet audit vs platform-design-skills (ipados/android/web packs) + target layout + acceptance checklist (2026-12-07).
- **M7 — Desktop + server-ready:** ✅ shell + SFTP complete 2026-12-06 — `apps/desktop` (Electron 45): loopback static server serving the built web app (normal browser behavior: OPFS, fetch — no UI duplication), context-isolated preload bridge (SFTP test/write + native Save-as… dialog), **SFTP storage kind** (desktop-only; ssh2 with an injectable connector — logic unit-tested without a server; `GPEN_DEV_URL` for vite HMR dev). ⏳ remaining: Pencil double-tap plugin (iOS-native — ships with M6), account/sync interface freeze (design task). DESIGN §2.

## 10. Open questions

1. Page raster resolution standard (e.g. 300 dpi US-comic ≈ 2200×3400 px vs. higher for zoom editing) — decide in M1 perf spike.
2. Cell canvas size policy: fixed oversize canvas per cell vs. allocate-on-edit.
3. v1 web deployment: static hosting + Service Worker PWA — where does it live?
4. Monetization split (free vs. pro tool packs) — deferred.
5. Server/sync protocol (future project) — keep change-log format honest enough that sync is bolt-on; revisit at M5.
6. Desktop stylus hardware inventory: which devices (pen tablet vs. pen display vs. pen PC), brand/driver, and X11 vs. Wayland on the Linux dev box — answered in M0 via stylus-lab.

## 11. Decision log

- 2026-12-06 — Stack: TS+Vite monorepo, custom hybrid canvas engine (Canvas2D→WebGL2 behind interface), React UI shell, Capacitor (iOS/Android), Electron desktop (Tauri revisited post-v1). Rejected: Flutter, RN+Skia, tldraw/Excalidraw bases, PWA-only.
- 2026-12-06 — First deliverable is `apps/stylus-lab` (probe + latency + device matrix tool).
- 2026-12-06 — Third-party tool packs are declarative (JSON+assets); no JS plugin execution in v1.
- 2026-12-06 — **Desktop stylus is a first-class target**: graphics tablets/pen displays/Surface pens via Pointer Events (pressure+tilt) in all desktop browsers + Electron; Windows Ink driver requirement; `pointerrawupdate` when available (Chrome/Edge/FF, not Safari); barrel/eraser-end remapping; native Wacom-SDK module held as evidence-gated escape hatch.
- 2026-12-06 (M1) — **Raster engine renders into plain RGBA tile buffers** (software stamping, straight alpha), Canvas2D is only a compositor (`putImageData` tiles → offscreen page raster → transformed `drawImage`). Rationale: renderer-agnostic (WebGL2 later without touching doc semantics), fully deterministic in Node tests. Undo stores per-tile before-images captured via grid batch hook; redo re-renders recorded samples deterministically.
- 2026-12-06 (M1) — **Autosave snapshots tiles at queue time**, not save time (live buffers get reused by later strokes). **A failed/empty restore must never overwrite a stored doc** (seed-save only when no doc was restored). Both were live bugs caught by browser E2E.
- 2026-12-06 (M1) — Headless/hidden tabs throttle rAF to zero frames: apps keep `drawFrame()` callable (visibilitychange + E2E handle `window.__gpen`). Browser E2E must call it explicitly instead of sleeping.
- 2026-12-06 (M2) — **Cell canvases composite through the page in the app compositor** (apps/web/src/lib/compositor.ts): each cell's raster is drawn clipped to its path under the cell's view transform matrix (`q = s·R(θ)·(p − t)`, matching the engine's `canvasToPage`). Cell rasters are lazily loaded from persistence and cached per doc; the cache entry is shared between the page display and the cell's own editing surface, so edits appear immediately on return. Page-view clip union uses ONE path with normalized winding (per-cell `beginPath` would silently drop all but the last cell).
- 2026-12-06 (M2) — **The compositor consumes `BookEditor.flushDirty`, it must NOT poll `grid.takeDirty()`**: `Page.appendStroke` drains the grid's dirty set into the editor for autosave, so a polling compositor always sees an empty set and strokes never blit (found via E2E). Dirty tiles flow: `Page` → `BookEditor.dirtyByDoc` → `flushDirty` → autosave snapshot + compositor blit, one source.
- 2026-12-06 (M2) — **CanvasView's effect depends on `[editor]` only.** Every React re-render "bump" previously re-ran the effect, discarding the warm raster cache and forcing disk reloads (flicker + races). The frame loop reads all scene state live from the editor; React chrome re-renders separately.
- 2026-12-06 (M2) — Cell view-transform gestures (cells mode + selected cell): alt-drag pans / alt-wheel zooms on desktop, 1-finger pan / 2-finger pinch on touch; zoom anchors the cell center. Page view keeps space/middle/wheel. Rotation of the cell view is data-model-ready (engine `CellTransform.rotation`) but not yet gesture-bound.
- 2026-12-06 (M2) — **E2E harness committed** (`e2e/`): `pnpm test:e2e` = vite preview of the production build + playwright-core against a system Chromium-family browser (GPEN_E2E_BROWSER override). Specs use synthetic PointerEvents (pressure) + the `window.__gpen` handle; pixel assertions read the visible canvas.
- 2026-12-06 (M3) — **New dab renderers are deterministic software stamps**: `sprayDab` (uniform-disk points via `hash01`, alpha falls off toward the rim — redo-safe), `ribbonDab` (ellipse along the dab's stroke angle; `Dab.angle` now carried through DabWalk/samplesToDabs), `stampImageDab` (user mask, nearest-neighbor, opacity-scaled). All share `deposit()` (the source-over/destination-out blend extracted from `stampDab`).
- 2026-12-06 (M3) — **Redo must reproduce exactly what the live path drew**: `samplesToDabs`' closing tip dab was never stamped live, so redo rendered one extra dab (visible with wide-spaced stamp dabs). `renderStrokeDabs(..., final=false)` from `Page`'s redo; undo/redo cycles are now pixel-exact for every renderer.
- 2026-12-06 (M3) — **Tool packs implement the DESIGN §4.2 schema the engine supports**: declarative manifest (`renderer`, `dynamics`, `spray`/`ribbon`/`stamp`/`fill` params) → validated `compilePack` → `ToolSpec`; `dynamicsSource` (tilt/azimuth/time) reserved, no JS execution. `.gtoolkit` = zip (`manifest.json` + `assets/<id>.png`), deterministic entry order like `.gpen`. Core pack ships as registry seed; imported packs register at runtime and appear in the toolbar.
- 2026-12-06 (M3) — **Stamp mask flow**: the app decodes stamp PNGs (TileCodec) into `StampMask`s and feeds `Page.setStampMask`; user picks take precedence over pack-asset stamps; a stroke's redo captures its mask at `endStroke` (redo replays the stamp the stroke actually used). Stamp maker auto-trims to the alpha bbox; `tileable` is metadata-only in v1 (texture tiling lands with the M3+ texture pass).
- 2026-12-06 (M4) — **Lettering is a topmost vector layer in the app compositor** (`topObjects` in `drawFrame`): balloons draw tail→body→lettering under a rotation about the box center; text objects draw wrapped lettering at their measured box. Engine side is pure data + geometry (`objects/`: balloon polygon/hit-test, deterministic `tailPolylines` per style, `wrapText`/`fitFontSize` with injected measure functions — unit-testable in Node).
- 2026-12-06 (M4) — **contain-in-cell clips to the cell containing the object's center** (§3.2 wording is ambiguous; center-based is predictable — a balloon meant for a panel never spills over the gutter, and balloons outside cells are unaffected). Small-caps is approximated as uppercase at 0.82× size (canvas has no small-caps variant).
- 2026-12-06 (M4) — **Letter edits are not in the raster undo stack** (parity with the M2 cell designer; §3.4's full command-pattern undo across vector surfaces stays open). Text editing uses an inline textarea overlay (double-click; Enter/blur commits, Escape cancels); text objects re-measure w/h on commit so hit-testing stays honest.
- 2026-12-06 (M4 tail) — **Clipboard is module-scoped and holds two clip kinds** (raster rect / vector objects): raster copy/cut via engine region ops (`extractRect`/`blitRaster`/`eraseRect` — straight-alpha, page-clipped, unit-tested), paste centered on the last-cursor hint (fallback: selection origin); object paste clones with fresh ids + 40px offset (tail anchors too). Cut/paste report tiles through `BookEditor.noteDirty` — the same dirty path as strokes (blit + autosave). **Raster paste is not undoable in v1** (would need History integration — tracked). Action feedback lives in `#msg`, separate from the autosave `#status` (the persist status hook was clobbering "cut"/"pasted" messages — found by E2E). Lettering presets are pure `apply(base) => styled` generators (§3.2 style-registry wording); flip H/V skipped for balloons (inert for symmetric shapes; data-model-ready if asymmetric balloons ever land).
- 2026-12-06 (vector undo) — **§3.4 undo now covers vector edits too**: `BookEditor` keeps a snapshot command stack (`commitVector`/`undoVector`/`redoVector`, scene JSON before/after, bounded 80) separate from the raster tile-diff `History`. **Undo is mode-aware**: cell-canvas surfaces and draw mode undo raster strokes; cells/letter modes undo vector edits — predictable, matches where the user is working. Gestures commit once at pointer-up (a drag = one undo step); same-label edits within 800 ms merge (color/slider drags). Covered: cell moves/resizes/vertices/freehand/border/clip/template-apply, object add/remove/move/resize/rotate/tail-anchor/style/text-edits. **Not covered in v1** (tracked): page add/remove/duplicate (book-level snapshots), cell view-transform gestures (view state, not scene), raster paste from the clipboard.
- 2026-12-06 (M7 desktop) — **Electron shell serves the web app from a loopback origin** (tiny static server for `apps/web/dist`) instead of `file://` — the app keeps normal browser behavior (OPFS, fetch, SW) with zero UI duplication; `GPEN_DEV_URL` switches to the vite dev server for HMR. Preload bridge is context-isolated (no `nodeIntegration`): `sftpTest`/`sftpWrite` + native Save-as… dialog (`desktop:save-file`). **SFTP is a desktop-only storage kind** — ssh2 lives in the main process behind an injectable `SftpConnector`, so mkdirp/error-mapping/write-path logic is unit-tested without a server; the storage setup page shows the kind only when the bridge is present. Electron 45 + ssh2/cpu-features build scripts allowed via `pnpm-workspace.yaml → allowBuilds`; electron binary fetched by `install.js` (GUI smoke runs on a real desktop — no display in the dev container).
- 2026-12-07 (CI/CD target) — **No cloud CI: the remote and the runner both live on the user's NAS** (local git server + self-hosted runner, user decision). Deferred until the NAS exists — commits stay clean and granular locally so the import is trivial. When it lands: push, adapt `ci.yml` to the server's CI dialect (Gitea Actions = GH Actions syntax), extend it with the E2E job (browser inside the runner image — `Dockerfile` pattern, keeps the runner host clean), and keep HANDOVER gates in sync. Rationale: offline-first product, offline-first toolchain; no dependency on a third party for the build/test story.
- 2026-12-06 (M5) — **Exports render through `paintPage`** (the compositor's document-content function, extracted from `drawFrame` so the live frame and the offscreen exporter share one code path — export == screen by construction). Open surfaces win over disk (authoritative grid, unsaved ink included). Working raster is treated as **300 dpi** (§10 open question #1 kept open): PDF keeps physical page size constant and varies only resolution (dpi presets) + JPEG quality; CBZ zips page PNGs in reading order via the engine (`makeCbz`, fflate). **pdf-lib added to apps/web** — the planned §5.4 dependency. Exporters are exposed on `window.__gpen` for byte-level E2E.
- 2026-12-06 (M5 storage) — **Configured storage systems are export/backup destinations, not the primary database.** The app keeps working in its own store (OPFS; optionally a real folder via File System Access API, handle persisted in IndexedDB, permission re-acquired on use) — swapping the primary store per-system would risk the offline-first guarantee for little gain now. `StorageTarget` (test/writeFile) unifies WebDAV (DOM-free client over fetch — PROPFIND/MKCOL/PUT/GET/DELETE, basic auth, unit-tested against a real in-memory server), Google Drive (implicit-flow OAuth popup, `drive.file` scope so GutterPen only sees its own files; tokens session-scoped, never persisted), and the local folder. **Backups exclude `storage/config.json`** (secrets stay local). Setup page shows platform-appropriate kinds only (iCloud iOS-gated → M6; mobile GDrive auto-suggest is an M6 Capacitor concern). Target dir (default `gutterpen`) is created during test-connection, per spec.
- 2026-12-07 (M2 leftovers) — **Cell view rotation is gesture-bound two ways**: a rotate handle above the selected cell's top-center (mouse/pen drag about the cell center; Shift snaps 15°) and a two-finger twist on touch (composed with the existing pinch-zoom, seam-safe angle delta). The math lives in the engine (`rotateCellView(cell, Δ, anchor)`: the canvas point shown at the anchor stays pinned — property `p' = a + R(Δ)(p − a)` — unit-tested in Node); the app only wires gestures + chrome. Like pan/zoom, view rotation stays **out of vector undo** (view state, not scene — tracked above) but persists with the book. Border **width/color + calligraphy nib-angle** get toolbar controls — the model (`CellBorder`) and renderer always supported them; only the UI was missing. These edits are vector-undoable via `commitVector`.
- 2026-12-07 (M6 UI spec) — **Portrait-tablet UI audited against the platform-design-skills rule packs** (Apple HIG / Material 3 / WCAG 2.2 — installed at `~/.claude/skills/{ipados,android,web}`; found via GitHub skill search, ★676 MIT). Findings + target layout + acceptance checklist in **§6.26**. Key decisions: drop `user-scalable=no` only after inputs go 16px; safe-area insets on topbar/toolbar are M6 blockers (toolbar currently sits under the home indicator); 44px minimum touch targets (48dp Android); side panel collapses below 64rem; multitasking (Split View/Slide Over/Stage Manager) required — never full-screen-only; book delete must not be hover-only. The audit also confirmed the input story is already tablet-ready (pressure+tilt, canvas `touch-action:none`, Ctrl+Cmd shortcuts, ResizeObserver) — the gap is chrome/layout/a11y, not the engine.
- 2026-12-07 (M6 quick wins) — **§6.26's browser-verifiable subset implemented ahead of M6** (all web tech, no native code). Choices: the topbar overflow menu is native `<details>/<summary>` (keyboard-accessible, zero state machinery; document-click listener closes on outside click); touch sizing is scoped to `@media (pointer: coarse)` so desktop stays compact; E2E flips `(pointer: coarse)` via CDP `Emulation.setTouchEmulationEnabled` (verified working in headless Edge). The new desktop-compactness check exposed a **latent layout bug**: topbar/toolbar buttons lacked `flex:none` — with bar content wider than the viewport (~1340px: 4 modes + 10 tools + undo/redo) they compressed into two-line boxes instead of `overflow-x:auto` scrolling (fixed: `flex:none; white-space:nowrap`). `user-scalable=no` removal landed together with the 16px inputs — the zoom-lock existed to suppress iOS focus auto-zoom, so removing it first would regress text entry.
- 2026-12-07 (a11y pass) — **Accessibility fixes ship with their E2E lock-in, same commit.** Second platform-design-skills pass (web 1.x accessibility/responsive/touch + ipados 9.1): every icon-only control gets an aria-label (delete buttons name the book/system they act on — WCAG 2.5.3 spirit), all six modals become `role="dialog" aria-modal` labeled, the drawing canvas gets the §6 item 20 `role="img"` hook (static label now; dynamic page-description stays M6 backlog), and a `:focus-visible` ring (2px, offset 2px, #8ab4ff) replaces reliance on UA defaults on the dark shell. Book cards — previously `div onclick` (web 1.1 anti-pattern) — become keyboard-operable (`role="button"`, tabIndex 0, Enter/Space) without restructuring the shelf grid. The new `e2e/a11y-keyboard.mjs` (26 checks) scans for unnamed controls on shelf/storage, verifies dialog semantics + autofocus, and drives the whole shortcut surface from the keyboard incl. a **pixel-exact undo/redo round-trip** (snapshots via `__gpen.drawFrame`). Deliberately deferred: focus trap/restore, landmarks, RTL/i18n, contrast-audit automation — M6/device-run material.
- 2026-12-08 (HiDPI canvas fix) — **Canvas CSS size must be explicit; `inset:0` alone is not enough.** `<canvas>` is a replaced element: with `position:absolute; inset:0` and no CSS width/height it uses its intrinsic size — the `width`/`height` **attributes**, which `resize()` sets to `clientSize × devicePixelRatio`. At dpr=1 that coincidentally matches the box; on scaled/HiDPI displays (common on Linux desktops and every modern tablet) the canvas laid out 1.25–2× too large, overflowed its wrap, and — being positioned — painted over the bottom toolbar, hiding it and eating its clicks. Fixed in both apps (`apps/web` `#view`, `apps/stylus-lab` canvases): explicit `width:100%; height:100%` + `overflow:hidden` on the wraps as a safety net; attribute size stays the backing store (drawing math untouched). Headless e2e defaults to dpr=1, which is why 161 checks missed it — `tablet-ui.mjs` now opens a `deviceScaleFactor: 2` context (canvas fits wrap; a toolbar button is the top element at its center). Debug helper kept at `e2e/debug-layout.mjs` (skipped by the runner, `DPR=n node e2e/debug-layout.mjs` measures the shell at three viewports).
- 2026-12-08 (cell-view clip outline + fixed-frame pan/zoom) — **The cell canvas shows its clip window as a grey dashed outline, and pan/zoom move the drawing under a screen-fixed outline.** User request: "the cell should be the cell regardless of the view … show a grey dotted line showing the shape of the cell … allow zooming and panning the drawing while the outline stays in place." Two parts. (1) **Outline**: `drawFrame` gains `cellOutline`; in cell-canvas view the compositor strokes `shapePolygon(cell.shape)` inverse-mapped via `pageToCanvas` (the region of the canvas that shows through the cell) in dashed `#8a8f98`. Cell view draws no dark borders, so the outline is the only mid-grey — the e2e counts grey pixels to assert it renders. (2) **Fixed-frame gestures**: the naive behaviour (alt-drag changes `cell.transform`, sliding the outline over the stationary canvas) reads as "the frame moves," the opposite of the ask. Since the canvas is fixed raster data rendered through the shared `view`, the only way to make the *drawing* move while the outline stays put is to change `cell.transform` (the real op — it decides what shows through the cell) **and compensate the viewport**: `keepOutlineFixed(orig, next, ox0, oy0, s0)` pins the cell-centre's canvas image and counter-scales `view.scale` by `next.scale/orig.scale`, so the inverse-mapped window keeps its exact screen position/size while the drawing slides/zooms beneath. Wired into alt-drag pan, two-finger pinch, and alt-wheel zoom (all now resolve the edited cell via `selectedCellForGesture` in cell view); compensation is absolute from the gesture-start view state, so no drift. Rotation is not compensated (the view has no rotation axis) and the rotate handle is unreachable in cell view. Verified by `e2e/cellview.mjs` (8 checks: outline renders; pan/zoom change the transform yet keep the outline anchor fixed and the view compensated) + `e2e/debug-cellview-gesture.mjs`. Sync itself (draw-in-cell → shows on page, persists across reload) was confirmed working and is covered by `e2e/debug-cellview.mjs`.
- 2026-12-08 (whole-app rotation) — **Orientation is a whole-app 90° rotation, not a reflow** (user decision after a clarifying question). The landscape-native layout turns via `#root.rotated` (swapped-axis fixed sizing + `translate(-50%,-50%) rotate(90deg)`) so it fills a portrait screen exactly; the transform doubles as the containing block that makes `position:fixed` modals rotate with the app. Coarse-pointer devices follow the orientation (portrait ⇒ 90°, physical turn drops the override); desktop keeps the ⟳ button authoritative across resizes. Window aspect (`matchMedia`) leads over `screen.orientation` because headless Chromium pins it to `landscape-primary` (untestable otherwise) and because filling the *window* is what the rotated layout needs; `screen.orientation` still contributes the hardware truth. See §6.27 + `e2e/rotation.mjs`.
- 2026-12-08 (centered composition) — **The editor is a centered, width-capped column; controls wrap the drawing area instead of stretching full-bleed.** `#editor` grid areas `"side top"/"side main"/"side tool"` + `max-width:1500px; margin:0 auto`; `#side` promoted out of `#main` to a full-height left column; topbar/toolbar span only the drawing column; `#shelf` capped+centered at 1200px. The clarifying question's answer was lost in migration, so the literal reading shipped (floating-panels variant logged in §6.28 as the alternative). Initial view deliberately left at `{0.35, 20, 20}` — centering the drawing on open would rewrite ~25 hardcoded view computations in six specs; follow-up candidate. See §6.28 + `e2e/layout.mjs`.
- 2026-12-08 (view controls + shortcuts) — **The viewport transform moved out of CanvasView into `lib/view.ts` so chrome can command it**, with full-width (sheet spans the view width, bottom overflows) as the open-and-orientation-change default per user request; toolbar gains Fit W / Fit H / zoom ± / percent dropdown, and `__gpen.viewReset()` keeps the e2e coordinate math deterministic. Portrait-ish layouts (rotated 90° or portrait window) wrap the bars and overlay the sidebar, with the bars z-ordered above the overlay after tablet-ui caught the overlay eating topbar clicks. **Keyboard shortcuts became a registry** (`lib/shortcuts.ts`) with a rebindable config page (`#/settings`, persisted `shortcuts.json`) replacing Editor's hardcoded key chain; combo normalization lowercases single chars and drops Shift under Ctrl+single-letter (preserving Ctrl+Shift+Z redo) — the a11y spec's pixel-exact Ctrl+Z check caught the original case mismatch immediately. See §6.29 + `e2e/viewcontrols.mjs`.
- 2026-12-08 (storage: WebDAV CORS reality + desktop proxy; Drive without per-user API setup) — user report: WebDAV "works every day" in native clients but fails to connect in the app. Diagnosis: **browser fetch is CORS-bound** — PROPFIND/PUT with an `Authorization` header trigger a preflight that most WebDAV servers never answer (native clients ignore CORS), so the request dies as an opaque `Failed to fetch`. Fixes: (1) `WebDavClient` refactored onto a transport-injectable `davRequest`; fetch failures now throw an actionable message (`describeFetchFailure`: CORS preflight, mixed content, untrusted cert, unreachable) instead of the opaque one; (2) **Electron main-process proxy** `desktop:dav-fetch` (Node fetch, no CORS bound) wired in as the client transport on desktop — WebDAV works there against servers with zero CORS config; (3) storage page gains a CORS help panel (nginx/Apache/Nextcloud snippets) and the Add-storage modal now closes on Escape (the e2e already pressed Escape expecting it); (4) `e2e/storage.mjs` grows a no-CORS server variant locking the message (18 checks). Google Drive without an API: an **in-app browser wrapper around the Drive web page was rejected** — Google blocks embedding (X-Frame-Options/CSP), there is no in-app browser inside a web page, and automating the Drive UI violates ToS and is fragile. Instead: (a) optional **build-time bundled client ID** (`VITE_GDRIVE_CLIENT_ID`) — the author creates the OAuth client once, end users only click Connect (client IDs are not secrets for web/installed apps); (b) documented **API-key-free path**: Google Drive for Desktop / rclone / Syncthing + the existing local-folder storage — the provider's own client syncs the app's folder. See §5.1 + `docs/tutorials/storage.md`.
- 2026-12-08 (LAN device testing + IndexedDB persistence fallback) — user wants to test the browser build on iPad/Android tablets over the same wifi. Two parts. (1) **`scripts/serve-lan.sh`** (`pnpm dev:lan` / `pnpm preview:lan`): serves apps/web on `0.0.0.0` with a predictable port (steps off busy ones), prints the localhost + LAN URLs to type into the device, firewall hint; `--preview` builds and serves the production bundle instead of the HMR dev server. (2) **The promised §5.1 IndexedDB fallback was missing**: `createStore()` went OPFS → MemoryStore, and a plain-http LAN origin is a non-secure context with no `navigator.storage` — so tablets would have run with *no persistence at all*. Implemented `IdbStore` (path-keyed object store, structured-cloned bytes) in the chain OPFS → IndexedDB → memory; `__gpenStoreInfo` exposes the winning backend and `__gpen.saveNow()` flushes saves for deterministic e2e. New `e2e/idb-fallback.mjs` (6 checks): control localhost origin gets OPFS; with `navigator.storage` killed the app reports `idb`, draws, and restores book + ink across reload. Known LAN-http limits (documented in the tutorial + device matrix): File System Access "real folder" storage unavailable, Google OAuth redirect origin must be authorized for the http origin, service workers/clipboard APIs inert.
- 2026-12-08 (sidebar tool accordion + slim view bar) — user request: "move the tool buttons from the bottom to a collapsable accordion panel at the bottom of the left page/cell bar; only the undo/redo and fit stuff should be at the bottom of the drawing area." The old bottom `Toolbar` split in two: **`ToolPalette`** (mode buttons Draw/Cells/Repeat/Letter/Select, cell-view "Back to page", the tool buttons, stamp picker/＋Stamp…/Packs…/⚙ Tool options…, LetterControls, select/cell hint text, and the selected-cell border controls) now renders inside `<details id="tools-accordion" open>` pinned to the **bottom of the `#side` sidebar** — native `<details>` like the topbar overflow menu (keyboard-accessible, zero state machinery, open by default so every existing e2e selector/click keeps working); **`Toolbar`** slimmed to Undo/Redo + separator + ViewControls (Fit W/H, zoom ±, percent). `#side` became a flex column: scrollable `#side-list` (pages + drawings) above, accordion `flex:none; max-height:48%` with its own scroll below; coarse-pointer summary gets a 44px target. Locked by `e2e/layout.mjs` +4 (accordion placement/default-open, slim bar contents, collapse hides tools, re-open). See §6.30.
- 2026-12-08 (cell management + touch designer gestures + gap/intersection) — user report: "unable to manage cells on the page … all cells should be selectable objects so they can be moved and resized, currently I can't move any of them" + configurable inter-cell space (0 = shared border) + intersection behaviour (choose front; behind clips; line follows the front curve with the gap). Root cause of "can't move": the touch branch of CanvasView's `onDown` returned early into pan/pinch for **every** touch pointer — the cell hit-test/drag path was mouse/pen-only, so on the tablets the user tests with, a finger on a cell panned the view instead of moving it. Fix: the designer interaction is now pointer-type agnostic (`beginCellsInteraction` / `applyCellDrag` / `finishCellDrag` shared by both paths; a second finger commits an in-flight drag before pinching). Management UI: drawings-menu rows carry −/⧉ (cells) and ＋ (page → shape-picker popup with stock shapes, custom-template dropdown, create-custom link); all undoable via `commitVector`. Gap/intersection: engine `offsetPolygon` (round-join outward offset, winding-independent) + `paintPage` per-layer evenodd exclusion clips against in-front cells offset by `book.meta.cellGap`, plus a hairline stroke of the offset outline as the gap line (gap 0 ⇒ shared border); z-order = cells array order with ⤒/⤓ palette buttons. Rollout caught a compositor crash mid-feature (`f.shape` on `{cell, raster}` layer wrappers instead of `f.cell.shape` — the rAF loop died to a blank canvas with no visible error; the pixel check plus a `pageerror` capture in `e2e/debug-gap.mjs` pinned it in minutes). Page raster keeps the union clip (gap clipping covers cell canvases only — logged limitation). See §6.31 + `e2e/cells-manage.mjs`.
- 2026-12-08 (icon tool grid + slide-out tool-options panel) — user request: GIMP-style square picture buttons instead of worded tool buttons, plus a slide-out vertical right panel with the current tool's settings. `ToolIcon` renders per-tool SVG silhouettes (droplet fallback for pack tools) in a wrapping `.tool-grid` of square buttons (34px / 44px coarse) with title/aria-label/aria-pressed; the ⚙ modal became `ToolOptionsPanel`, docked to the drawing area's right edge and sliding via transform (canvas never reflows; ⚙ edge tab + ✕ toggle; closed state `inert` so its controls leave the tab order). Same persisted `tools/overrides.json` mechanism, now live-editing while drawing. m3 repointed from modal selectors to `data-open` transitions +3 checks. See §6.32.
- 2026-12-08 (Custom cell rename + gap default 10 + builder size + pen lift) — four user asks in one pass. "Repeat cell builder" → **Custom cell** in every user-facing label (selectors unchanged). The inter-cell gap moves from a per-book `book.meta.cellGap` (default 0) to a **library-wide setting** (`settings/cells.json`, `DEFAULT_CELL_GAP = 10`) carried on `BookEditor` and read by the renderer + exporter; edited from the palette and a new **Cells** section on `#/settings` with **Reset to 10** — "remember the value you ask for and be resetable in the configuration page". Builder segment canvas 260×120 → 390×180 (1.5×, modal widened). Pen-lift bug: the segment canvas appended points on every pointermove once a stroke existed, so drawing never stopped on release — a `penDown` ref now gates moves (up/cancel clear it) and pressing again continues the segment. e2e: repeat-cell +1, cells-manage +4 (two races fixed along the way: OPFS createWritable truncates before writing so reads retry on empty buffers, and `__gpen` dies with the editor so the settings-page check aliases the store first). See §6.33.
- 2026-12-08 (sketch strokes + wrapped tiling + rotation) — two follow-ups on the Custom cell builder. (1) "Normal sketch area not a line-point connector": the pen-lift fix from §6.33 made press-again *continue* the polyline, which drew a connector when the user lifted and restarted elsewhere — the builder now stores independent `strokes: Pt[][]` (press = new stroke, moves append to the last while pressed), renders all of them (latest = the active segment in full ink, earlier faint), and `spec.segment` is the latest stroke only, so a connector is structurally impossible; template load seeds one stroke. (2) "Vertical lines should be the segment rotated 90° … so wrapped, with an advanced rotation option": `buildRepeatCell`'s rect kind now tiles **all four edges** in edge-local coordinates traversed clockwise (verticals read as the segment rotated 90°, band wraps corner-to-corner), and `RepeatCellSpec.rot` (builder select 0/90/180/270 CW) rotates the built polygon about its centre. Interpretation note: the per-edge 90° steps are delivered by edge-local tiling (the edge frame rotates with the edge); `rot` is the user-selectable global spin. Unit tests cover four-edge counts, the ±half-tile bbox growth, and the 90° bbox swap; repeat-cell e2e +3 and the rect point-count check moved to 4·R·48. See §6.34.
- 2026-12-08 (export feedback + re-entry guard) — user report: PDF export gave no visible indication it was running, so repeated clicks queued duplicate downloads and the browser warned. The Export modal now shows an in-dialog progress line ("Exporting PDF — page 3/12…") fed by a new `PdfOptions.onProgress` hook, disables every export button (and backdrop-close) while one is in flight, and `runExport` guards re-entry through a **synchronous ref** — React state flushes after the tick, so a same-task double-click would otherwise start two exports. m5 +4 checks (progress visible, busy state, re-enable, exactly one download from a double-click). See §6.35.
- 2026-12-08 (long-press tool settings popup) — user wants a second way into per-tool settings: long-press a tool button (450ms, <10px movement) opens a roomy popup with that tool's size/colour/spacing/smoothing + renderer-specific control + reset, editing the same persisted overrides as the slide-out panel; clicking off (backdrop), Escape, ✕ or Done closes it while the controls inside stay usable. A quick tap still selects; a fired long-press suppresses the follow-up select click, and `contextmenu` is prevented so OS long-press menus can't steal the gesture. The gesture exposed a silent defect — `onLongPressTool` was added to ToolPalette's prop *type* but not its destructured params, and apps/web's build (vite-only) never typechecked, so it shipped as `ReferenceError` until the e2e caught it. Fixed by destructuring the prop, and **apps/web's build now runs `tsc --noEmit` first** (root `typecheck` always assumed this), which also surfaced and fixed union-narrowing errors left by the §6.31 drag refactor (const capture in `applyCellDrag`). m3 +4 checks. See §6.36.
- 2026-12-08 (magic select + smudge; GIMP palette mapping) — user wants GIMP-parity: a magic select that grabs a shape's perimeter for copy/paste of complex shapes, and "mirror the tool pallet of gimp… missing the smudge tool". Magic select ships as tool `core.magic` (wand icon): CanvasView intercepts its pointerdowns before any paint path and turns the topmost cell shape under the pointer into `editor.selectionShape` (dashed blue perimeter; miss clears; rect drag replaces); Ctrl+C/X route through new `copyShapeSelection` backed by engine `extractShape`/`eraseShape` (tight straight-alpha clip inside the polygon / erase-inside for cut); Ctrl+V unchanged. Smudge ships as tool `core.smudge` with a new stateless `"smudge"` dab renderer (copies the disk behind each dab along the stroke direction, source-over blend — live and redo identical); RENDERERS whitelist + smoke test updated (smudge needs existing ink) and a unit test asserts the ink centroid shifts with the drag. DESIGN §6.37 also records the GIMP→GutterPen palette mapping and the unmapped roadmap list (lasso, path, dodge/burn, blur, sponge, clone, picker, measure, crop, transform, align). Two measurement bugs fixed on the way: the m3 whole-canvas pixel scans counted transparent margin as ink (alpha gate added) and the smoke test needed a base coat for smudge. See §6.37.
- 2026-12-08 (magic-select visibility + tool cursors) — user on a laptop touchpad reports magic select "isnt doing anything"; headless repro with real mouse events works (selection state + outline screenshot-verified), so the residual gap is input-type + diagnosability: some Linux touchpad/driver configs deliver taps as pointerType "touch" (BTN_TOUCH), which the pre-6.37b build panned on instead of selecting. Shipped: (1) status-line feedback via a new CanvasView `notify` prop so every magic click reports what happened; (2) marching-ants perimeter (animated lineDashOffset over a white halo) so a live selection is unmistakable, and the wand now selects the cell being edited from inside a cell canvas; (3) tool-icon mouse cursors — new `toolCursors.ts` renders each tool glyph as a 24x24 SVG data-URI cursor (white halo + dark ink, per-tool hotspot at the contact point), swapped on the canvas when the tool changes; SVG cursors are Chromium/Firefox-only so the CSS falls back to `crosshair` for Safari. m3 +2. See 6.37c.
- 2026-12-08 (content-aware magic select + selection effects) — user clarified the wand must select the drawn ink (the house), not the panel: "it should select the perimeter of the drawn line/object inside of the cell… let me copy, paste, and apply effects (shrink, grow, change color, stretch, invert, rotate, flip) to the selected object". Shipped GIMP fuzzy-select parity: new engine raster/selection.ts — SelMask (page-space pixel mask + tight bounds + precomputed boundary pixels for marching ants), floodSelect (seeded 8-connected BFS over seed-colour ink at tolerance 48 + gap bridging that crosses empty gaps <= 6px and then follows contiguous same-colour ink indefinitely, so a house drawn in near-touching strokes selects as one object), grow/shrink morphology, and extract/erase/recolor (alpha-preserving)/invert/flip/rotate/stretch pixel ops, all dirty-rect tracked. App: editor.selectionMask; wand click floods the grid under the pointer; copy/cut/paste/Delete/Escape route through the mask; new floating #selection-bar toolbar with every effect + clear. Three bugs found and fixed while locking in: grow/shrink returned scratch-coordinate masks (positions jumped to the page corner — unit tests now pin positions and the dilation scan is full-range); the m3 harness lacked the canvas-rect offset for mouse clicks (the old shape-based check had passed by luck); the Delete check now asserts grid alpha because marching ants pollute a canvas ink count. DESIGN 6.38.
- 2026-12-08 (selection colour chooser + wand cursor) — two user follow-ups on the selection toolbar: the recolor button silently applied the current tool colour with no way to choose, and the wand's icon cursor should be the normal pointer instead. Shipped: the 🎨 button is now a native `<input type="color">` styled as a toolbar button (swatch = active tool colour) that recolors the selection on confirm (alpha-preserving); `toolCursors.ts` drops the magic glyph so `core.magic` resolves to `default` — selection tools get the system arrow, painting tools keep icon cursors. m3 +2 (49). DESIGN 6.38b.
- 2026-12-08 (cell creation + wand blocking) — user: "I created a cell on the third page but I can't select and move it". Two compounding causes: (1) AddCellModal set selectedCellId but left the mode at draw, where the selection chrome never renders and drags only paint — creating a cell now switches to cells mode so it is immediately selectable/movable; (2) the page tool persists across modes (the tool grid is draw/cell-canvas-only by design), so with the wand active from magic-select testing every pointerdown in cells mode hit the magic intercept before beginCellsInteraction — tryMagicSelect now yields in cells/letter modes and the cell-canvas branch guards against the wand painting. Lock-in: cells-manage +2 (lands-in-cells-mode; wand-persisted touch drag still moves +100px). DESIGN 6.38c.
- 2026-12-08 (cell-row navigation + shape presets + builder tiling) — four user requests: child cell rows show just the cell number (no page label); clicking a cell row opens its page, enters cells mode, selects and centres the cell (ready to move/resize/edit borders — the cell canvas stays one double-click away); the add-cell popup gains triangle + trapezoid presets; and the custom-segment builder "wasn't laying them end to end, it was doing a strange wrapping" — root cause: unitProfile normalised the deviation by the drawn bbox HEIGHT, so tiling amplified it by spanX/spanY (a gentle 10:1 wave became a +/-0.5-tile zigzag tangle). It now normalises by the drawn WIDTH (clamped +/-0.5) so tiles keep the drawn aspect, plus an edges selector for rect cells (all four, the 6.34 default, or top-only closed with straight sides). Lock-in: engine +2 (aspect regression, edges=1 geometry), repeat-cell +2 (selector + top-only creation), cells-manage +2 (row label, row-click navigation/centring); m2 section 9 rewritten for the new row contract, with viewReset + a Draw-button click so the fixed-coordinate sections after it stay deterministic. DESIGN 6.38d.
- 2026-12-08 (navigation determinism + resize/rotate handles) — user: row-button navigation is "pretty flakey" and they still can't see how to resize or rotate a cell. Fixes: openPage/openCellCanvas take an openSeq generation so rapid row clicks land on the LAST clicked page (and callers bail when superseded); page rows fitWidth after opening; cell rows fit + centre deterministically. Resize became visible: selected rect/ellipse cells draw four white corner squares, and a grab on the selected cell's corner/edge resizes even exactly on the outline (pointInShape is boundary-ambiguous — without the nearCellEdge fallback, grabbing a corner spawned a stray freehand cell; the new e2e grabs the exact corner and caught it). Rotate became real: the blue top-centre handle still turns the cell VIEW, and a new orange disc beyond the top-right corner rotates the cell SHAPE via engine rotateCellShape (rect/ellipse convert to freehand polygons; Shift snaps 15°; rides the cellDrag undo/save path). Lock-in: engine +3, cells-manage +2 (284 e2e). DESIGN 6.38e.
- 2026-12-08 (multi-use knob + outline popup + texture) — user: make the blue knob multi-use (drag left/right to rotate, towards/away to shrink/grow) so the orange one is not needed, keep the vertex handles, and long-press the knob (no movement) for a popup with outline thickness/color/pattern/texture, saved segment templates, or draw-a-new. Shipped: the knob decomposes a plain drag into angular (rotate shape, Shift snaps 15°) + radial (grow/shrink, clamped 0.1-10) components applied to the gesture-start shape; a pure radial drag keeps the kind (rotateCellShape no-ops at ~0); Alt+knob-drag keeps the legacy cell-VIEW rotation and the knob hit is exempted from both alt-pan blocks that used to swallow it; the orange handle is gone. Long-press (450ms, <10px) opens the cell-outline popup: thickness/colour/pattern + a new CellBorder.texture flag (deterministic hash jitter in borderPolylines — flows through render and export), saved segment templates (built shape replaces the outline, fitShapeToBox), and Draw-new which opens the builder in replace mode. Every edit is one undo step. Lock-in: engine +3, cells-manage 20→25, m2 rotation checks re-pointed at Alt+knob. DESIGN 6.38f.
- 2026-12-08 (overlap gap lines + bubble lock-in) — user: when a cell infiltrates another the UNDER one should draw the separation line parallel to the shape at the default gap, with the under cell's border width; the gap must be removable (no line then). And bubbles should move/resize like cells and be able to sit outside of and above cells. The gap line used to be a 1px hairline in the FRONT cell's colour; it is now drawn by the behind cell at its own border width and colour, path = the front outline offset by gap + width/2 so the full-width line sits just outside the clip hole; gap 0 (existing 0-32 setting) or a borderless behind cell draws none. Bubbles: probes proved move/resize already work in Letter mode (body drag, corner handles, rotate knob, tail anchor) and the lettering layer draws over cells with containInCell off by default — so the request became a lock-in: two pixel checks show a straddling bubble rendering pure white outside the cell and over its border. Probe fixes while locking in: the old gap e2e sampled the new line's antialiased rim (moved to the solid core); the bubble outside-sample sat on the page outline (moved inside the page). DESIGN 6.38g.
- 2026-12-08 (§6.38h) — **clicking a bubble in any mode flips to Letter mode and starts the manipulation in the same gesture** (the letter branch falls through), with the same grab on touch; object drags extracted to a shared `applyObjDrag` (bubbles draggable by finger now). Corner-resize scales `text.fontSize` by the width ratio from the gesture-start object (no drift) — lettering already followed move/rotate via the rotated frame. Long-press (450 ms) on a page thumb / Add-page opens a stock page-template popup; Blank is one of the options; from a thumb it re-templates that page in one undo step.
- 2026-12-08 (§6.38i) — **text objects are children of bubbles**: `TextObject.parent {id, dx, dy}` in the bubble's unrotated frame; `+ Text` onto a bubble parents it, drag-out detaches, drop-in parents (one undo step), child drags run in the bubble's local frame, corner-resize scales children's offsets + fonts. Move and rotate follow via the local frame with no extra code. E2E must grab the bubble clear of its child (topmost wins).
- 2026-12-08 (review phase 1 — SECURITY) — remediation pass from REVIEW_HANDOFF.md on branch `review_handoff`: SEC-01 static server resolves against the root and requires a `root+sep` boundary (sibling-prefix traversal 403s); SEC-02 Electron sandbox + will-navigate/window-open lock + IPC sender origin guard + dav-fetch limited to http(s) and WebDAV methods + CSP meta on the web app (all 15 E2E specs pass under it); SEC-03 TOFU SSH host-key pinning (known-hosts JSON under userData, fingerprint surfaced in sftpTest, changed key rejects with an actionable SftpError); SEC-04 bounded unzip (500 entries / 32 MB .gtoolkit / 256 MB .gpen, cap enforced in fflate's pre-decompression filter), `Number.isFinite` in range/taper/color validation, reserved `core` id + `core.` prefix rejected for external packs, proto-safe asset maps; SEC-05 OAuth `state` CSRF nonce (sessionStorage, constant-time verify in popup callback and opener), Drive query escaping (backslash before quote, encoded ids). Desktop credentials stay in the app store: on headless Linux there is no OS keyring, and the OPFS/IDB boundary is documented as the trust edge (safeStorage encryption deferred — browser-first rule).
- 2026-12-08 (review phase 2 — ENGINE & STORAGE) — REVIEW_HANDOFF.md phase 2: BUG-02 Drive multipart uploads hit `upload/drive/v3` and `test()` uses `/about?fields=user`; BUG-04 flood-select gap bridging is now a bounded wave (empty paper propagates ≤ gap px, matching components flood at distance 0, no global idle reset — an unrelated stroke 100 px away stays out); BUG-06 `saveNow()` serializes through an in-flight chain and keeps pending tiles until their write succeeds (newer markDirty snapshots survive), and `OpfsStore.read` only returns null for NotFound/TypeMismatch; BUG-10 rounded tails walk p1→ctrl1→a→ctrl2→p2 (no bowtie) with per-side control points, shout drops the bogus `.reverse()`, `fitFontSize` also fits line width; BUG-11 `growMask` floors r, clamps into page bounds, `edgesOf` masks both halves of the packed coord; BUG-13 `deleteBook`/`removePage` purge their `docs/` trees (awaiting in-flight saves first), `removePage` drops the page's undo entries and cancels its debounce timer; BUG-18 tiles round-trip through a new straight-alpha PNG codec (`pngStraight.ts`, fflate zlib, all five scanline filters on decode) — bit-exact for every alpha; BUG-19.5 dab 0 carries no angle in `samplesToDabs` so live == redo; IMP-02 `PageVector.cells/objects` typed `Cell[]`/`TopObject[]` (casts gone) + `crypto.randomUUID()` book/template/stamp ids; IMP-03 one canonical `list(dir)` contract (`normalizeListDir`) across Memory/Idb/Opfs stores with a contract test.
- 2026-12-08 (review round 2 — Batch A) — re-review regressions fixed: NEW-01/BUG-18 `decodePngStraight` validates every chunk length, IHDR shape (len 13, bitDepth 8, colorType 6, non-interlaced), a `maxDim` dimension cap **before** allocating, IDAT compressed cap, inflated-size match and filter bytes ≤ 4; `stampPngToMask` falls back to a dimension-capped `createImageBitmap` for RGB/grayscale/palette pack PNGs. BUG-11 `growMask` clipping rewritten with an explicit shift (`x0/y0` clamped ≥ 0 unconditionally, `cw/ch` from the clipped span) so a clipped scratch never slices past row ends, and `growSelection` passes the page bounds in the live app. SEC-02 origin checks use `new URL().origin` equality (`isSameOrigin` in `netguard.ts`, also guarding `will-navigate` + the OAuth window-open) instead of `startsWith`; malformed percent-encoding answers 400; pure guards unit-tested. SEC-03 `defaultKnownHosts()` falls back to a process-scoped in-memory store, never a predictable `/tmp` file.
- 2026-12-08 (review round 2 — Batch B) — remaining app bugs: BUG-12 Escape closes **every** modal/popup through an `escRef` closers ref (no stale closures, `eslint-disable` removed), export modal closes only when not `exporting`, SidePanel's page-template popup included; BUG-16 `saveAll()` ends in-progress strokes and drains `dirtyByDoc` into `markDirty` before saving, CanvasView unmount flushes a pending cell-view `saveBook`, `pagehide`/`visibilitychange` flush the editor; BUG-17 "Save as template" is a real accessible modal (no `window.prompt()` — absent in Electron), `exportCorePack` + stylus-lab `download` use deferred-revoke downloads; BUG-19.3 concurrent `ensureSurface` calls share one in-flight load; BUG-19.4 StampEditor checkerboard moved to CSS (the `putImageData` pass erased it), wand/stamp filtered from its brush list; BUG-09 `Command` carries `onUndo`/`onRedo` so flip/rotate/stretch restore the selection mask with the pixels, redundant `noteDirty` calls removed; BUG-01 `canvasLocalPoint()` in `orientation.ts` is the single rotated-coord helper for CanvasView + RepeatCellBuilder + StampEditor, with a rotation E2E proving strokes land at the touched page point under 90°.
- 2026-12-08 (review round 3 — regression locks) — new `e2e/r2-lock.mjs` (20 checks) locks BUG-03 (45deg balloon pixel probes both sides), BUG-07 (drawFrame/visibilitychange do not multiply the rAF loop), BUG-08 (imported pack stamp renders as a bar; the in-spec zip/PNG fixture builders must be little-endian — a big-endian DataView bug cost a round), BUG-09 (selection-mask dims round-trip undo/redo), BUG-12 (Escape closes every modal, including while a modal input is focused), BUG-14 parenting (move, inline editor over the moved child, paste remaps the parent id), BUG-17 (template modal, no native prompt), BUG-19.3/19.4 (concurrent openPage = one surface load; stamp-editor brush list), and the BUG-16 unmount `saveAll()` flush (hash navigation fires neither pagehide nor visibilitychange) — though BUG-16's remount e2e is still red headless and stays open, as does the BUG-14 delete-children pair (Delete-dispatch no-op under test). BUG-15's offset logic moved to `canvasLocalSample` in engine `probe.ts` with unit tests.
- 2026-12-08 (review round 4) — PERF-05: `pdf-lib` is now a dynamic import inside `exportBookPdfBytes`, dropping the initial web bundle under Vite's 500 kB warning (m5 export e2e green). Round-4 investigations recorded, items left open with reasons: **BUG-14 delete pair** — e2e diagnostics show `editor.selectedObjectId` is cleared asynchronously between selection and the Delete press (mode sticks, selection does not), so the key path no-ops under test; needs a focused session on selection lifetime. **BUG-16 remount** — diagnostics show the stroke never lands (`pre=0`) because the spec strokes the page created by the BUG-19.3 check while the remounted editor reopens pageOrder[0]; the unmount `saveAll()` flush itself is in place; needs a spec fix (stroke the first page or reopen the stroked page). **BUG-05** — an in-`evaluate` cell-canvas seed writes tiles under the literal `canvasDocId` while the exporter reads the computed cell doc id; the parity test needs a UI-driven stroke.
- 2026-12-08 (review round 5 — Batch 1) — round-3 re-review nits closed: stray `}]` removed; the save-as-template input gets `type=text` + `aria-label` + full width; Escape on the SidePanel page-template popup no longer falls through and clears a selection (`escRef` bails while `[data-page-template-popup]` is mounted); `BookEditor.open()` now awaits a module-scoped `lastFlush` so an unmount-time `saveAll()` always lands before a reopen reads the store; `decodePngStraight` rejects IDAT-before-IHDR and pre-bounds the inflate with a +1 sentinel so a crafted bomb is truncated-then-rejected instead of allocating gigabytes. Also fixed a stale closure: keyboard-driven `removeSelectedObject` read the component-scoped surface, so after a page switch Delete acted on the wrong page. `e2e/r2-lock.mjs` +8 checks lock BUG-03b (containInCell stack balance), BUG-05 (export parity vs a never-opened front cell), the BUG-14 delete/undo pair (via the UI affordances, spaced past MERGE_MS) and BUG-16 (immediate hash navigation). Gates: 233 unit, 6/6 builds, 333/333 e2e.
- 2026-12-08 (user batch — bubble text behavior) — corner-resizing a bubble now scales its lettering and any child text by the **area ratio** (geometric mean of the width/height ratios) instead of the width ratio alone, and child text scales its box (w/h) with the offset and font so a stale box can't re-wrap text against the wrong width; parented text renders wrapped and auto-fit inside the intersection of its own box and the balloon's inner box, and standalone auto-fit text wraps + shrinks to its own box — typed lettering can no longer escape the bubble. Locked by two r2-lock checks (proportional child scale; long lettering stays inside a small bubble with paper above/below).
- 2026-12-08 (user batch — text properties menu) — long-press (450ms) on a selected bubble/text opens a lettering-properties popup: font family (mono/sans/serif/impact), colour picker and justification radios (left/center/right), each applied as one undoable vector commit. Ctrl+= / Ctrl+- scale the selected object's font size (clamped 6-200). Gesture semantics settled: tap = select, double-click = inline edit (openTextEdit stays in onDblClick), long-press = props; the press is recorded on pointerdown and cancelled by >10px travel. Locked by four r2-lock checks (popup opens, justify applies, Ctrl± both directions).
- 2026-12-08 (user batch — line-thickness presets + tabbed preferences) — cell-outline popup and the preferences page now offer radio presets Small(5)/Medium(15)/Thick(20) with a custom-width input beneath (engine: CELL_BORDER_PRESETS / DEFAULT_CELL_BORDER_WIDTH / resolveBorderWidth). New cells take the effective default: book override > user default > product default (medium). Storage: settings/user.json + settings/book-<id>.json via new web lib/prefs.ts with a module cache primed on editor mount so cell creation stays synchronous. Gear icons (editor toolbar + bookshelf) open #/settings — the editor gear preselects the current book via ?book=<id>; the hash router now strips query strings. SettingsPage is tabbed: User defaults / Book / Shortcuts (cells gap + shortcuts moved under the last tab; specs updated to click the tab). Locked by 3 unit tests (engine/test/prefs.test.ts), a cells-manage preset check and five r2-lock checks (gear hash, book preselect, override-effective text, new-cell width 5, inherit→15).
- 2026-12-08 (user batch — captions land on the bubble, locked) — +Text now drops the caption onto the **selected** bubble (or page centre when none), measured to the text via a new compositor `measureTextBlock` (wrap + max line width) instead of a fixed 200x60 box at a fixed offset — the oversized floating dotted box is gone. New `clampTextInsideBubble` keeps a child box inside the bubble's inner box (shrink + clamp the anchored offset); it runs at commit time (and on bubble corner-resize), NOT during the live drag, so §6.38i drag-out-to-detach still works. Locked by two r2-lock checks (parents+locked+sized; frame-stable under translation) and m4-letter updated for the new placement contract.
- 2026-12-08 (user batch — bubble-edit view) — double-click or long-press on a balloon body opens a blank-page **bubble-edit view**: the bubble outline with corner resize handles, a dashed caption rectangle that can be dragged (local frame) and corner-resized, and lettering clipped to the bubble body so only text inside the outline is visible. A floating bar offers **Fit to bubble** (sizes the caption to the inner box, re-centres it and shrinks the font until the wrapped block fits), **Text…** (lettering props popup) and **Done**; double-click inside the view edits the lettering in place, Escape/Done restore the page-view transform (a missing restore left later drags at the fit zoom — caught by m4-letter). Page view gestures settled: dblclick balloon body = view, dblclick caption/free text = inline editor, long-press balloon = view, long-press free text = props. Locked by six r2-lock checks (entry, caption drag, fit, done, re-entry/escape) plus the reworked props-via-bar checks.
- 2026-12-08 (review round 6 — PERF-04) — TileGrid rebuilt around a FLAT integer-indexed tile array (`idx = ty*cols + tx`) with integer dirty/batch sets; string `"tx,ty"` keys are produced only at the takeDirty / endBatch / snapshotTiles API boundaries, so the external contract (persistence, undo, compositor) is untouched. New zero-allocation `blendPixel` replaces the per-pixel getPixel+setPixel deposit math (which allocated a 4-array + two strings per pixel — ~5k arrays + ~20k strings per radius-40 dab); `deposit` and `stampDab` now share it. `downsampleInto` added for PERF-01 thumbnails. Locked by packages/engine/test/tileGrid.test.ts: byte-identical output vs the pre-refactor math re-implemented verbatim in the test, across tile seams, in paint AND eraser modes, plus dirty-key/batch/restore round-trips and a downsample smoke check. Gates: 240 unit.
- 2026-12-08 (review round 6 — PERF-02) — CanvasView is now demand-driven: the perpetual 60-120Hz rAF loop is replaced by `scheduleFrame()` (at most one rAF in flight), woken by pointer/wheel events, view changes (`subscribeView`), a new `BookEditor.subscribeSurface` hook fired from `onDirty` (raster edits), React `version` bumps, resizes, visibility changes and cell-raster loads. Marching ants animate on a 90ms timer only while `selectionMask`/`selectionShape` is live and stop when the selection clears. `drawLetteringInBox` memoizes its fit/wrap layout (`{lines,size}`) in a bounded 128-entry LRU keyed by style+box, measured on a shared offscreen context, so idle pages stop re-running fitFontSize/measureText loops every frame. `__gpen.drawFrame` stays synchronous for E2E determinism. Locked by three rewritten/added r2-lock checks (synchronous repaint, idle ≤2 frames/350ms, ants animate-while-selected-stop-after-clear).
- 2026-12-08 (migration M1a) — Rust workspace scaffolded per ARCHITECTURE_PLAN.md §2 (`rust/` with gpen-core/format/export/storage/ffi; justfile; scripts/bootstrap.sh). gpen-core ships the input layer ported field-for-field from probe.ts/stabilizer.ts/streamStats.ts (StylusSample, 0.5 pressure sentinel, pen-button decode, to_sample parity, speed-adaptive stabilizer `follow = min(1, 1-amount + dist*0.02)`, Quantile/RateCounter lab stats) with 8 unit tests; `cargo test --workspace` + `cargo clippy -D warnings` green on the dev host (rustup installed; Flutter SDK cloning in background). Flutter skeleton + codegen wiring land as M1b.
- 2026-12-08 (migration M1b) — Flutter 3.50.2 stable installed on the dev host; `flutter/` app scaffolded (linux/android/ios/macos/windows) with the M1 canvas: pure-Dart `CanvasViewport` pan/zoom(focal-fixed)/rotate math + `CustomPainter` sheet (1600x2200, 256px tile grid) driven by a single scale recognizer (scale is a superset of pan; cumulative-since-gesture-start deltas converted per event). Gates: `flutter analyze` 0 issues (Flutter 3.50 deprecates package:flutter/material.dart in favour of the material_ui split — scoped ignore in analysis_options.yaml, revisit at M7), `flutter test` 6/6. flutter_rust_bridge codegen wiring deferred to M1c to keep every commit gate-green.
- 2026-12-08 (migration M1c) — flutter_rust_bridge v2 wired end-to-end: gpen-ffi exposes `#[frb]` API (smooth_points over the ported stabilizer + lab_tick/lab_reset running stats built on RateCounter/Quantile) with 2 unit tests; `flutter_rust_bridge_codegen generate` (crate on crates.io is `flutter_rust_bridge_codegen`, NOT the pub.dev name; v2 config uses rust_root + `rust_input: crate`) emits flutter/lib/bridge and injects `mod frb_generated;` (moved below the crate doc block — inner docs must precede items). Dart side: injectable `StatsBackend` (FfiStatsBackend in prod, fake in widget tests — the test harness has no native lib); CanvasPane feeds pointer samples through a Stopwatch clock into the Rust lab and shows the hz/p50/p95/n readout; frb v2 wraps sync Rust fns in Futures (backend is async; LabStats.count is BigInt). Test-driven fix: StackFit.loose + childless CustomPaint collapses to a zero-size box (Listener never receives pointers, canvas invisible) — StackFit.expand now. Gates: cargo test 10 · clippy -D warnings · flutter analyze 0 · flutter test 7/7.
- 2026-12-08 (migration M2a) — Rust raster core in `gpen-core::raster`: flat TileGrid (PERF-04 contract, integer dirty/batch sets, string keys only at API seams), bit-identical source-over/destination-out `blend_pixel` (locked against a verbatim re-implementation of the pre-PERF-04 deposit math across tile seams), JS-exact `hash01` (incl. its float64 product rounding), all eight dab renderers (solid/textured/spray/ribbon/stamp/smudge + eraser mode), scanline flood fill with region clip, DabWalk spacing carry + IncrementalDabber live/redo parity (BUG-19.5: first dab angle-less), CORE_PACK table (12 tools), render dispatch. 21 cargo tests port the deterministic assertions of tileGrid/raster/tools TS suites; clippy -D warnings clean with zero manifest warnings.
- 2026-12-10 (migration M2b–M6b) — Rust monorepo carries the engine forward: `gpen-core` (raster, input, cells, selection, lettering), `gpen-format` (PNG tile encode, dep `png = "0.17"` — pure-Rust codec, RGBA8 straight-alpha matches tile buffers), `gpen-storage` (doc model + stores, deps `serde`/`serde_json` with camelCase wire so `.gpen`/book JSON interops with the TS docs during migration), `gpen-ffi` (frb v2 endpoints: stroke sessions w/ dirty-tile drain, cell geometry, selection ops, page registry). Decisions: dirty-tile upload contract (Rust drains changed tiles with PNG bytes; Dart decodes to `ui.Image` — `dart:ui` has no raw-RGBA ctor); `PageStore::write` returns `Result` so persistence can model io failures (BUG-06 retry); `TileGrid::tile_bytes` returns transparent zeros for in-page unallocated tiles (empty vec panicked the PNG encoder); remote providers (WebDAV/Google Drive) and the `.gtoolkit`/cbz zip container are deferred out of the core path (sync-only / needs a zip dep decision). Parity tests port the TS Vitest suites assertion-for-assertion (raster 21, cells 52, selection 13, lettering 14, storage 9); release frame-budget test holds stamping under 8 ms per 60-sample frame.
- 2026-12-10 (migration M7 scope) — the TS app (`apps/web`, `packages/*`) freezes as the reference implementation until the Flutter app passes on-device verification (live 120 Hz stroke, stylus latency, iPad run); no new features land in TS after this entry. Archival = delete after on-device sign-off, not before.
- 2026-12-10 (migration M7a) — editor controls + save contract. Decisions: (1) `TileGrid` gains an independent `save_pending` set drained only by `take_save_pending()`; `page_stamp`/`stroke_push` keep draining the *upload* dirty set, so a raster save that relied on it saw nothing — `mark_dirty` now records into both sets (round-trip test locks it). (2) Editor controls are always visible per user request (toolbar: pen/eraser toggle, ink swatches, size slider, New/Delete page, Add cell; left page-list sidebar; bottom cell chip strip with delete) instead of hidden behind menus; cell borders render as a `CustomPainter` overlay calling FFI `cell_border_polylines` under the same viewport transform as the raster. (3) Page switches and editor dispose save through `library_page_save` + `close_surface`; an empty book auto-creates its first page on open. (4) Shelf create-dialog gains a pre-checked "Open book after creation" that pushes `EditorShell(initialPage:)`. Gates: cargo workspace core 109 / ffi 23 (1 ignored) / storage 16 / format-export 4, clippy -D warnings clean, flutter analyze 0, flutter test 42/42.
- 2026-12-10 (migration review round 3, Phase P part 2) — export hardening + UX ergonomics. (1) `gpen-export`: `encode_pdf` is now a wrapper over a new multi-page `encode_pdf_multi` (one A4 page per section; object graph 1 catalog + 1 pages + 3 per page) with input guards (finite scale, exact `rgba.len == w*h*4`) and box-filter (area-average) downsampling so 1px line art survives low quality — tests decode the flate stream to prove it. (2) New `export_book_pdf(book_id, quality)` FFI endpoint: one PDF page per book page in `page_order`. (3) `providers_sync(book_prefix, kind)`: sync can target an explicitly requested provider (the export dialog's `_dest`) instead of always the active one; `ProviderInfoDto` carries non-secret `url`/`user`/`folder` for picker prefill (secrets never cross). (4) Export dialog now writes to the user's library (`exports/<book>-<page>.<ext>`, reachable from a file manager on every platform) and surfaces per-provider sync errors; the Email path still encodes via `export()` + share sheet. (5) UX-R3-02 bundle: human-readable shelf timestamps (`formatUpdatedAt`), confirmation dialogs for book and page deletes, 44 dp swatch/page-close hit boxes with `Semantics` labels (`colorName`), StorageDialog prefill from saved non-secret config + disabled items/save guard for unavailable providers, wheel zoom-at-cursor + horizontal pan (`onPointerSignal`), and a `context.mounted` guard where a build-context crosses an await. Gates: cargo core 109 / export 7 / ffi 36 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 48/48. Still open from Phase P: export compositor (paper/cells/balloons/lettering in exports), mobile first-run storage dir (UX-R3-02), undo/redo, UX-R3-03 parity wiring.
- 2026-12-10 (migration review round 3, Phase P part 1) — export flush, orphan purge, unique cell ids. (1) BUG-R3-05: the Export button now flushes the open surface (`library_page_save`) before showing the dialog, so exports never read stale disk state; a widget test locks the flush. (2) PERF-R3-02: `compose_page` uses `TileGrid::copy_tiles_into` (skips unallocated tiles, whole-scanline copies) instead of per-tile `tile_bytes` loops that burned 16.5 MB of throwaway zero buffers per page. (3) BUG-R3-06: `library_delete_page` collects cell ids before removing the page and then purges `docs/<page_doc_id>/` plus every `docs/<cell_doc_id>/` tree; `library_delete_cell` purges its canvas tree; `library_add_cell` scans the max numeric `cell-N` suffix instead of `len()+1` (which reused ids after deletes) with a saturating placement slot. Remaining Phase P (next pass): export compositor (paper/cells/balloons/lettering), multi-page book PDF, `scale`/`rgba.len` guards, box-filter downsample, sync-against-`_dest` with surfaced errors, native save picker; UX-R3-02 (mobile first-run storage, human timestamps, delete confirms, 44 dp targets, StorageDialog prefill, unavailable-provider guard, wheel zoom/pan, undo/redo); UX-R3-03 parity wiring. Gates: cargo core 109 / export 5 / ffi 35 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 46/46.
- 2026-12-10 (migration review round 3, Phase O) — canvas rendering, persistence & input fixes. Decisions: (1) BUG-R3-01: reopened pages now render — new `surface_tiles(surface)` FFI endpoint (via `TileGrid::allocated_tiles`) returns every allocated tile premultiplied; `_openPage` uploads them into `FfiTileImages` before mounting, and `RasterBackend`/fakes gained the seam (`FakeRasterBackend.surfaceTileCalls` locks the wiring in tests). (2) BUG-R3-03: `PagePersistence::load` now clears `save_pending` too (a reopened page starts clean, so saves stay no-ops until real ink); `TileGrid::has_unsaved()` (dirty ∪ save_pending) guards `surface_open` eviction so unsaved ink can never be dropped; `PageEditor.dispose` ends an open stroke and flushes `pageSave` + `closeSurface` behind the serialized feed queue instead of firing an unawaited save. (3) BUG-R3-04: `_feedSample` takes the real `PointerEvent` (pressure with 0.5 sentinel for mouse/pressure-less, kind mapping incl. inverted-stylus eraser auto-switch, buttons, scalar tilt — Flutter exposes `tilt`/`orientation`, not axis components); `begin(tool)` + the pointer-down sample are queued together on `_feedQ` (fast strokes can't feed a null session; taps place a dot); `onPointerCancel` closes the session on palm rejection. (4) UX-R3-01: `#F4F1EA` paper sheet (`_PaperPainter`, constant-width border via 2/scale) under the raster; `RasterPainter` repaints on `Listenable.merge([tiles.notifier, viewport])`; `_CellOverlayPainter` gets `super(repaint: vp)` — a counting-painter widget test locks that pan repaints. (5) `HomeGate`/`BookshelfScreen` thread a `RasterBackend` so widget tests never touch the native lib through the shelf→editor route. Gates: cargo core 109 / export 5 / ffi 33 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 46/46.
- 2026-12-10 (migration review round 3, Phase N) — security & cloud-provider hardening after the Round-3 audit of `d0b0b35`. Decisions: (1) SEC-R3-01: provider configs (plaintext `pass`/`token`) move out of the synced library root into `<config_dir>/providers.json` — 0600 on Unix, atomic temp+rename, and a one-shot migration deletes a legacy in-root `settings/providers.json`; `sync_two_way` gains `is_sync_excluded` (settings/, `.gpen-tmp-`, `.tmp`, dot-segments) as defense-in-depth so credentials can never be pushed/pulled. (2) SEC-R3-02: `valid_id` enforced at every `library_*`/`doc_page_*`/`export_*` entry; Dart `writeTempExport` strips directory components and rejects `.`/`..` filenames, and temp dirs are cleaned after sharing. (3) BUG-R3-02: WebDAV sends `Authorization: Basic <b64>` (RFC 7617), PROPFIND requires 2xx (207 included), hrefs parse case/prefix-insensitively (`<d:href>`, `<D:href>`, `<href>`), path-only percent-encoded hrefs strip either the full base or its path component, and the walk carries a visited set + depth-16 ceiling. (4) SEC-R3-03/PERF-R3-01: Drive `folder` validated to `[A-Za-z0-9_-]` (empty = app root), `nextPageToken` pagination (100-page cap), segment-boundary prefix match, injective `~` escaping (`%7E` first), session-cached name→id listing and MKCOL set; WebDAV requires https except loopback; `LiveTransport` shares one reqwest client with 10s/60s timeouts and a 32 MB body cap; `providers_sync` builds a fresh `LocalFsStore` from the root instead of holding the global store mutex across network I/O; `library_configure_storage` refuses system roots and writes `config.json` atomically. (5) `gpen-format` moved to `[dev-dependencies]` in gpen-export. Gates: cargo core 109 / export 5 / ffi 33 (1 ignored) / storage 30 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 45/45. Test-authoring gotcha locked in: never hold a fake transport's log mutex across further requests (self-deadlock), and fake Drive POSTs must return their assigned id (cache-on-create trusts it).
- 2026-12-10 (migration M7c) — export pipeline (PNG/SVG/PDF + share/email). Decisions: (1) `gpen-export` replaces the M1 placeholder crate: `compose_page` (tiles→straight-alpha RGBA with edge clipping), `encode_png` (png crate), `encode_svg` (self-contained PNG data-URI), `encode_pdf` (hand-rolled PDF 1.4: flate2-compressed DeviceRGB image XObject flattened onto white, A4 MediaBox, aspect-fitted; `quality` maps to a nearest-neighbour downsample 0.1..1). Pure-Rust deps only (`png`, `flate2`) so the podman Linux build stays header-free; the frozen TS exporter (pdf-lib + canvas JPEG) is the behavior reference, not a dependency source. (2) FFI: `export_page` returns bytes (temp file + share sheet), `export_save` writes the encoding into the library at `exports/<book>-<page>.<ext>` so a provider sync pushes it; both share one `encode_page` helper. (3) Email = OS share sheet via `share_plus` (`SharePlus.instance.share`), injected behind `ShareBackend` for widget tests; temp-file writes are real IO, so widget tests wrap the triggering taps in `tester.runAsync` (fake-async never completes real IO) — locked by tests. (4) Editor toolbar gains "Export" → dialog with PNG/SVG/PDF radios, quality slider (10..100), destination dropdown (Local file vs configured providers, gear reopens the provider picker) and a report line. Gates: cargo core 109 / export 5 / ffi 30 (1 ignored) / storage 24 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 45/45.
- 2026-12-10 (migration M7b) — storage providers + two-way sync. Decisions: (1) HTTP stack is `reqwest 0.12` with `default-features = false, features = ["blocking", "rustls-tls"]` in gpen-storage — blocking fits the existing sync-FFI pattern and pure-Rust TLS keeps the podman Linux build header-free (no openssl dev). (2) Every provider sits behind an injectable `Transport` trait (`LiveTransport` in prod, map fakes in tests) so WebDAV/Drive logic is unit-testable without a network; WebDAV walks Depth:1 PROPFIND trees client-side and skips a collection's own href (an earlier fake without that guard spun forever — locked by tests). (3) Google Drive stores paths as flat file names (`/`→`~`), creates via multipart/related metadata+content, updates via PATCH; the OAuth consent flow is deferred — sync works with any valid access token pasted in the UI (documented limitation). (4) iCloud is capability-probed per AGENTS.md rule 5: `available()` is `cfg!(target_os = "ios")` and writes error with the CloudKit/native-shell deferral message; the picker shows "[unavailable]" instead of pretending. (5) `sync_two_way` pushes local→remote (local wins; overwritten remote versions reported as conflicts), pulls only files missing locally, never overwrites local on pull, deletes do not propagate (slice limitation). (6) Provider configs persist inside the local store at `settings/providers.json` (`{active, configs}`), validated per kind before persisting. Gates: cargo workspace core 109 / ffi 27 (1 ignored) / storage 24 / format-export 4, clippy -D warnings clean, flutter analyze 0, flutter test 43/43.
- 2026-12-11 (migration editor gap-fix A) — cell schema unification + template picker + visible frames (user-reported: no layout templates, cell frames invisible). Decisions: (1) Stored cell shape JSON unified to `{kind, points: [flat x,y,...]}` — rect/ellipse carry two diagonal corners, polygon/freehand a vertex list — matching `gpen-core::cells::geometry::shape_polygon` semantics; the legacy `{x,y,w,h}` rect form written by `library_add_cell` is still parsed (converted to two corners) so existing books render unchanged. (2) "Cell frames invisible" had two root causes: `_CellOverlayPainter` stroked a fixed width 2 in *page* space under `canvas.scale(vp.scale)` (sub-pixel at fit zoom; now `2 / vp.scale`, the same trick `_PaperPainter` uses), and the Dart border call passed four corners for a rect whose core semantics read `points[0]`/`points[1]` as the diagonal — a degenerate zero-height border. (3) Layout templates are wired from the existing `gpen-core::cells::templates` (DESIGN §6.13) through three new FFI endpoints: `cells_apply_template` (stock grids: single / 2-stacked / 3×3 / 4-koma / manga-4), `cells_add_grid` (uniform rows×cols inside the 4% content box with one consistent gutter — the comic-convention gutter/trim guidance from the layout research), `cells_add_shape` (kind + flat points, for the upcoming polygon tool and imports); ids come from the shared `next_cell_index` so BUG-R3-06 uniqueness holds across all creators. (4) Editor toolbar gains a Layout button opening a bottom-sheet picker with mini page previews rendered from `cell_template_shapes`; the sheet's template/shape loaders are injectable on `PageEditor`/`EditorShell` so widget tests never touch the native lib. Gates: cargo core 109 / export 7 / ffi 39 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 49/49.
- 2026-12-11 (migration editor gap-fix B) — custom grids, polygon cells, vertex drag-edit. Decisions: (1) `cells_add_grid(book, page, rows, cols, gutter)` builds a uniform panel grid inside `page_content_bounds(4%)` with one consistent gutter (the comic-convention gutter discipline from the layout research); degenerate grids (cell ≤ 1px) are refused. (2) Polygon placement is a toolbar mode: every pointer-down adds a page-space corner (pan is suspended so taps never become pans), the overlay previews the open polyline, and Finish (≥3 corners) commits through `cells_add_shape`; Cancel clears. (3) Vertex drag-edit: cell chips are now selectable; selecting one offers a vertices toggle that draws white ring handles (constant screen radius `6/vp.scale`), grabs within 16px screen distance, previews the drag live, and commits on pointer-up through `cells_move_vertex`, which clamps into the page box in core (u32 index — frb maps `usize` to `BigInt` in Dart, a trap hit and avoided). (4) The mouse-stroke widget test now derives its gesture from `RasterPane`'s rect instead of fixed screen coordinates: growing the toolbar Wrap had silently moved the canvas out from under `(200,200)` — a class of fragility worth locking out. Gates: cargo core 109 / export 7 / ffi 40 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 49/49.
- 2026-12-11 (migration editor gap-fix C) — tool palette (UX-R3-03 parity, first slice). Decisions: (1) New FFI `tools_list()` exposes paintable `CORE_PACK` entries as `ToolDto {id, name, base_size, color}`; fill/magic-wand stay excluded (BUG-RUST-02.2 — opening them as a stroke would paint black), locked by a Rust test. (2) The toolbar's pen/eraser toggle is replaced by a palette of 44dp tool buttons (Semantics + tooltip + selected state); selecting a tool seeds the size slider with its `base_size` so per-tool defaults survive until the user drags the slider; inverted-stylus still forces the eraser regardless of selection. (3) The palette loader is injectable on `PageEditor`/`EditorShell` like the template loaders, and degrades to empty when the native lib is absent. (4) Export-dialog widget waits converted from fixed 50ms delays to condition-based loops inside `runAsync`: the fixed delays raced real temp-file IO under full-suite parallel load (the test passed in isolation and failed in the suite — a latent flake this slice exposed). Gates: cargo core 109 / export 7 / ffi 41 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 50/50 (twice, stability-checked).
- 2026-12-11 (migration editor gap-fix D) — export compositor v1 + print conventions. Decisions: (1) `gpen-export::compose_composite` is the first real export compositor: optional bleed margin (`BLEED_PX = 36` ≈ 3 mm at ~300 DPI, per Wikipedia "Bleed (printing)"), optional paper background (`PAPER_RGB` comic-paper white), straight-alpha raster blit, and 2px cell-border polylines stamped in page space — the gutter/trim discipline from the layout research now reaches print exports. Cell-canvas rasters stay out of v1 (still an open roadmap item). (2) `export_page`/`export_save` take `paper`/`bleed` options; borders composite automatically whenever the page has cells (legacy `{x,y,w,h}` and unified `{kind, points}` shapes both parse, same default border/seed as the editor overlay). (3) Export dialog gains Paper background / Bleed margin checkboxes and its content became scrollable — the two new tiles overflowed the dialog flex in the 600px-tall test window (caught by the existing widget tests). (4) Clippy's new `chunks_exact_to_as_chunks` lint forced `as_chunks::<N>()` in the new code; locked by unit tests on canvas growth, margin fill, raster blit-through and border stamping. Gates: cargo core 109 / export 10 / ffi 42 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 50/50.
- 2026-12-12 (migration editor gap-fix E) — fill tool + selection tooling (user request: fill, magic/shape select with popup, copy/paste, flip/rotate/scale, palette, undo/redo, shortcuts, gutter clipping, page setup — slice 1 of 6). Decisions: (1) The M4b selection FFI (`gpen-ffi/src/selection.rs`) already aliases the unified surface registry (`page_open` = `surface_open`), so the editor's live stroke surface id is a valid selection page: no sync layer needed, ops act on the ink the user actually drew. (2) New core `shape_mask(kind, x0,y0,x1,y1)` builds solid rect/ellipse `SelMask`s in edge coordinates (pixel centers at +0.5, radii = half the box) so corners fall outside an inscribed ellipse; exposed as `sel_shape` with a dead-surface guard. Square/circle presets are aspect-enforced in Dart before the call. (3) Editor gains `_mode` (draw/fill/select): Fill taps route to `surface_flood_fill` with the current ink; Select drags build shape masks and Magic-select floods (tolerance 32, gap 2); pan is suspended in select mode so drags never become pans. (4) Marching ants reuse the ported `AntsPainter` (screen-constant strokes) under a viewport-transform host painter; a 180ms phase timer animates them and is cancelled on deselect/dispose (widget tests pump, not settle, while the timer lives). (5) Selection bar exposes copy (extract) → repeated paste with a staircase offset (paste-any-times), flip H/V, rotate 90, grow/shrink (morphology), erase, invert, recolor-with-ink, deselect — all over existing endpoints; dirty tiles upload through the normal `TileCache` path. (6) `SelectionBackend` gained `shape(...)` and is injectable on `EditorShell`/`PageEditor` like every other seam; two widget tests cover fill + shape-select→copy→paste. Gates: cargo core 110 / export 10 / ffi 43 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 52/52.
- 2026-12-12 (migration editor gap-fix F) — undo/redo (slice 2/6). Decisions: (1) History lives in `gpen-ffi::stroke` as a per-surface stack of (before-images, after-images) tile pairs, built on the existing TileGrid batch-snapshot contract: `begin_batch()` at `stroke_open` captures first-touch before-images (the blend fast path already defers to per-pixel math while a batch is active, so snapshots stay exact), `end_batch()` + `snapshot_tiles(keys)` at `stroke_close` store the pair; a new stroke clears the redo stack. (2) `surface_undo`/`surface_redo` restore via `restore_tiles` (which re-marks dirty + save-pending) and return the restored/re-applied tiles as `DirtyTile`s so Dart uploads them through the normal path; `surface_history` feeds the toolbar icons' enabled state. (3) History is dropped when the surface closes (`forget_history` from `surface_close`) — per-page stacks, no cross-page leakage. (4) frb trap: a *private* `#[derive(Default)]` struct inside an `#[frb]` module still gets bound as a phantom DTO (`private struct` E0603s in `frb_generated.rs`); renaming didn't help, dropping `Default` did — private state structs in FFI modules must not derive Default. Scope note: undo covers strokes (the batch contract); selection pixel ops are not yet undoable. Gates: cargo core 110 / export 10 / ffi 44 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 52/52.
- 2026-12-12 (migration editor gap-fix G) — ink palette (slice 3/6). Decisions: (1) The 4-swatch quick row is replaced by a current-ink chip (tooltip shows `colorName`) that opens a palette dialog following the GIMP Colors-dialog / Inkscape fill-dialog structure: named swatch grid (24 comic inks: primaries, grays, skin, sepia) + HSV custom sliders with a live preview chip and Use/Cancel. Swatch taps apply immediately; custom color applies on Use. (2) Swatch list lives at library level (`kInkSwatches`) so the dialog and future palette-export share one source. (3) Research note: live fetches of the GIMP/Inkscape manual pages were bot-blocked/404 in this environment, so the UI structure follows their well-known published layouts (GIMP: presets + swatches + HSV/hex; Inkscape: swatch palette + Fill/Stroke dialog). (4) Widget test locks the flow: chip → dialog → swatch → chip tooltip changes. Gates: flutter analyze 0, flutter test 53/53.
- 2026-12-12 (migration editor gap-fix H) — configurable keyboard shortcuts + help popup (slice 4/6). Decisions: (1) Settings persistence is a flat string map at `<config_dir>/settings.json` (`app_settings_all/read/write`, atomic tmp+rename) — one namespaced key (`shortcuts`) holds the whole override map, so the store stays trivial and testable without a provider. (2) `lib/shortcuts.dart` owns the default table as data (`ShortcutDef`/`ShortcutBinding` with logical-key ids + labels + ctrl/shift), encode/decode helpers, and stays framework-light; bindings match on key id + modifier state at dispatch (Ctrl or Cmd), so remaps apply everywhere at once. (3) Dispatch lives in the editor: a `KeyboardListener` on an **autofocused** node (the outer `Focus` autofocus owned a different node and silently swallowed keys — caught by the new widget test); actions route to the same methods the toolbar uses, so shortcuts and buttons can never drift. (4) The `?` help dialog shows the *live* binding table plus the common-settings summary (page 1600×2200, tile 256, fill tolerance 32, magic gap 2, bleed 3 mm) and opens a rebind dialog that captures the next keydown (with modifiers) and persists on Apply, with reset-to-defaults. (5) Widget test locks both halves: `F` switches to fill and a tap floods; Shift+`/` opens the popup (title text matches the toolbar tooltip too, hence `findsWidgets`). Gates: cargo core 110 / export 10 / ffi 45 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 54/54.
- 2026-12-12 (migration editor gap-fix I) — gutter clip (slice 5/6): "the space between cells clips the drawing". Decisions: (1) Clipping is a surface mutation, not a paint-time trick: new `TileGrid::clip_inside(allow, aw, bounds)` clears RGBA where an allow-mask is 0 inside a box and returns changed tile keys (marking dirty + save-pending so persistence and the compositor stay exact). (2) `cells_clip_page(book, page, surface)` builds the allow mask as *union of cell shapes* (each rasterized with `rasterize_shape_to_buffer`, alpha accumulates, edge_tol 0) and keeps everything outside the 4% content box — so page-level margin sketches survive while ink in the gutters between cells is cut, exactly as reported ("you can't draw from one cell to the next"). (3) The editor runs the clip after stroke end, after any cell mutation (`_refreshCells`) and on page open (old ink gets clipped on load); returned tiles upload through the normal `TileCache` path. (4) The cell-shape JSON parser moved to `cells::parse_cell_shape` (pub(crate)) and is now shared by the clip and the export compositor — one schema reader for both. Test locks the three zones: cell ink stays, gutter ink cleared, margin ink stays; cell-less pages are a no-op. Gates: cargo core 110 / export 10 / ffi 46 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 54/54.
- 2026-12-12 (migration editor gap-fix J) — page setup: per-page gutter + cell border thickness (slice 6/6, completing the committed slice list A–J). Decisions: (1) Setup lives on the page vector itself — `PageSetup { gutter, border_width }` with serde defaults (20 / 2) so pre-J books load without a migration and get sane values. (2) `page_setup`/`page_set_setup` FFI validate ids and clamp (gutter [0,200], border [0,24]) so bad UI input can't corrupt layout; round-trip + clamps locked by an ffi test. (3) Border thickness drives rendering end-to-end: `cell_polylines` returns `(Vec<Vec<f64>>, f64)` (polylines + stroke half-width), the editor overlay strokes at that half-width, and `compose_composite`/`stamp_polyline` take the same half-width — one thickness value flows through screen and export paths so they can't drift. (4) Editor gains a "Page setup" toolbar button (tune icon) → slider dialog (gutter 0–80, border 0–12) that persists via `applyPageSetup` and re-strokes frames; the grid-builder dialog seeds its gutter slider from the page setup so custom grids start from the book's gutter. (5) Naming gotcha: frb generates top-level `pageSetup`/`pageSetSetup`, so the Dart `LibraryBackend` methods are named `fetchPageSetup`/`applyPageSetup` — an instance method with the bridge's name would recurse into itself on unqualified call. Gates: cargo core 110 / export 10 / ffi 47 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 55/55.
- 2026-12-12 (fill bug-fix trio, user report post slice J) — cell-confined + undoable fill, and tool-switch deselects. Decisions: (1) **Leak fix**: cell borders are overlay polylines, not raster ink, so an unbounded flood ran straight through them into every other cell and the page background. `FloodFillDto` gains `book`/`page`; `surface_flood_fill` rasterizes a per-cell id mask (same `rasterize_shape_to_buffer` + solid-edge convention as the gutter clip, later cells = topmost) and passes the core `fill_at` region predicate that already existed: the fill is confined to the cell under the tap, or to the background (id 0) when the tap lands outside every cell. No page context / no cells / off-grid tap → unbounded fill exactly as before, so cell-less pages and existing callers are unaffected. (2) **Undo fix**: the fill now runs inside the TileGrid batch contract (`begin_batch` before, `end_batch` + `snapshot_tiles` after) and pushes a `(before, after)` step onto the same per-surface `StrokeHistory` `stroke_close` uses — Ctrl+Z / toolbar Undo reverts fills; a tap that paints nothing (n == 0) doesn't push, so Undo never enables on a no-op. The editor calls `_refreshHistory()` after every fill. (3) **Deselect fix**: the tool palette's `onTap` only set `_toolId`, so fill mode stayed active and canvas taps kept flooding after picking another tool; it now also resets `_mode = 'draw'`. (4) Test gotchas locked in: `_isDrawKind` accepts stylus/mouse/inverted-stylus only, so widget-test stroke taps need `startGesture(kind: mouse)` — `tapAt` sends touch and silently no-ops; clippy (rust 1.100) rejects `chunks_exact(4)` in favor of `as_chunks`/`chunks`. Gates: cargo core 110 / export 10 / ffi 48 (1 ignored) / storage 32 / format 4, clippy -D warnings clean, flutter analyze 0, flutter test 56/56.
- 2026-12-12 (scroll & zoom fix, user report) — canvas scrolling and pinch zoom ("scrolling and pinch zooming the page isnt working"). Decisions: (1) **Wheel semantics flipped to the browser/document convention**: plain wheel / two-finger trackpad scroll PANS (`panBy(-dx, -dy)` — scroll down moves the page up); Ctrl/Cmd+wheel zooms at the cursor. This supersedes UX-R3-02's "wheel zooms at the cursor; horizontal wheel pans"; modifiers come from `HardwareKeyboard.instance.isControlPressed/isMetaPressed` read at signal time — no per-widget modifier state, so a dialog stealing focus can't leave a stuck Ctrl. (2) **Middle-button drag pans** in any mode and never strokes (desktop parity with the old web app's space/middle/alt pan): the down-handler short-circuits before the fill/select/polygon branches, move pans from position deltas, up/cancel clear the drag. (3) **Touch probe result**: one-finger pan + two-finger pinch already worked through the existing ScaleGestureRecognizer wiring — the new widget tests (injectable viewport: `PageEditor`/`EditorShell` accept an optional `CanvasViewport`, defaulting to the internal one as before) pass against the untouched gesture code, with exact drag deltas (ScaleGestureRecognizer eats no slop). The reported breakage was desktop delivery: engines don't send trackpad pinch as a scale gesture, and the wheel zoomed instead of scrolling — so on desktop, zoom is now Ctrl/Cmd+wheel, and touchscreens keep true pinch. (4) **Test recipes locked in**: wheel events go through `tester.sendEventToBinding(PointerScrollEvent(position:, scrollDelta:))`; ctrl state via `sendKeyDownEvent(controlLeft)`; middle-drag via `startGesture(kind: mouse, buttons: kMiddleMouseButton)`; stroke assertions need mouse kind (`_isDrawKind` excludes touch). Gates: cargo unchanged (204 ok), clippy -D warnings clean, flutter analyze 0, flutter test 59/59.
- 2026-12-12 (scroll/zoom follow-up, user report) — pinch zoom + pan containment. Decisions: (1) **Scale-signal zoom**: ctrl+two-finger/pinch didn't zoom because the web engine converts trackpad pinch and ctrl+wheel into a *scale signal* — `PointerScaleEvent extends PointerSignalEvent` carrying a per-event multiplicative `scale` (engine `web_ui/lib/src/engine/pointer_binding.dart`: `event.ctrlKey && !ignoreCtrlKey` → `signalKind: scale`, `scale: exp(-deltaY/200)`; browsers synthesise ctrl+wheel for trackpad pinch). The old handler dropped everything that wasn't a `PointerScrollEvent`. Now `PointerScaleEvent` zooms at the cursor with `e.scale` used directly as the factor — the InteractiveViewer convention (`scaleChange = event.scale`). macOS-web is the exception: the engine sends ctrl+scroll as a plain scroll signal (`ignoreCtrlKey` when physical Ctrl is down), which the HardwareKeyboard ctrl/meta branch already zooms — both paths covered. (2) **Pan clamping**: the page could be panned without bound toward/over the toolbar and page-list area (the canvas Stack does clip — `Stack.clipBehavior` defaults to `Clip.hardEdge`, verified in SDK — so the complaint is the unbounded slide, not literal paint overflow). `CanvasViewport` gains `setBounds(vw, vh, pageW, pageH)` + `keepVisible = 120`: every `panBy`/`zoomAt`/`rotateAt`/`fit` clamps offsets so the page keeps ≥120px overlap per axis (`offset ∈ [keep − scaled, view − keep]`, tiny viewports degenerate to centring). Clamping is inert until bounds are set (legacy unit tests unaffected); the editor wires bounds from its LayoutBuilder every build and `fit` records them itself. (3) Middle-drag now sets `_userTransformed`, so a later resize can't re-fit and snap the user's pan away. Tests: 2 viewport clamp units (bounds math + inert-until-set), scale-signal zoom widget (pinch out/in), clamp widget (60/120 wheel events keep the page band on canvas). Gates: cargo unchanged (204 ok), clippy clean, flutter analyze 0, flutter test 63/63.
- 2026-12-11 (canvas clipping + native trackpad pinch zoom + zoom controls, user report) — fixed two root causes missed by the previous scroll/zoom pass. (1) **Literal paint overflow over toolbar & page list**: contrary to the assumption above, `Stack`'s `Clip.hardEdge` only pushes a clip layer when `RenderStack._hasVisualOverflow` is true (a child widget's *layout rect* overflows the `Stack`); `StackFit.expand` gives every `CustomPaint` child exact `Stack` bounds, so `RenderStack` never clipped, and translating a zoomed-in page to negative `offsetY`/`offsetX` painted `_PaperPainter`, `RasterPainter`, `_CellOverlayPainter`, and `_AntsHostPainter` directly over the top toolbar and left page list. Fixed by wrapping the canvas `Stack` in an explicit `ClipRect` (`flutter/lib/home.dart`) and calling `canvas.clipRect(Offset.zero & size)` at the start of `paint()` in all four canvas painters (`home.dart`, `raster_pane.dart`). (2) **Laptop touchpad zoom on native desktop**: Linux/macOS/Windows trackpads emit `PointerPanZoomStartEvent`/`Update`/`End` (`PointerDeviceKind.trackpad`) without firing `onPointerDown`; after any mouse click/stroke `_kind` stayed stuck on `PointerDeviceKind.mouse`, so `GestureDetector.onScaleUpdate`'s `_isDrawKind(kind)` guard discarded every trackpad pinch. Fixed by handling `onPointerPanZoomStart`/`Update`/`End` directly on `Listener` (applying `panDelta`, `scale / _lastTrackpadScale`, and `rotation - _lastTrackpadRot` at `localPosition`) while gating `GestureDetector.onScaleUpdate` off when `_trackpadPanZoom || _kind == trackpad` so events are never double-applied. (3) **Smooth Ctrl/Cmd+scroll & fallback zoom UI/shortcuts**: `Ctrl/Cmd+scroll` now ignores `dy == 0` horizontal drift and uses continuous exponential scaling (`exp(-dy * 0.002).clamp(0.5, 2.0)`) instead of fixed ±10% jumps; added `zoomIn` (`Ctrl+=` / `Ctrl++` / numpad `+`), `zoomOut` (`Ctrl+-`), and `zoomReset` (`Ctrl+0`) in `shortcuts.dart` + `_onKey`, plus toolbar `-` / `zoom%` (click to Fit) / `+` buttons backed by a `ListenableBuilder(listenable: vp)`. `CanvasViewport.fit` gains `notify: false` + `notify()` so build-time `LayoutBuilder` fits never trigger `setState during build` on widget listeners, instead posting one post-frame notification. Tests: `ClipRect` containment widget test, post-mouse-click native `PointerPanZoom*` pinch test (verifying exact 1.5× scale without drop or double-apply), and toolbar + `Ctrl+=/Ctrl+-/Ctrl+0` zoom test. Gates: cargo 204 ok (1 ignored), clippy -D warnings clean, flutter analyze 0, flutter test 66/66.
- 2026-12-11 (editor chrome, GIMP tool parity, hover cursor & smart floating paste, user request) — major editor UX pass in `flutter/lib/editor_widgets.dart`, `home.dart`, and `shortcuts.dart`. (1) **Thumbnail left sidebar + collapsible cells list + collapsible divider rail**: replaced plain page-name rows with live/cached `PageThumbnailCard` previews (paper sheet + live `FfiTileImages` on the active page, `PictureRecorder` snapshot cache when switching pages, and scaled cell borders); removed the bottom drawing-area `_cellStrip` and placed a collapsible `Cells (N)` list directly beneath each page thumbnail (with select, vertex-edit toggle, and delete); separated the sidebar and drawing area with `SidebarCollapseRail` (narrow vertical divider + left-pointing play triangle that hides the thumbnails, slides flush to `x = 0`, and flips right to re-expand). (2) **Toolbar auto-hide**: added a pin/auto-hide toggle button on `_toolbar`; when hidden, the drawing area expands to full height and `AutoHideCornerHandle` paints a top-right black quarter-circle with a thin `1.2px` white arc outline (visible over full-black pages); tapping it overlays the toolbar until the next canvas pointer-down, which dismisses the overlay and swallows that gesture without making a mark; disabling auto-hide while the overlay is open keeps the toolbar visible and docks it back into the `Column`, shrinking the drawing area. (3) **Tool hover cursor & GIMP toolbox parity**: `MouseRegion(cursor: SystemMouseCursors.none)` + `ValueListenableBuilder<Offset?>` paints `ToolHoverCursor` with the active tool's icon and its top point aligned to the cursor hotspot (with white halo for dark pages); audited tools/icons against GIMP — removed duplicate Bucket-Fill/Flat-Brush icon collision, added custom vector mouse-pointer Select & GIMP block-Eraser glyphs (`ToolGlyph`), fountain-pen Ink (`history_edu`), Smudge finger (`touch_app`), Stamp (`approval`), and added GIMP Color Picker / Eyedropper (`I`, `Icons.colorize`, sampling via existing `selectionBackend.pixel`). (4) **Select-first workflow, smart paste & floating handles**: Select is now the initial tool (`_mode = 'select'`), uses a mouse-pointer icon, never makes drawing marks (while preserving 1-finger touch pan & 2-finger pinch on tablets), and offers a long-press / right-click popup (Rectangle, Square, Oval, Circle, Magic select — snapping outward up to 36 px to the closest inked object when tapping near an edge); copying then pasting places a live `FloatingPaste` centered at the cursor (or scaled to fit any newly drawn selection rect after copy) with body-move, 4 corner resize, 4 edge stretch, and top-center rotate handles, plus Apply / Flip / Rotate / Discard bar, resampling cleanly via `resampleFloatingPaste` into `selectionBackend.paste` on commit. Tests: 3 new widget tests locking thumbnail sidebar + collapsible cells + left-edge rail, toolbar autohide + non-marking dismiss + re-dock shrink, and initial Select + hover cursor tip + cursor-paste handle move + scaled paste to new selection + long-press popup. Gates: cargo unchanged (204 ok, clippy -D warnings clean), flutter analyze 0, flutter test 69/69.

- 2026-12-11 (toolbar consolidation: Page, Cells, and Zoom connected popouts, user request) — combined `New page` + `Delete page` into a single `Page` button opening a connected popout (`New`, `Delete`, `Clear` — `Clear` confirms and erases the full page surface via `selectionBackend.shape` + `erase`); combined `Add cell`, `Layout`, `Grid`, and `Polygon` into a single `Cells` button opening a connected popout with those four actions; added `CanvasViewport.fitHeight` (`flutter/lib/viewport.dart`) and wired a simple click on the compact zoom-percent chip (`pct% ▾`, `Center(widthFactor: 1)` so it never expands in `Wrap`) to a connected popout with `Fit width` and `Fit height` (`Ctrl+0` still resets to Fit width). Also rotated `Flip vertical` (`Icons.flip`) by 90° (`RotatedBox(quarterTurns: 1)`) so it is visually distinct from `Flip horizontal`. Gates: cargo unchanged (204 ok, clippy clean), flutter analyze 0, flutter test 69/69.

- 2026-12-11 (bookshelf cover thumbnails & page counts, user request) — `BookshelfScreen` now renders `BookCoverThumbnail` (56×77 miniature preview of each book's first page: paper sheet, first-page raster tiles snapshotted via `capturePageThumbnail` with `try/finally` surface close, and cell borders parsed via pure-Dart `cellOutlinesFromJson`) plus `formatPageCount(n)` (`1 page` / `N pages`) alongside the updated timestamp. Opening a book from the shelf now forwards `widget.library` and reloads shelf summaries on return so edits/new pages immediately refresh the cover and count. Locked by a bookshelf widget test (`home_test.dart`). Gates: cargo unchanged (204 ok, clippy clean), flutter analyze 0, flutter test 70/70.

- 2026-12-11 (editable book title, flush-before-exit thumbnail refresh & Enter-to-submit dialogs, user request) — added `library_rename_book(id, title)` in `gpen-ffi::library` (validates `valid_id` + non-blank trim, updates `book.json` + shelf `index.json` via `LibraryStore::save_book`) and regenerated FRB bindings; converted `EditorShell` to stateful with an editable AppBar title (`editor-book-title` → rename dialog) and `PopScope(canPop: false)` calling `PageEditorState.flushForExit()` (commits floating paste, drains stroke queue, awaits `pageSave` + `closeSurface`) BEFORE popping back to `BookshelfScreen` so returning to the home page has no save-vs-reload race and always reflects both the renamed title and updated first-page thumbnail; wired `textInputAction: TextInputAction.done` + `onSubmitted` on every `TextField` in `WelcomeScreen`, New book dialog, Rename book dialog, and `StorageDialog` so pressing Enter submits dialogs directly from the keyboard. Tests: Rust `rename_book_persists_and_rejects_blank` (+1 ffi test), Flutter Enter-to-create and rename+flush+return shelf refresh (+2 widget tests). Gates: cargo 205 ok (1 ignored), clippy -D warnings clean, flutter analyze 0, flutter test 72/72.

- 2026-12-11 (vertex editing priority, 4-corner handles, auto-reforming cells, page border color & per-cell styling/overlap, user request) — five cell-authoring fixes/features across Rust (`gpen-core`, `gpen-storage`, `gpen-ffi`) and Flutter (`home.dart`, `editor_widgets.dart`, `library.dart`): (1) **Vertex handles win over Select tool**: in `PageEditorState`'s `onPointerDown`, `_vertexEdit` handle hit-testing now runs before `_mode == 'select'`/`fill`/`eyedropper` (18px hit radius, live blue polygon drag preview, `onPointerCancel` cleanup), so clicking circle handles drags vertices instead of starting a selection box. (2) **All-corner handles**: `_selectedVertices` expands 2-point and legacy `{x,y,w,h}` rect cells into all 4 corners `[TL, TR, BR, BL]` matching Rust `cells_move_vertex` rect→polygon promotion order. (3) **Cell reforming with gutter**: added pure-Rust 2D planar-arrangement polygon difference (`subtract_polygon`), miter outward offset (`inflate_polygon_miter`), and interior-edge gutter reflow (`shift_interior_edges`) in `gpen-core::cells::geometry`; dragging a cell vertex (`cells_move_vertex`) or drawing/adding a new cell on top of existing cells (`cells_add_shape`, `library_add_cell`) reforms overlapped `gutterEnabled` cells around the new/edited shape inflated by `page.setup.gutter`. (4) **Live Page Setup gutter, border thickness & page-wide border color**: added `PageSetup.border_color` (`#101014` default black) to `gpen-storage`, `page_set_setup` FFI, `export.rs`, and `_PageSetupDialog`; changing gutter reflows existing cells (`reflow_page_gutter`), and `_CellOverlayPainter` now strokes each cell at its real effective thickness and color instead of hardcoded `2 / s` black. (5) **Per-cell styling & overlap stacking**: added `cells_set_style` FFI (`borderWidth`, `borderColor`, `gutterEnabled`, `onTop`), floating `selected-cell-bar` + sidebar `Style` button (`_CellSidebarRow` laid out on two clean rows when selected so 3 action buttons never overflow the 148px sidebar), and `_CellStyleDialog` (custom or page-default border thickness/color, Gutter on/off switch allowing overlap, and On top / On bottom `SegmentedButton` when Gutter is off); `_CellOverlayPainter` sorts cells into 3 stacking layers (`onBottom < normal < onTop`) and clips lower-layer borders out of overlapping higher-layer polygons. Tests: +3 `gpen-core` geometry tests, +2 `gpen-ffi` cell reform/style tests, +2 Flutter widget tests + updated page setup test. Gates: cargo 210 ok (core 113 / export 10 / ffi 51+1 ign / storage 32 / format 4), clippy -D warnings clean, flutter analyze 0, flutter test 74/74.

- 2026-12-11 (Add-Cell shape dialog, custom/freehand cell drawing & Move/Edit Cell mode with live dynamic reforming, user request) — added `flutter/lib/cell_editor.dart` and Rust FFI `cells_update_shape` + `cells_preview_reform` (`rust/gpen-ffi/src/cells.rs`). (1) **Add Cell dialog (`AddCellDialog`)**: clicking **Cells → Add cell** opens a shape chooser offering **Circle / Oval** (`ellipse` with 8 cardinal+corner handles for circle-to-oval stretching), **Square / Rectangle** (`rect`), **Triangle** (3-point `polygon`), **Trapezoid / Multi-point** (classic 4-point trapezoid default with a `3..12` Points slider for pentagons/hexagons/etc.), **Custom polygon** (click to place connected segments with a handle at every connection point; clicking the green free-end start handle attaches and finishes the cell), and **Freehand** (starts with a green handle, draws continuously and completes when returning to the start handle; freehand cells enforce resize, rotate, flip, and move only — individual vertex pulling is rejected in both UI and Rust `cells_move_vertex`). (2) **Move / Edit Cells tool (`_mode == 'cellEdit'`)**: added a Move icon button (`Icons.open_with`, `tool-cell-edit`) beside `Cells` on the toolbar and in the `Cells` popout; mousing over any cell highlights its border (`hoveredCellId`), clicking selects and drags to move, and the `CellTransformGizmo` exposes simultaneous resize/enlarge/shrink handles, a top-center rotate knob, and (for non-freehand/non-ellipse shapes) circular vertex handles directly on each corner. (3) **Live dynamic neighbor reforming**: drags snapshot pre-drag `cells_json` and invoke pure in-memory `cells_preview_reform` on pointer move (coalesced, zero disk I/O) so neighboring `gutterEnabled` cells reform dynamically in real time and spring back cleanly if dragged away before release; pointer-up persists via `cells_update_shape`. (4) **Inline cell edit bar (`selected-cell-bar`)**: direct border thickness slider (`0..12`), border color picker swatch (full palette + HSV dialog), Flip H / Flip V buttons, **In front / Behind** toggle (updates `onTop` and reorders `page.cells` z-order in Rust), and **Gutter / Overlap** toggle alongside full `Cell style` and `Delete`. Tests: +1 Rust FFI test (`update_shape_reforms_neighbors_and_freehand_rejects_vertex_edit`), +3 Flutter widget tests covering Add-Cell presets, custom/freehand start-handle closing & freehand vertex lock, and Move/Edit hover highlight + live reform + inline controls. Gates: cargo 211 ok (core 113 / export 10 / ffi 52+1 ign / storage 32 / format 4), clippy -D warnings clean, flutter analyze 0, flutter test 77/77.

- 2026-12-11 (self-intersection-free cell offset & non-destructive `baseShape` reforming, user screenshot report) — fixed two bugs shown in the user's screenshot where an irregular polygon straddling the center gap between two rectangles reformed only one rectangle and left jagged stair-step notches on the other: (1) **Self-intersection-free outward offset (`inflate_polygon_miter` in `rust/gpen-core/src/cells/geometry.rs`)**: sharp tips and closely-spaced concave/reflex micro-kink vertices previously produced self-intersecting offset loops, breaking cycle tracing inside `subtract_polygon` on one overlapped rectangle so it was silently skipped. Added micro-edge cleaning (`clean_micro_edges`), perpendicular bisector bevel capping on sharp convex tips (preserving full gutter width without spiking or pinching), self-subdivision (`subdivide_self`), and exact non-zero winding + distance outer-boundary extraction (`winding_number_cw` + `trace_largest_cw_loop`) so every obstacle polygon is guaranteed simple and smooth. (2) **Non-destructive `baseShape` recomputation (`recompute_page_cells` in `rust/gpen-ffi/src/cells.rs`, `library.rs`)**: previously reforming overwrote `cell["shape"]` destructively, so moving/nudging a front cell carved cumulative stair-step scars into already-carved neighbors. Each cell now preserves its clean `baseShape` and recomputes displayed `shape` in priority order `(onTop ? 1 : 0, z_index)` on every add/move/resize/rotate/vertex/style/gutter/delete mutation, so any cell marked **In front** smoothly reforms ALL overlapped cells and moving/deleting/sending it behind heals neighbors back to crisp original borders. (3) **UI smoothness (`flutter/lib/home.dart`)**: ignored accidental `<8 px` double-click micro-vertices in custom polygon placement and capped cell border `strokeMiterLimit = 2.5` to prevent acute miter needle spikes. Tests: +1 `gpen-core` test (`inflate_and_subtract_kinked_polygon_reforms_both_adjacent_rects_smoothly`) and +1 `gpen-ffi` test (`in_front_random_polygon_reforms_both_rects_and_heals_without_carving_scars`). Gates: cargo 213 ok (core 114 / export 10 / ffi 53+1 ign / storage 32 / format 4), clippy -D warnings clean, flutter analyze 0, flutter test 77/77.

- 2026-12-11 (per-cell custom gutter width, user request) — extended `cells_set_style` (`rust/gpen-ffi/src/cells.rs`) with optional `gutter_width: Option<f64>` (clamped `0..=200`, stored as `gutterWidth` on the cell JSON; `None` inherits page-wide `page.setup.gutter`). `recompute_page_cells` inflates each front cell's obstacle by its effective `cell_gutter_width(cell, page_gutter)`, so setting a custom gutter width on a cell immediately reforms all overlapped cells behind it at that width while other cells keep the page default. Exposed in both `_CellStyleDialog` (`Custom gutter width` switch + `0..80 px` slider when Gutter is on) and the inline `selected-cell-bar` (`inline-cell-gutter-slider`). Gates: cargo 213 ok (1 ignored), clippy -D warnings clean, flutter analyze 0, flutter test 77/77.

- 2026-12-11 (export email platform capability guard & open-destination folder icon, user report) — `share_plus` does not support file sharing on Linux (`UnimplementedError`). Decisions: (1) Added `ShareBackend.isSupported` (`PlatformShareBackend` returns `true` on Android/iOS/macOS/Windows, `false` on Linux/web) and `ShareBackend.openLocation(Uri)` + safe shell-free `openExportUri` (`xdg-open` on Linux, `open` on macOS, `explorer`/`rundll32` on Windows, restricted to `file`/`http`/`https` schemes) plus `exportDestinationUri` in `flutter/lib/export.dart`. (2) In `_ExportDialog` (`flutter/lib/home.dart`), when `!shareBackend.isSupported`, the **Email** button renders greyed-out/disabled (`onPressed: null`), carries a tooltip (`kEmailUnsupportedMessage`), and shows that guidance at the bottom of the dialog if tapped (`"Email sharing is not supported on this platform. Export to a local file and email it manually."`); `UnimplementedError` is also caught as a runtime fallback. (3) Added a folder icon (`Icons.folder_open`, `export-open-location-btn`) to `_ExportDialog` actions that activates after any successful local or remote export and opens the enclosing `exports/` folder (`file://`) or remote provider destination URL (WebDAV `/exports/`, Google Drive folder/root, iCloud Drive). Tests: +1 widget test +1 unit test in `flutter/test/home_test.dart`. Gates: cargo unchanged (213 ok, clippy clean), flutter analyze 0, flutter test 79/79.

- 2026-12-11 (color exports, WebDAV configuration fix, cell-delete restoration, Page Clear cells option & sidebar hover/click-to-edit, user batch) — five fixes/enhancements across Rust and Flutter: (1) **Full-color PNG/SVG/PDF exports**: added `ExportBorder` + `compose_composite_styled` in `rust/gpen-export/src/lib.rs` (also fixing print-bleed `(b, b)` border offset) and `styled_cell_borders` in `rust/gpen-ffi/src/export.rs` so single-page PNG/SVG/PDF and multi-page `export_book_pdf` preserve every cell's custom `borderColor`, `borderWidth`, and stacking order; Editor Export now awaits `_feedQ` before `pageSave`. (2) **WebDAV & Google Drive configurable before setup**: fixed `providers_list()` (`rust/gpen-ffi/src/providers.rs`) so `available` reports platform support (`true` for WebDAV and Google Drive even when unconfigured; `false` for Local; `cfg!(target_os = "ios")` for iCloud) instead of returning `false` when unconfigured and locking users out of `StorageDialog`; closing `StorageDialog` from `_ExportDialog` refreshes providers; `exportDestinationUri` handles both `googleDrive`/`gdrive` and `iCloud`/`icloud`. (3) **Cell-delete border restoration**: stored `baseShape` explicitly in `cells_apply_template` and `cells_add_grid` (`rust/gpen-ffi/src/cells.rs`), preserved `baseShape` on `ParsedCell` (`flutter/lib/cell_editor.dart`) so moving/resizing/rotating/flipping a behind-cell transforms its clean `baseShape` rather than baking another cell's cutout into it, and skipped `updateShape` on zero-travel (`<2 px`) selection clicks in `home.dart`. (4) **`Page → Clear` cells prompt**: `_confirmClearPage` adds an `"Also remove cells"` checkbox (`clear-remove-cells-checkbox`) when the page has cells, deleting all cells when checked. (5) **Sidebar cell hover blue outline & click-to-edit**: `_CellSidebarRow` (`editor_widgets.dart`) reports hover via `MouseRegion` (`onHoverCell`), `_CellOverlayPainter` highlights `sidebarHoveredCellId` with a blue border outline (`0xEE1E88E5`), and clicking a sidebar cell activates `cellEdit` mode with its gizmo and inline edit bar. Tests: +1 Rust export color test (`png_and_pdf_preserve_per_cell_border_colors`), updated provider test, +1 Flutter widget test. Gates: cargo 214 ok (core 114 / export 10 / ffi 54+1 ign / storage 32 / format 4), clippy -D warnings clean, flutter analyze 0, flutter test 80/80.

- 2026-12-12 (WebDAV `dav://`/LAN fix & multiple uniquely-named endpoints for import/export, user screenshot report) — fixed two bugs blocking WebDAV setup and added multi-endpoint support end-to-end: (1) **Serde alias + `dav://`/LAN URL support (`rust/gpen-storage/src/providers.rs`)**: added `#[serde(alias = "webdav")]`, `#[serde(alias = "gdrive")]`, and `#[serde(alias = "icloud")]` on `ProviderKind` so `"webdav"` from `StorageDialog` no longer fails with `unknown variant 'webdav', expected 'webDav'`; added `normalize_webdav_url` (`davs://` → `https://`, `dav://` → `http://`) and `is_local_or_lan_host` (loopback, RFC-1918 `10/8`, `172.16/12`, `192.168/16`, link-local, `*.local`/`*.lan`/`*.home`) so LAN NAS URLs like `dav://192.168.1.203:30035` work while public hosts still enforce HTTPS. (2) **Multiple uniquely-named endpoints (`rust/gpen-ffi/src/providers.rs`, `flutter/lib/providers.dart`, `export.dart`, `home.dart`)**: added `id` and `name` to `ProviderConfig` / `ProviderInfoDto` / `ProviderRow` and `providers_delete(id)`; `providers_configure` allows multiple endpoints per provider kind, enforces case-insensitive unique names across all configured endpoints, preserves saved passwords/tokens when editing an endpoint without retyping secrets, and keeps legacy single-endpoint configs backward compatible; `StorageDialog` now lists all configured endpoints with tap-to-edit, per-endpoint Sync/Import & Delete buttons, `+ New endpoint`, and a unique `Endpoint name` field; `BookshelfScreen` gains an **Import from endpoint** dialog (`_ImportDialog`, `shelf-import-btn`) and reloads the shelf after sync; `_ExportDialog` and `exportDestinationUri` select and open the exact chosen named endpoint by `id`. Tests: +1 Rust FFI multi-endpoint/`dav://` test, updated storage validation test, +1 Flutter widget test (configure two WebDAV endpoints, reject duplicate name, import & export from chosen endpoint), updated `exportDestinationUri` unit test. Gates: cargo 215 ok (core 114 / export 10 / ffi 55+1 ign / storage 32 / format 4), clippy -D warnings clean, flutter analyze 0, flutter test 81/81.

- 2026-12-12 (cell edit `-`/`+` steppers for gutter & border thickness, user request) — replaced the sliders for cell gutter width and cell border line thickness in both the inline `selected-cell-bar` and `_CellStyleDialog` (`flutter/lib/home.dart`) with `_CompactStepper` (`24×24` `-` and `+` buttons separated by a `2 px` gap plus value readout): gutter steps `1 px` per click (`0..200 px`), and border line thickness steps `0.5 px` per click (`0.0..24.0 px`), with optimistic `_liveBorderWidth`/`_liveGutterWidth` tracking so rapid clicks accumulate accurately. Updated widget tests in `flutter/test/home_test.dart` to assert exact `±0.5` thickness and `±1` gutter steps. Gates: cargo unchanged (215 ok, clippy clean), flutter analyze 0, flutter test 81/81.

- 2026-12-12 (WebDAV sync/export hang fixes, live connection testing, progress indicators & HTTP activity trace, user report) — fixed why WebDAV sync/export greyed out buttons and hung, and added upfront connection verification and live traces across Rust and Flutter: (1) **WebDAV root-URL & protocol fixes (`rust/gpen-storage/src/providers.rs`)**: fixed `WebDavStore::strip_base` for root URLs with no path component (e.g. `http://192.168.1.203:30035`, where missing `/` previously returned `""` for every href); sent trailing `/` on collection `PROPFIND` and `MKCOL` + `Content-Type: application/xml; charset=utf-8` and disabled silent `reqwest` redirect rewriting (`Policy::none()`, surfacing 3xx with its `Location` header); parsed `<*:response>` blocks to detect `<*:collection` even without trailing `/`; scoped full WebDAV syncs (`prefix == ""`) to GutterPen's 7 library directories (`library`, `books`, `docs`, `exports`, `templates`, `cell-templates`, `stamps`) so shared NAS roots are never crawled. (2) **Fail-fast sync, fast single-file export & HTTP tracing**: added `RemoteStore::test_connection()` (WebDAV `PROPFIND` Depth:0 with `OPTIONS` fallback on 405; Drive `files?pageSize=1`) and `take_trace()` plus `[gpen-remote]` stderr logging (never printing credentials); `sync_two_way` now tests connectivity upfront (failing fast on auth/network errors instead of looping 10–60s per file), lists remote files once upfront to skip wasted `GET`s for new files, aborts after 3 consecutive remote errors, and uses a fast single-file upload path for exports (`_ExportDialog` now passes `bookPrefix: rel`). (3) **Connection testing, progress bars & trace viewer (`rust/gpen-ffi/src/providers.rs`, `flutter/lib/providers.dart`, `home.dart`)**: added `providers_test` FFI + `ProviderTestDto` and `trace` on `SyncReportDto`; `StorageDialog` automatically tests remote access before saving (blocking save on failure with exact HTTP status/error + trace) and offers a **Test** button; `StorageDialog`, `_ImportDialog`, and `_ExportDialog` show `_ActivityIndicator` (`LinearProgressIndicator` + status text) while busy and an expandable `_TraceBox` showing each HTTP call, status, and duration. Tests: +1 Rust storage root-NAS/collection/401/single-file test, +1 Flutter widget test locking connection test gate + progress indicators + single-file export prefix. Gates: cargo 216 ok (core 114 / export 10 / ffi 55+1 ign / storage 33 / format 4), clippy -D warnings clean, flutter analyze 0, flutter test 82/82.