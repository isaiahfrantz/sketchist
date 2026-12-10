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

flutter-test:
	cd flutter && flutter test

codegen:
	dart pub global run flutter_rust_bridge_codegen generate

# Fixture round-trip TS<->Rust while the legacy app is alive (M1..M6).
parity:
	@echo "parity harness lands with M2 fixtures (fixtures/ round-trip)"

default: test lint
# BUG-FFI-01: build the host native lib for desktop dev runs
ffi-lib:
    cargo build -p gpen-ffi --release
