# File & storage layout (current) + `.gpen` history

> **Current (Flutter + Rust):** the app does **not** write `.gpen` archives — library
> data lives on disk as a JSON + tile tree (below). The `.gpen` zip container was the
> TypeScript-era book archive format; DESIGN §5.2 still specifies it, and archive
> import/export is an open parity gap (HANDOVER Remaining #5). The original v0 spec
> is preserved as the appendix at the bottom of this file.

## Current on-disk layout (Flutter + Rust)

Library root: `~/.local/share/sketchist/` (XDG data dir). Config + credentials live
in `~/.config/sketchist/` (`config.json`, `providers.json` 0600, `settings.json`;
legacy `~/.config/gutterpen/` auto-migrates on first run) — see
`tutorials/storage.md`.

| Path | Content |
|---|---|
| `library/index.json` | book metadata array (`BookMeta`: id, title, rtl, page order, timestamps) |
| `books/<bookId>/book.json` | book record: pages (ids, order, doc ids), page setup (gutter, border width/color) |
| `docs/<docId>/page.json` | page vector scene: cells (shape JSON `{kind, points}` or legacy `{x,y,w,h}`), objects (balloons/text — opaque JSON, z-order = array index), setup |
| `docs/<docId>/tiles/<tx>,<ty>.png` | 256 px straight-alpha RGBA raster tiles (PNG via `sketchist-format`; decoders are dimension-capped) |
| `docs/<docId>/history.json` | persisted per-page undo/redo tile-diff history |
| `exports/` | export outputs (PNG/SVG/PDF; the destination dialog can also write to a provider endpoint) |

Page doc ids are `<bookId>--<pageId>` (the `docs/<bookId>--` prefix scopes tiles per
book, which is what makes per-book sync/offload possible). Writes are atomic
(sibling `.gpen-tmp-<pid>-<seq>` temp + rename); temp markers and secret paths are
excluded from sync (`is_sync_excluded`).

Remote (`.books/` sync): `.books/<bookId>/` holds the SHA-256 manifest per copy
(primary + named backups); conflict copies land in `copies/<copyId>/`.

**Not implemented (DESIGN §5.2 open):** `.gpen` book archive import/export, CBZ,
webtoon strip. The TS-era deterministic-zip spec below is the reference schema if
/when the archive format is ported.

---

# Appendix — `.gpen` v0 spec (TypeScript era, retired at `f005dbe`)

*Implemented in `packages/format` (`@gutterpen/format`) — deleted with the TS app.
`schemaVersion` guarded forward compatibility — unknown versions were rejected,
never guessed.*

## Container
A zip archive (`application/zip`), entries in **sorted name order**, all JSON
**deterministically serialized** (object keys sorted, arrays preserved) so
identical books produce byte-identical files (diffs, dedupe, future sync).

| Entry | Content |
|---|---|
| `manifest.json` | `{ app:"gutterpen", kind:"book", schemaVersion:0, savedAt, generatorVersion }` |
| `book.json` | `{ id, title, rtl, coverPageId, pageOrder[], createdAt, updatedAt }` |
| `pages/<pageId>/page.json` | one full `PageDoc` per page (see below) |
| `layers/…`, `assets/`, `previews/` | reserved (M1+ raster tiles, stamps/textures, cover thumbnails) |

## PageDoc (v0)
```json
{ "id": "p1",
  "background": { "kind": "blank" } | { "kind": "template", "templateId": "grid-9" },
  "layers": [{ "id": "…", "name": "Line art", "visible": true, "opacity": 1, "kind": "raster" }],
  "cells": [],
  "objects": [] }
```
`cells` (vector cell scene) is designed in M2; `objects` (balloons/text) in M4 —
v0 keeps them as opaque arrays so older files still load.

## Validation rules (loadBook throws `FormatError`)
- zip magic must be `PK`
- `manifest.json` present, `app`/`kind` correct, `schemaVersion` in supported set
- every `pageOrder` id has `pages/<id>/page.json` with matching `id`; no orphan page files
- on save: unique page ids, `pageOrder` ≡ page set, `coverPageId` ∈ pages

## Tests
`packages/format/test/format.test.ts` — round trip, byte-determinism, all
validation branches (`pnpm test`).
