# Dev quickstart

Requires Node ≥ 22 and pnpm 12 (see `packageManager` pin).

```bash
pnpm install
pnpm test        # unit tests (format + engine) — vitest
pnpm build       # typecheck packages + production build of apps
pnpm test:e2e    # browser E2E (builds nothing; needs `pnpm build` first — serves the prod build)
pnpm dev         # stylus-lab dev server (http://localhost:5173) — the device-matrix tool
pnpm dev:web     # GutterPen app: bookshelf + editor (http://localhost:5174)
```

## Repo map
- `packages/format` — `.gpen` v0 zip format (spec: `docs/format-v0.md`)
- `packages/engine` — framework-free engine: input pipeline, tiled raster + brush tools,
  undo, persistence, **cells (geometry/transform/line styles/templates) + library** (M2)
- `packages/ui` — shared UI bits (still a stub)
- `apps/stylus-lab` — the device probe page (see below)
- `apps/web` — the GutterPen app (React shell + engine; see below)
- `e2e/` — browser E2E specs (playwright-core against a system Chromium-family browser;
  `GPEN_E2E_BROWSER` env overrides the browser search list). Specs: M2 books/cells,
  M3 tools, M4/M4b lettering, M5 export, storage, tablet-UI (CDP touch emulation),
  a11y-keyboard (accessible names, dialogs, keyboard shortcuts, focus ring).

## Using the GutterPen app (`pnpm dev:web`)
**Bookshelf** (`#/`): create books (title + first-page template), open, delete.
**Editor** (`#/b/<bookId>`): page thumbnails + add/duplicate/remove pages; Template…
applies a stock or saved user template; "Save as template" keeps the current page's
cells for reuse. Tools 1–9 + 0 (or toolbar): Ink Pen, Pencil, Pastel, Chalk, Flat
Brush, Soft Brush, Airbrush, Eraser, Fill, Stamp — plus any tools from imported
tool packs (Packs… button; `.gtoolkit` zip import/export). Pen/mouse draw
(pressure-driven); one finger pans, two pinch-zoom; wheel zooms at cursor;
space/middle/alt-drag pans. Ctrl+Z / Ctrl+Shift+Z / Ctrl+Y undo-redo.
**Stamp tool**: pick a user stamp in the toolbar picker or hit ＋ Stamp… to draw
one on the 160px scratch canvas (auto-trimmed, saved to the library, survives
reload). **Packs…**: export the core pack or import a `.gtoolkit` file —
imported tools appear in the toolbar immediately.
**Letter mode** (`L` or the 💬 button): ＋ Balloon / ＋ Text add topmost
objects. Click to select, drag to move, corner handles resize, the round handle
above rotates, and the tail's anchor dot drags to the speaking character.
Double-click edits the lettering inline (Enter/blur commits, Escape cancels).
Controls: size, color, bold, caps, fill (opaque/transparent), tail style
(pointed/rounded/thought/shout/none), and **in cell** (clip the object to the
cell containing its center). Del removes the selection. Lettering auto-fits and
re-wraps as you resize.
**Cells mode** (`C` or the ▦ button): click a cell to select (drag body = move,
edge = resize rect/ellipse, handles = vertices on polygon/freehand), drag empty
space = new freehand cell, Del removes, double-click opens the cell's own canvas
(design §3.1: drawings compose back through the cell, clipped + transformed).
With a cell selected, **alt-drag / alt-wheel** (touch: 1-finger / 2-finger pinch)
pan/zoom the cell's view into its canvas; the **rotate handle** above the cell
(mouse/pen drag about the cell center, Shift snaps 15°; touch: two-finger twist)
turns that view; the toolbar exposes border width/color (+ calligraphy nib
angle) for the selection; Escape deselects / returns to the page.
**Drawings menu** (side panel): every page and cell canvas — open any one.
**Select mode** (`S` or the ▭ button): drag a rect, then Ctrl+C / Ctrl+X /
Ctrl+V — copy or cut the region and paste it into **any drawing** (another
page or a cell canvas), centered on your cursor. In letter mode, Ctrl+C/X/V
copy/cut/paste the selected **object** (balloons/text) across pages instead.
Ctrl+S saves everything. **Undo is mode-aware** (DESIGN §3.4): in draw mode
and on cell canvases Ctrl+Z/Ctrl+Shift+Z undo raster strokes; in cells/letter
modes they undo vector edits (cell/object changes — one drag = one step,
style/color drags merge). The toolbar Undo/Redo buttons follow the same rule.
**Lettering styles**: with a balloon/text selected, the toolbar has size,
color, bold, caps, **style presets** (Plain/Inked/SFX/Outline), and for
balloons: fill + border colors, fill mode, tail style, and contain-in-cell.
Autosave (700 ms debounced, OPFS) restores automatically on reload — if a restore
fails the app will **not** overwrite the stored doc. Action feedback (copied/
cut/pasted/exported…) shows in `#msg`; autosave state in `#status`.

**Export** (topbar Export…): current page as PNG, whole book as CBZ (comic
archive), PDF (72/150/300 dpi presets, high/medium/low JPEG quality), or a
**webtoon vertical strip** (1080 px-wide stacked PNG, scroll-ready §6.15). Exports
render through the same compositor as the screen (`paintPage`), and open
surfaces are authoritative — unsaved ink is included. The destination
dropdown picks where files go: download, or any configured storage system;
“Email / share…” sends the book as a zip via the Web Share API (download
fallback where unsupported).

