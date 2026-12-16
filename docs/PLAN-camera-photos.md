# Camera & Photo Gallery — deferred implementation plan

Status: **NOT scheduled** (user decision 2026-12-16, night of the alignment-fix
session). Nothing from this plan ships until it is explicitly re-scoped. This
file preserves the agreed design so implementation can start cold later.

## User spec (verbatim requirements)

- A **camera tool**, greyed out/disabled when the system has no camera.
- Selecting it opens a **large popup**: live camera view, front/back camera
  switch (tablets/phones), a **quality slider that shows the resulting file
  size** (KB/MB/GB), and several effects (black & white, pencil drawing,
  negative, other transforms).
- The toolbar button is a **dropdown**: one icon = take a new photo; a second
  grid icon = **photo gallery browser**. Picking a gallery photo closes the
  dialog and shows an outline **bound to the cursor until the page is clicked**
  to paste it. Once placed, the photo is selectable/movable/resizable.
- A **context menu on the selected photo**: flip H/V, crop, parity with the
  camera-dialog tools, etc.
- Photos appear as objects in the left sidebar bar. Deleting from the list or
  canvas removes **only the view** — gallery deletion happens exclusively in
  the gallery.
- Home page gains a **Gallery item** (like a book) showing total photo count
  and disk usage; the gallery is **global to the project**, not per book.
  Book info shows how many photos are associated with that book and their size.
- Pasting a photo onto a page creates a **hardlink** (no copy) associated with
  that page. **Editing** a placed photo mints a **new gallery copy** which is
  the one linked to the page. Book **export/backup packs** its associated
  photos.

## Agreed architecture (decisions already made and prototyped)

Implemented once as `flutter/lib/photos.dart` + dialogs, then **reverted** at
the user's request — re-deriving from scratch is not necessary; the prototypes
validated every assumption below.

1. **Zero FFI changes.** Placed photos persist through the existing opaque-JSON
   top-object pipeline (`lettering.addObject/updateObject/deleteObject`,
   `kind: "photo"` fields `x/y/w/h/photo/flipH/flipV/onTop`) — Rust's lettering
   renderer ignores unknown kinds, so nothing breaks; Dart composites them.
2. **Storage layout** under the configured library root (obtained via the
   existing `libraryRoot()` FFI): global gallery at `<root>/gallery/<id>.png`,
   per-book associations as hardlinks under `<root>/books/<bookId>/photos/
   <galleryId>.png`. Hardlink via `Process.run('ln', ...)` on Unix /
   `mklink /H` on Windows, plain-copy fallback when linking fails. No new index
   file — directories are scanned.
3. **Effects** are CPU pixel transforms applied at capture/edit time
   (deterministic across platforms): grayscale (luma), channel inversion, and a
   cheap pencil-sketch approximation (grayscale + local-contrast darkening);
   re-encoded via `decodeImageFromPixels` + picture rasterization.
4. **Camera capture** uses the `camera` plugin (`^0.11` resolves cleanly):
   `availableCameras()` gates the UI (empty ⇒ greyed button), multi-camera
   devices get the front/back switch, quality steps map to resolution presets
   + jpeg quality with an indicative size estimate for the slider readout.
5. **Editor integration points** (all mapped against current code):
   `PageEditorState` parses `kind:"photo"` alongside balloons/texts in
   `_refreshBalloons`; `TopObjectsPainter` takes `photos`/`photoImages`/
   `placingBox` params and interleaves them by z-order; placement reuses the
   cursor-follow pattern; drag/resize mirror the text-field handle machinery
   (`cornerHit`/`Resize` with pinned opposite corner, min 8×8, no mirroring);
   selection shows a floating context bar (flip H/V, crop-as-aspect → mints a
   new gallery photo + re-links, replace via gallery picker, delete-from-view);
   sidebar rows for photos; `_BookShelfSummary` grows photo counts/sizes and
   the shelf grows a Gallery card opening the manager dialog.
6. **Export packing** was the one unresolved piece: page export runs through
   the Rust compose path (`compose_page_full`), which does not know about
   Dart-side photo objects — options are (a) pre-composite photos into the
   raster surface before encode, (b) extend the Rust renderer with a photo
   kind, or (c) ship associated photos as loose files inside the backup
   archive. Decide during re-scoping.

## Suggested phasing (as approved before cancellation)

1. Gallery data layer (PhotoStore + hardlink semantics + storage accounting)
2. Photo top object (placement, move/resize, sidebar, context bar)
3. Camera dialog (capture, quality→size slider, effects)
4. Toolbar split-button, home-page Gallery item, per-book photo stats,
   export packing

## Risks / open questions for later

- `camera` plugin desktop coverage: Windows/macOS yes; **Linux support is
  spotty** — the greyed-out fallback covers it, but verify per platform.
- Windows hardlinks work without admin via `mklink /H`; some filesystems
  (FAT/exFAT removable media) fail → silent copy fallback is the contract.
- Crop UX: the prototype used aspect-preset center-crop; a draggable crop
  region would be nicer but costs more — revisit if the feature returns.
