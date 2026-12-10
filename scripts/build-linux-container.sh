#!/usr/bin/env bash
# Build the Linux bundle inside a podman container; run it on the host.
#
#   scripts/build-linux-container.sh         # release bundle -> build/linux/
#   scripts/build-linux-container.sh run     # build + launch on the host X
#   scripts/build-linux-container.sh shell   # interactive build environment
#
# The repo is copied into the container MINUS rust/target, flutter/build,
# flutter/.dart_tool and .git, so host tooling caches never see container-SDK
# paths (a package_config.json pointing into /root/.pub-cache would break
# host-side `flutter test`). The bundle is copied back to build/linux/ and the
# binary runs on the host with cwd=flutter/ so the generated bridge's
# '../rust/target/release/' io dir resolves to the host-built native lib.
set -eu
cd "$(dirname "$0")/.."
IMG="${GUTTERPEN_BUILD_IMG:-gutterpen-flutter-build:latest}"
BUNDLE_DIR="$PWD/build/linux"
MODE="${1:-build}"
shift || true

ensure_image() {
  if ! podman image exists "$IMG"; then
    echo "==> building image $IMG (first time: several minutes)"
    podman build -t "$IMG" -f Containerfile .
  fi
}

build_in_container() {
  ensure_image
  mkdir -p "$BUNDLE_DIR"
  podman run --rm \
    -v "$PWD:/src:ro" \
    -v "$BUNDLE_DIR:/out" \
    -v gutterpen-pub-cache:/root/.pub-cache \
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

run_in_host() {
  echo "==> native lib (host cargo, incremental)"
  (cd rust && cargo build -p gpen-ffi --release)
  local bin="$BUNDLE_DIR/bundle/gutterpen"
  [ -x "$bin" ] || { echo "bundle missing at $bin — run build first" >&2; exit 1; }
  echo "==> launching (cwd=flutter so the bridge io dir resolves)"
  (cd flutter && exec "$bin" "$@")
}

case "$MODE" in
  build)
    build_in_container
    ;;
  run)
    build_in_container
    run_in_host "$@"
    ;;
  shell)
    ensure_image
    podman run --rm -it \
      -v "$PWD:/src:ro" \
      -v gutterpen-pub-cache:/root/.pub-cache \
      -e TAR_OPTIONS=--no-same-owner \
      "$IMG" bash
    ;;
  *)
    echo "usage: $0 [build|run|shell]" >&2
    exit 2
    ;;
esac