**Storage** (bookshelf Storage… or #/storage): add as many storage systems
as you want. Local disk is the default (browser OPFS; on desktop Chromium you
can point it at a real folder — e.g. Documents/gutterpen — via the folder
picker). WebDAV: server URL + optional user/pass; the target directory
(default `gutterpen`) is created during **Test connection**. Google Drive:
paste an OAuth client ID (drive.file scope — GutterPen only sees files it
creates), save, then Connect. iCloud appears on iOS only (ships with M6).
The Full backup section zips everything (library, books, stamps, templates —
credentials excluded) to a chosen system, as an email/share attachment, or as
a download.

## Device testing & clean builds

```bash
node scripts/probe-browsers.mjs        # stylus-lab capability probe per installed browser
node scripts/smoke-headed.mjs          # headed smoke on a real window + screenshot
GPEN_E2E_BROWSER=/usr/bin/brave-browser pnpm test:e2e   # full E2E on another browser

podman build -t gutterpen-build .      # containerized toolchain (node:24-slim + corepack pnpm)
podman run --rm gutterpen-build pnpm test                 # full unit suite, zero host deps
```

pnpm needs no global install: `corepack pnpm …` (or `corepack enable pnpm`) honors
the repo's `packageManager` pin. Results land in `docs/testing/` (probes JSON,
screenshots, device matrix). Vivaldi/Firefox quirks: see the matrix notes.

## Testing on tablets / other devices over LAN

To try the browser build on an iPad or Android tablet on the same wifi:

```bash
pnpm dev:lan          # dev server with HMR on 0.0.0.0:5173 (steps off busy ports)
pnpm preview:lan      # or: production build + vite preview on 0.0.0.0:4173
scripts/serve-lan.sh --port 8080    # same thing, explicit port
```

The script prints both URLs — type the `http://<machine-ip>:<port>/` one into
the device's browser. If the device can't connect, allow the port through the
firewall (`sudo ufw allow 5173/tcp`) and check the devices share the same wifi
(subnets/guest isolation block mDNS and LAN traffic).

What works differently on a plain-http LAN origin (not a secure context):

- **Persistence**: OPFS is unavailable, so the app falls back to **IndexedDB**
  (`__gpenStoreInfo.id === "idb"`; locked in by `e2e/idb-fallback.mjs`). Books,
  pages and ink still survive reloads — just slower and per-origin.
- **"Real folder" storage** (File System Access API) is unavailable — use OPFS/
  IndexedDB or the desktop app for folder access.
- **Google Drive connect**: the OAuth redirect origin must be authorized for
  this `http://<ip>:<port>` origin in Google Cloud Console (or skip Drive and
  use the Drive-for-Desktop + local-folder route on the desktop app).
- **Stylus raw events**: `pointerrawupdate` needs https or localhost, so LAN
  http sessions fall back to coalesced/regular pointer events (pen input
  itself — pressure/tilt — still works).

Everything else (drawing, cells, export, shortcuts, rotation) behaves the same
as on localhost.

## Desktop app (Electron)

```bash
pnpm build                      # builds all packages incl. apps/desktop
pnpm --filter desktop dev       # compile + launch the Electron window
GPEN_DEV_URL=http://localhost:5174 pnpm --filter desktop dev   # HMR against vite
```

The shell serves the built web app from a loopback origin (normal browser
behavior: OPFS, fetch). The context-isolated preload bridge adds desktop-only
storage: an **SFTP** kind on the Storage page (host/port/user/pass; the target
dir — default `gutterpen` — is created on Test connection) and a **Save to
disk…** button in the Export dialog (native Save-as… dialog). SFTP logic is
unit-tested without a server (`apps/desktop/test/`); the window itself needs a
real desktop (no display in the dev container).

For E2E/debug the canvas exposes `window.__gpen = { editor, view, drawFrame,
rasters, exportPagePngBytes, exportBookCbzBytes, exportBookPdfBytes,
forceFullRedraw, screenToPage }`. Hidden tabs throttle rAF, so E2E must call
`drawFrame()` explicitly after drawing before sampling canvas pixels, and
`await editor.saveAll()` before navigating/reloading.

## Using stylus-lab (device matrix tool)
1. `pnpm dev`, open the URL **on the device under test** (same LAN: use the
   network URL vite prints; localhost works for the dev machine itself).
2. Draw a few pen strokes, a finger stroke, and a mouse stroke on the canvas.
   The live panel shows pointerType / pressure / tilt / alt-az / buttons per
   event; the session panel accumulates coalesced-batch size, dispatch lag, and
   input→frame estimate.
3. Read **Hints**: it prints the exact remediation (e.g. "enable Windows Ink")
   when it sees the pressure-stuck-at-0.5 sentinel or pen-as-mouse.
4. Fill the three Device-info boxes (model, pen/driver, session — on Linux
   record **X11 or Wayland**), press **Export probe result JSON** (also copies
   to clipboard), and paste the numbers into
   `docs/testing/device-matrix.md`.
5. **Save strokes .json** from any real-device pen stroke and commit it under
   `packages/engine/testdata/` as an input-replay fixture.

### Interpreting results
- **Sentinel**: pressure exactly `0.5` = "no sensor" per spec (mice, fingers on
  iOS, or a pen whose pressure never reached the browser).
- **input→frame** shows `—` for *synthetic* events (scripted tests): constructor
  events use a relative timestamp; the metric needs real device input. Dispatch
  lag works either way.
- `raw events OBSERVED: no` with `pointerrawupdate detected: yes` is expected on
  Safari (never fires) and on secure contexts where Chromium/FF fire it only for
  real input.
- `pointerrawupdate` needs **https or localhost** — LAN IPs over http won't see
  raw events.
