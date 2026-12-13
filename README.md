# Sketchist

Cross-platform comic drawing app built with **Flutter** (UI & Impeller canvas presentation) and **Rust** (tiled RGBA raster engine, brush physics, cell geometry, selection/flood-fill, export, and SHA-256 cloud sync via `flutter_rust_bridge`).

Offline-first, no account required. Bookshelf → books → pages with panel templates and dynamic gutter-reforming cells, custom stamps, color PNG/SVG/PDF export, and optional `.books/` SHA-256 sync to WebDAV / Google Drive.

**Living docs:** [DESIGN.md](DESIGN.md) (plan & decision log) · [HANDOVER.md](HANDOVER.md) (state of play & gates) · [AGENTS.md](AGENTS.md) (repo conventions).

## Layout
- `rust/` — Cargo workspace (`sketchist-core`, `sketchist-format`, `sketchist-export`, `sketchist-storage`, `sketchist-ffi`)
- `flutter/` — Flutter app targeting Linux, macOS, Windows, Android, and iOS
- `scripts/` — toolchain bootstrap & Linux dev/container build scripts
- `docs/` — format spec, storage guide, and device testing matrix

## Common commands (`just`)
- `just test` — Rust unit tests (`cargo test --workspace`)
- `just lint` — Rust clippy (`cargo clippy --workspace --all-targets -- -D warnings`)
- `just ffi-lib` — build optimized `rust/target/release/libsketchist_ffi.so`
- `just flutter-analyze` / `just flutter-test` — Flutter static analysis & widget/FFI tests
- `just codegen` — regenerate `flutter_rust_bridge` bindings after Rust FFI changes
- `just dev` — launch Linux desktop app in debug mode with hot reload
- `just container-build` / `just container-run` — build a relocatable Linux release bundle (`build/linux/bundle/`) inside podman and launch it on the host
- `just container-test` — run the Flutter gates (`flutter analyze` + `flutter test`) inside the podman build container (canonical Flutter/Dart path)
- `sh scripts/make-app-icons.sh` — regenerate every platform app icon from `sketchist.png` (ImageMagick; re-run after editing the source art)

## Linux releases

Publishing a release on `main` runs `.github/workflows/release-linux.yml`, which builds the Linux bundle and attaches to the release: `sketchist-linux-x86_64.tar.gz` (relocatable bundle — extract and run its `install.sh` for a user-level install with menu/taskbar icon) and `Sketchist-x86_64.AppImage` (self-contained, icon included).
