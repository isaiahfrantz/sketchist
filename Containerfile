# Sketchist Linux build environment (podman/docker compatible).
#
# Why this exists: the host apt mirror trails the installed system (exact-
# version libx11-6 deps make libgtk-3-dev uninstallable), so clang + GTK dev
# libs can't install on the host. This image gets a fresh index and compiles
# the Flutter Linux runner; the HOST only needs GTK *runtime* libs (present on
# any GNOME desktop) plus rust/target/release/libsketchist_ffi.so, which cargo
# builds natively and incrementally and stages into build/linux/bundle/lib/.
FROM ubuntu:24.04
ENV DEBIAN_FRONTEND=noninteractive
# rootless podman: extracted archives must not try to chown
ENV TAR_OPTIONS=--no-same-owner
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      clang cmake ninja-build pkg-config \
      libgtk-3-dev \
      curl git unzip xz-utils ca-certificates \
      fontconfig \
 && rm -rf /var/lib/apt/lists/*
# Flutter stable, shallow clone; analytics off
RUN git clone --depth 1 -b stable https://github.com/flutter/flutter.git /opt/flutter
ENV PATH=/opt/flutter/bin:/root/.cargo/bin:$PATH
RUN flutter --disable-analytics && flutter config --no-analytics
# Rust stable (minimal profile) — handy for in-container experiments
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
      | sh -s -- -y --profile minimal --default-toolchain stable
WORKDIR /work
CMD ["bash"]