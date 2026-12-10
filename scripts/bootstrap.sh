#!/usr/bin/env bash
# M1 toolchain bootstrap (ARCHITECTURE_PLAN.md §6/§8): Rust stable + Flutter
# stable (+ flutter_rust_bridge_codegen CLI). Idempotent; safe to re-run.
#
# Notes:
#  * Linux dev host covers desktop + Android; iOS/macOS builds run on CI
#    macOS runners only (DESIGN.md §8).
#  * Flutter Linux DESKTOP builds additionally need clang/cmake/ninja + GTK
#    dev libs; `flutter analyze` / `flutter test` do not.
set -euo pipefail

if ! command -v rustup >/dev/null 2>&1 && [ ! -x "$HOME/.cargo/bin/cargo" ]; then
  echo "== installing rustup (stable, minimal)"
  curl -sSf https://sh.rustup.rs | sh -s -- -y --default-toolchain stable --profile minimal
fi
# shellcheck disable=SC1091
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"
cargo --version

FL="${FLUTTER_DIR:-$HOME/flutter}"
if ! command -v flutter >/dev/null 2>&1 && [ ! -x "$FL/bin/flutter" ]; then
  echo "== cloning Flutter stable (shallow) into $FL"
  git clone --depth 1 -b stable https://github.com/flutter/flutter.git "$FL"
fi
"$FL/bin/flutter" --version
"$FL/bin/flutter" config --no-analytics

if ! "$FL/bin/dart" pub global list 2>/dev/null | grep -q flutter_rust_bridge_cli; then
  echo "== activating flutter_rust_bridge_cli"
  "$FL/bin/dart" pub global activate flutter_rust_bridge_cli
fi

echo "== bootstrap OK (add \$FL/bin and ~/.cargo/bin to PATH)"