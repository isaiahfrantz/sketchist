#!/usr/bin/env bash
# Sketchist quick Linux test harness.
#
#   scripts/run-linux.sh          flutter run -d linux (debug Dart + hot reload)
#   scripts/run-linux.sh test     flutter test (incl. the real-FFI round trip)
#   scripts/run-linux.sh check    flutter analyze + cargo clippy + cargo test
#   scripts/run-linux.sh setup    ONE-TIME: install the Linux desktop toolchain
#
# What a Linux test run actually needs:
#   1. system toolchain (clang + GTK 3 dev libs) — `setup` mode, one time;
#   2. rust/target/release/libsketchist_ffi.so — the generated bridge hardcodes
#      that io dir at codegen time, so even debug Flutter runs load it; the
#      cargo build below is incremental (a no-op when nothing changed);
#   3. the Flutter runner build — incremental; first build takes minutes,
#      later `run`s start in seconds with hot reload.
# `flutter test` needs (1) skipped: the headless test harness has no GTK dep.
set -eu
cd "$(dirname "$0")/.."
export PATH="${HOME}/.cargo/bin:${HOME}/flutter/bin:${PATH}"
# Flutter 3.50 made Impeller+GLES the default Linux backend; on NVIDIA Maxwell
# (Quadro M2200, driver 580) its framebuffer combo is GL_FRAMEBUFFER_UNSUPPORTED
# and the embedder dies at startup. The Vulkan backend renders clean — opt in
# by default, overridable from the caller's environment.
export FLUTTER_LINUX_RENDERER="${FLUTTER_LINUX_RENDERER:-vulkan}"

MODE="${1:-run}"
shift || true

missing_linux_deps() {
  missing=""
  command -v clang++ >/dev/null 2>&1 || missing="$missing clang"
  pkg-config --exists gtk+-3.0 2>/dev/null || missing="$missing libgtk-3-dev"
  echo "$missing"
}

native_lib() {
  echo "==> native lib (incremental; no-op when unchanged)"
  (cd rust && cargo build -p sketchist-ffi --release)
}

pub_get_once() {
  [ -d flutter/.dart_tool ] || (cd flutter && flutter pub get)
}

case "$MODE" in
  setup)
    echo "==> refreshing apt index (stale lists on this box caused the"
    echo "    'not going to be installed' dependency conflicts)"
    sudo apt update
    echo "==> installing Linux desktop toolchain (sudo apt)"
    if ! sudo apt install -y clang libgtk-3-dev mesa-utils; then
      echo "" >&2
      echo "install failed — diagnostics:" >&2
      apt-mark showhold >&2 || true
      apt-cache policy clang clang-22 libx11-6 libgtk-3-dev 2>&1 | head -25 >&2 || true
      echo "" >&2
      echo "If candidates still trail installed versions the mirror is behind:" >&2
      echo "  sudo apt full-upgrade    # or point sources at archive.ubuntu.com" >&2
      exit 1
    fi
    flutter doctor 2>/dev/null | sed -n '/Linux toolchain/,/Connected/p' || true
    ;;
  run)
    deps="$(missing_linux_deps)"
    if [ -n "$deps" ]; then
      echo "Linux desktop toolchain incomplete: $deps" >&2
      echo "one-time fix:  sh scripts/run-linux.sh setup" >&2
      echo "(or:           sudo apt install -y $deps)" >&2
      exit 1
    fi
    native_lib
    pub_get_once
    echo "==> flutter run -d linux (hot reload available)"
    cd flutter && exec flutter run -d linux "$@"
    ;;
  test)
    native_lib
    pub_get_once
    echo "==> flutter test"
    cd flutter && exec flutter test "$@"
    ;;
  check)
    native_lib
    pub_get_once
    echo "==> flutter analyze"
    (cd flutter && flutter analyze)
    echo "==> cargo clippy"
    (cd rust && cargo clippy --workspace --all-targets -- -D warnings)
    echo "==> cargo test"
    (cd rust && cargo test --workspace)
    ;;
  *)
    echo "usage: $0 [run|test|check|setup]" >&2
    exit 2
    ;;
esac