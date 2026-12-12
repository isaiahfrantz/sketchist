# Dev quickstart

Flutter + Rust app: the `rust/` Cargo workspace holds the engine; the `flutter/` app
presents it through flutter_rust_bridge (bindings generated into `flutter/lib/bridge/`).
The TypeScript app this project started as was retired 2026-12-11 (`f005dbe`, preserved
in git history) — see DESIGN.md §2 for the stack history.

## One-time setup

```bash
just bootstrap     # Rust stable + Flutter stable + flutter_rust_bridge_codegen (idempotent)
just dev-setup     # ONE-TIME Linux desktop toolchain: clang + cmake/ninja + GTK3 dev libs
just ffi-lib       # build rust/target/release/libsketchist_ffi.so (host cargo, incremental)
```

The **podman build container is the canonical Dart path** — host SDK versions drift
(see `Containerfile`). `just container-test` builds the image on first use (it also
re-tags a legacy `gutterpen-flutter-build` image, zero rebuild), stages the host-built
`.so` into a repo copy inside the image, and runs `flutter analyze` + `flutter test`
there. The real-FFI round-trip test (`flutter/test/real_ffi_test.dart`) loads the
staged `libsketchist_ffi.so`, so keep `just ffi-lib` current after Rust changes.

## Everyday commands (all via `just`)

| Command | What it does |
|---|---|
| `just test` | `cargo test --workspace` — engine/format/export/storage/FFI (234 tests, 1 ignored benchmark) |
| `just lint` | `cargo clippy --workspace --all-targets -- -D warnings` |
| `just container-test` | **canonical Flutter gate**: analyze + test inside the podman build image |
| `just container-build` / `container-run` | relocatable Linux release bundle → `build/linux/bundle/` (run: launches on host X) |
| `just dev` | Linux desktop debug run (`scripts/run-linux.sh run`: host `.so` + `flutter run`, hot reload) |
| `just dev-test` | `flutter test` on the host incl. the real-FFI round trip (needs `just ffi-lib` first) |
| `just ffi-lib` | release `libsketchist_ffi.so` — what `native_lib.dart` loads on desktop |
| `just codegen` | regenerate `flutter/lib/bridge/` after Rust FFI changes (includes the workspace target-path fix for the generated bridge) |
| `sh scripts/make-app-icons.sh` | regenerate every platform app icon from `sketchist.png` (ImageMagick 7; re-run after editing the source art) |

Release perf contract (local, quiet host — deliberately not CI-gated):
`cd rust && cargo test --release -p sketchist-ffi` (25 ms/frame cap) and
`cargo test --release -p sketchist-ffi -- --ignored` (hard 8 ms benchmark — currently
~11 ms, an open item: HANDOVER Remaining #1). The debug frame-budget tier is
report-only since 2026-12-12 (debug stamping measures host speed, not regressions).

## Repo map

- `rust/sketchist-core` — the engine (DOM-free): raster (256 px straight-alpha tiles,
  deterministic dab renderers, scanline flood fill), input stabilization, cells
  (geometry, gutter reforming, border linestyles, templates), lettering (balloons,
  tails, text wrap/fit, bundled-font metrics), selection (fuzzy mask + morphology +
  transforms), undo history.
- `rust/sketchist-ffi` — the frb surface: surfaces/strokes, cells, lettering,
  selection, library, providers, export, stamps, settings, shortcuts, history.
- `rust/sketchist-storage` — local FS store (atomic writes), providers (WebDAV,
  Google Drive token, iCloud probe), `.books/` SHA-256 book sync.
- `rust/sketchist-export` — PNG/SVG/PDF compositor + encoders (incl. multi-page PDF).
- `rust/sketchist-format` — PNG/tile codecs (deterministic, bounded decoders).
- `flutter/lib/` — `home.dart` (bookshelf + editor shell + toolbar/dialogs),
  `cell_editor.dart` (cell gizmos/transforms), `balloons.dart` / `text_fields.dart` /
  `top_objects.dart` (lettering top objects, z-order interleaved), `stamps.dart`,
  `book_sync_ui.dart`, `providers.dart`, `export.dart`, `viewport.dart`,
  `shortcuts.dart`, `orientation.dart`, `native_lib.dart` (bundle `.so` resolution),
  `bridge/` (generated — never hand-edit).
- `flutter/test/` — widget tests + the real-FFI round trip (125 tests).
- `scripts/`, `Containerfile`, `justfile` — toolchain entry points.

## Using the app (dev run)

`just dev` launches the Linux desktop app (first run builds the Flutter runner —
minutes; later runs start in seconds with hot reload). Bookshelf → create/open a book
→ editor: page thumbnails sidebar, tool palette, cells (add/shape/move/resize/gutter
reforming), lettering (speech/thought balloons, text fields, tails), stamps (manager,
selection-to-stamp), selection + magic wand, export (page PNG/SVG/PDF; whole-book
PDF/CBZ/webtoon strip), storage providers
+ `.books/` sync. Keyboard shortcuts are GIMP-ish and rebindable (`?` help dialog);
scroll pans, Ctrl+scroll zooms, middle-drag pans, trackpad pinch works on desktop.

Data lives under the XDG config/data dirs: `~/.config/sketchist/` (config,
providers 0600, settings) and `~/.local/share/sketchist/` (library). Legacy
`~/.config/gutterpen/` migrates automatically on first run. On-disk layout:
`docs/format-v0.md`.

## Testing on tablets / other devices

Android: `flutter build apk` / `flutter run -d <device>` from the Linux box (USB or
wireless adb). iOS/iPad: no local Mac — CI macOS runner or rented Mac + TestFlight
(DESIGN.md §8). Real-device stylus verification is an open M6 item (HANDOVER
Remaining #3/#4); the browser-era stylus-lab probe was retired with the TS app.

## Troubleshooting

- **Host `flutter test` can't load the native lib** → run `just ffi-lib` first (the
  generated bridge hardcodes `rust/target/release/`), or use `just container-test`
  (stages the `.so` itself).
- **FRB bindings stale after Rust FFI changes** → `just codegen`, then re-run gates.
  Note the target-path fix the justfile applies after codegen (frb derives the io dir
  from the crate dir; this cargo workspace outputs to `rust/target`).
- **Container image missing/stale** → `just container-test` auto-builds; delete
  `sketchist-flutter-build:latest` to force a fresh `Containerfile` build.
- **Debug frame-budget test prints a slow number** → expected: the debug tier is
  informational (see HANDOVER Remaining #1); gate on the release number.
- **Remote sync diagnostics** → release builds are silent; set
  `SKETCHIST_DEBUG_REMOTE=1` (or legacy `GPEN_DEBUG_REMOTE=1`) for stderr + HTTP traces.