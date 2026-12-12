#!/usr/bin/env bash
# Build the Linux bundle inside a podman container; run it on the host.
#
#   scripts/build-linux-container.sh         # release bundle -> build/linux/
#   scripts/build-linux-container.sh run     # build + launch on the host X
#   scripts/build-linux-container.sh test    # flutter analyze + test (gates)
#   scripts/build-linux-container.sh shell   # interactive build environment
#
# The container is the canonical Flutter/Dart path: the host apt mirror cannot
# install the GTK dev libs (see Containerfile) and host SDK versions drift.
#
# The repo is copied into the container MINUS rust/target, flutter/build,
# flutter/.dart_tool and .git, so host tooling caches never see container-SDK
# paths (a package_config.json pointing into /root/.pub-cache would break
# host-side `flutter test`). The bundle is copied back to build/linux/bundle/
# together with the host-built libsketchist_ffi.so inside bundle/lib/, making
# build/linux/bundle/ completely relocatable and runnable from any directory.
set -eu
cd "$(dirname "$0")/.."
IMG="${SKETCHIST_BUILD_IMG:-sketchist-flutter-build:latest}"
LEGACY_IMG="gutterpen-flutter-build:latest"
BUNDLE_DIR="$PWD/build/linux"
MODE="${1:-build}"
shift || true

ensure_image() {
  if ! podman image exists "$IMG"; then
    if podman image exists "$LEGACY_IMG"; then
      echo "==> tagging existing $LEGACY_IMG as $IMG (zero rebuild)"
      podman tag "$LEGACY_IMG" "$IMG"
    else
      echo "==> building image $IMG (first time: several minutes)"
      podman build -t "$IMG" -f Containerfile .
    fi
  fi
}

build_in_container() {
  ensure_image
  mkdir -p "$BUNDLE_DIR"
  podman run --rm \
    -v "$PWD:/src:ro" \
    -v "$BUNDLE_DIR:/out" \
    -v sketchist-pub-cache:/root/.pub-cache \
    -e TAR_OPTIONS=--no-same-owner \
    "$IMG" bash -c 'set -e
      cd /src && tar cf - \
        --exclude=./rust/target --exclude=./flutter/build \
        --exclude=./flutter/.dart_tool --exclude=./.git \
        . | tar xf - -C /work
      cd /work/flutter
      # rootless podman: tar cannot chown extracted artifacts; and a
      # linux-only build must not pull the Android gradle-wrapper
      flutter config --no-enable-android >/dev/null 2>&1 || true
      flutter pub get
      flutter build linux --release
      cp -a build/linux/x64/release/bundle /out/
      echo "bundle at: /out (host: build/linux/)"'
}

stage_native_lib() {
  echo "==> native lib (host cargo, incremental)"
  (cd rust && cargo build -p sketchist-ffi --release)
  mkdir -p "$BUNDLE_DIR/bundle/lib"
  cp -f rust/target/release/libsketchist_ffi.so "$BUNDLE_DIR/bundle/lib/libsketchist_ffi.so"
  rm -f "$BUNDLE_DIR/bundle/lib/libgpen_ffi.so" "$BUNDLE_DIR/bundle/gutterpen"
  echo "relocatable bundle ready at: $BUNDLE_DIR/bundle/"
}

# Canonical Flutter gates: analyze + test inside the build image. Same
# copy-into-/work exclusion rules as build_in_container (host tooling caches
# never see container-SDK paths). The generated FRB bridge loads
# rust/target/release/libsketchist_ffi.so relative to flutter/, and the real-FFI
# round-trip test needs it, so the HOST cargo build (incremental) is staged
# into the copy at that exact path.
test_in_container() {
  ensure_image
  echo "==> native lib (host cargo, incremental; real-FFI tests load it)"
  (cd rust && cargo build -p sketchist-ffi --release)
  podman run --rm \
    -v "$PWD:/src:ro" \
    -v "$PWD/rust/target/release/libsketchist_ffi.so:/ffi-libsketchist_ffi.so:ro" \
    -v sketchist-pub-cache:/root/.pub-cache \
    -e TAR_OPTIONS=--no-same-owner \
    "$IMG" bash -c 'set -e
      cd /src && tar cf - \
        --exclude=./rust/target --exclude=./flutter/build \
        --exclude=./flutter/.dart_tool --exclude=./.git \
        . | tar xf - -C /work
      mkdir -p /work/rust/target/release
      cp /ffi-libsketchist_ffi.so /work/rust/target/release/libsketchist_ffi.so
      cd /work/flutter
      flutter config --no-enable-android >/dev/null 2>&1 || true
      flutter pub get
      flutter analyze
      flutter test "$@"' -- "$@"
}

run_in_host() {
  local bin="$BUNDLE_DIR/bundle/sketchist"
  [ -x "$bin" ] || { echo "bundle missing at $bin — run build first" >&2; exit 1; }
  echo "==> launching relocatable bundle: $bin"
  exec "$bin" "$@"
}

case "$MODE" in
  build)
    build_in_container
    stage_native_lib
    ;;
  run)
    build_in_container
    stage_native_lib
    run_in_host "$@"
    ;;
  test)
    test_in_container "$@"
    ;;
  shell)
    ensure_image
    podman run --rm -it \
      -v "$PWD:/src:ro" \
      -v sketchist-pub-cache:/root/.pub-cache \
      -e TAR_OPTIONS=--no-same-owner \
      "$IMG" bash
    ;;
  *)
    echo "usage: $0 [build|run|test|shell]" >&2
    exit 2
    ;;
esac