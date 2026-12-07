# GutterPen

Cross-platform comic drawing app: iPadOS, Android tablets, browsers, desktop.
Bookshelf → books → pages with templates, a cell (panel) designer with per-cell
canvases, balloons/lettering tools, and stylus-grade brushes shipped as
extensible tool packs. Offline-first, no account required.

**The plan lives in [DESIGN.md](DESIGN.md).** State of play in [HANDOVER.md](HANDOVER.md). Conventions in [AGENTS.md](AGENTS.md).

Status: **M0 implemented** (2026-12-06) — monorepo scaffold, CI, `apps/stylus-lab`
(capability probe + latency, smoke-tested in Chromium), `.gpen` v0 format with
round-trip tests. Remaining M0 item: run stylus-lab on your real hardware and
fill `docs/testing/device-matrix.md` (`pnpm dev` → open on device → Export JSON).
See `docs/tutorials/dev-quickstart.md`.
