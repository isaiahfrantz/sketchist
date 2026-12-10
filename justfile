# GutterPen migration toolchain entry points (ARCHITECTURE_PLAN.md §2).
# Linux dev host: bootstrap once with `just bootstrap`.

bootstrap:
	sh scripts/bootstrap.sh

test:
	cd rust && cargo test --workspace

lint:
	cd rust && cargo clippy --workspace --all-targets -- -D warnings

flutter-analyze:
	cd flutter && flutter analyze

flutter-test: ffi-lib
	cd flutter && flutter test

codegen:
	dart pub global run flutter_rust_bridge_codegen generate
	# CORR-NEW-04.2: frb derives the io dir from rust_root (the crate dir),
	# but this cargo workspace outputs to rust/target — fix the path.
	sed -i "s|../rust/gpen-ffi/target/release/|../rust/target/release/|g" flutter/lib/bridge/frb_generated.dart

# Fixture round-trip TS<->Rust while the legacy app is alive (M1..M6).
parity:
	@echo "parity harness lands with M2 fixtures (fixtures/ round-trip)"

default: test lint
# BUG-FFI-01: build the host native lib for desktop dev runs
ffi-lib:
	cd rust && cargo build -p gpen-ffi --release

# Quick Linux loop: incremental native lib + flutter run (hot reload).
dev:
	sh scripts/run-linux.sh run

dev-test:
	sh scripts/run-linux.sh test

# ONE-TIME Linux desktop toolchain (clang + GTK3 dev libs).
dev-setup:
	sh scripts/run-linux.sh setup

# Linux bundle compiled inside podman (host apt mirror trails the system;
# see Containerfile). `container-run` builds then launches on host X.
container-build:
	sh scripts/build-linux-container.sh build

container-run:
	sh scripts/build-linux-container.sh run
