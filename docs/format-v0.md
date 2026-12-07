# `.gpen` file format — v0 (experimental)

Implemented in `packages/format` (`@gutterpen/format`). v0 is unstable until M5;
`schemaVersion` guards forward compatibility — unknown versions are rejected,
never guessed.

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
