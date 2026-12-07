# GutterPen

Cross-platform comic drawing app: iPadOS, Android tablets, browsers, desktop.
Bookshelf → books → pages with templates, a cell (panel) designer with per-cell
canvases, balloons/lettering tools, and stylus-grade brushes shipped as
extensible tool packs. Offline-first, no account required.

**The plan lives in [DESIGN.md](DESIGN.md).** State of play in [HANDOVER.md](HANDOVER.md). Conventions in [AGENTS.md](AGENTS.md).

Status: **M1 complete** (2026-12-06) — engine core (tiled RGBA raster, brush v1:
pen/pencil/soft brush/eraser/fill, streamline, undo/redo, OPFS autosave with
crash recovery) + drawing sandbox (`pnpm dev:web`). 49 unit tests, browser E2E
verified (draw → save → reload → restore). M0 device runs on real stylus
hardware are still open — see HANDOVER.md.
