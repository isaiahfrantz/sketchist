# Dev quickstart

Requires Node ≥ 22 and pnpm 12 (see `packageManager` pin).

```bash
pnpm install
pnpm test        # unit tests (format + engine) — vitest
pnpm build       # typecheck packages + production build of apps
pnpm dev         # stylus-lab dev server (http://localhost:5173) — the daily driver for now
pnpm dev:web     # app-shell placeholder
```

## Repo map
- `packages/format` — `.gpen` v0 zip format (spec: `docs/format-v0.md`)
- `packages/engine` — framework-free engine; today: input types, capability
  probe, sample expansion, diagnostics (`src/input/`)
- `packages/ui` — React shell lands in M2
- `apps/stylus-lab` — the device probe page (see below)
- `apps/web` — M1 drawing sandbox (see above; grows into the real app in M2)

## Using the M1 drawing sandbox (`pnpm dev:web`)
Tools 1–5 (or toolbar): Ink Pen, Pencil, Soft Brush, Eraser, Fill. Pen/mouse
draw (pressure-driven); one finger pans, two pinch-zoom; wheel zooms at cursor;
space/middle/alt-drag pans. Ctrl+Z / Ctrl+Shift+Z / Ctrl+Y undo-redo. Autosave
(700 ms debounced, OPFS) restores automatically on reload — if a restore fails
the app will **not** overwrite the stored doc.

For E2E/debug the page exposes `window.__gpen = { page, view, persist, store,
drawFrame, restoredFromDisk }`. Hidden tabs throttle rAF, so E2E must call
`drawFrame()` explicitly after drawing before sampling canvas pixels, and
`await persist.saveNow()` before navigating.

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
