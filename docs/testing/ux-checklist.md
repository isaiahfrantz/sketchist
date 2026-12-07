# UX checklist (human layer)

Automation (`pnpm test:e2e`, stylus-lab) proves the UI *behaves*; this checklist
covers what it cannot judge — *feel, ergonomics, discoverability*. Run it per
milestone and per real device; record results in `device-matrix.md` and export
the stylus-lab JSON (`docs/testing/probes/`). A window run: `pnpm dev:web`
(browser) or `pnpm --filter desktop dev` (desktop shell).

## 1. Drawing feel (per tool — all 10 + any imported pack)
- [ ] Slow stroke: smooth, no jitter or dabbing artifacts
- [ ] Fast stroke: continuous line, taper feels natural (no sudden thinning)
- [ ] Pressure changes (pen): width/opacity respond smoothly; mouse/finger fallback usable
- [ ] Textured tools (pencil/pastel/chalk): grain visible but not noisy
- [ ] Flat brush: orientation follows the stroke; airbrush: soft edge, build-up feels controlled
- [ ] Stamp: spacing reads as distinct marks; eraser: clean edges, no halo
- [ ] Undo/redo: instant, no visual flicker

## 2. Input & palm rejection
- [ ] Pen draws, finger does not (touch pans/pinches only)
- [ ] Palm resting on screen while drawing: no stray marks (stylus-only filtering)
- [ ] Hover (capable hardware): cursor/ghost behaves; barrel buttons mapped

## 3. Viewport gestures
- [ ] Wheel zoom at cursor; pinch zoom; one-finger pan; space/middle/alt pan
- [ ] Cell view transform (alt-drag/wheel, touch 1/2-finger): content follows the gesture, no drift
- [ ] Zoom limits feel sane (no getting "lost" at min/max)

## 4. Workflow smoothness & discoverability
- [ ] New user can reach: book → template → draw → cell → lettering → export without docs
- [ ] Mode buttons (Draw/Cells/Letter/Select) + shortcuts (C/L/S, 1–9/0, Ctrl+Z/Y/S) discoverable
- [ ] Select mode: copy/cut/paste across drawings obvious (toolbar hint present)
- [ ] Storage setup page: a first-timer can add WebDAV/local and test it unaided

## 5. Visual quality
- [ ] Chrome contrast/readable at small sizes; buttons have visible affordance
- [ ] Lettering legible at default size inside balloons; auto-fit keeps it inside
- [ ] Cell borders/clip preview clear; selection states unmistakable
- [ ] Exported PNG/CBZ/PDF/webtoon match what was on screen (spot-check one)

## 6. Performance feel (on target hardware, not just headless)
- [ ] No visible input→pixel lag on a typical page (stylus-lab: input→frame p50/p95)
- [ ] Long session (30+ min, many pages/cells): no slowdown or memory growth
- [ ] iPad/WKWebView: the real target — verify early on real hardware (DESIGN §6.19)

## Recording
Date · device/OS · browser/shell · session type · notes · stylus-lab export path.
Failures that are *functional* become E2E checks; *feel* notes stay here + matrix.
