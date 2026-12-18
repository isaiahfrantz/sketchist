# Sketchist (formerly GutterPen) — project memory & conventions

**Read DESIGN.md first.** It is the single source of truth for product scope, architecture, and roadmap. Note: the product migrated from a TypeScript web app to **Flutter + Rust** (2026-12-08→12); the TS app is retired (deleted at `f005dbe`, preserved in git history) — see DESIGN §2 and the §11 decision log.

## Standing rules (every session, every change)
1. **Keep docs current with the code.** Any change to behavior, architecture, format, or scope MUST update, in the same commit: `DESIGN.md` (plan/spec/decision log), `HANDOVER.md` (state of play: done/remaining, bump *Last updated*, re-verify gates before repeating a claim), affected docs/tutorials, and affected tests. Outdated docs are a bug.
2. **Tests ship with features.** Unit tests for engine/format logic (Rust); widget + real-FFI round-trip tests for the app (Flutter); golden-image tests for brush rendering; E2E for user flows. Run the full test suite before declaring work done and report real output.
3. **Log real decisions.** Non-obvious technical choices (framework, format, rendering, deps) get a dated entry in DESIGN.md §11 Decision log.
4. **No scope creep past §6 "non-goals"** without updating DESIGN.md first.
5. **Flutter desktop (Linux) is the dev/test target; the podman container is the canonical Dart path** (`just container-test`) because host SDK versions drift. Do not add platform-specific behavior without a fallback that works on desktop; mobile (Android/iOS) is a first-class Flutter target — verify with capability probes and real-device runs, not assumptions.
6. **Commit after every phase/milestone** (and any chunk of work that leaves the gates green) so git history tracks progress. A remote exists (`origin` = `github.com/isaiahfrantz/sketchist`, public since 2026-12-17); pushing is outward-facing — confirm with the user first. `main` is protected by **ruleset `protect-main`** (recreated 2026-12-18 after classic-protection dead-ends): PR required, 1 approving review, green required checks (`Rust (clippy, test, release FFI)`, `Flutter (analyze, test)`), strict sync, resolved threads, all merge methods allowed, no force-push/deletion. Repository-admin has `always` bypass — GitHub forbids approving your own PR, so the owner's sign-off = deliberate bypass-merge **from the web UI** (`gh pr merge --admin` does NOT honor ruleset bypass; and if a merge is ever still refused, flip enforcement to Evaluate temporarily — never delete the ruleset). Collaborators face every rule with no bypass — land work via PRs from topic branches, never direct pushes to `main`. CI (`.github/workflows/ci.yml`) runs Rust clippy+test and Flutter analyze+test on push.

## Repo layout
- `DESIGN.md` — living plan (scope, architecture, roadmap, decision log)
- `HANDOVER.md` — state of play (done/remaining, gates, re-verification log)
- `docs/tutorials/` — user + dev tutorials (create as features land; update with them)
- `docs/testing/device-matrix.md` — real-device results checklist
- `rust/` — Cargo workspace: `sketchist-core` (engine), `sketchist-format` (PNG/tile codecs), `sketchist-export` (PNG/SVG/PDF), `sketchist-storage` (local FS + providers + `.books/` sync), `sketchist-ffi` (flutter_rust_bridge surface)
- `flutter/` — the app (Linux/macOS/Windows/Android/iOS); generated bridge bindings in `flutter/lib/bridge/` (regenerate with `just codegen` after Rust FFI changes)
- `justfile`, `scripts/`, `Containerfile` — toolchain entry points; the podman build image is the canonical Flutter gate/build path

## Environment notes
- Dev box for this project is the **local desktop** (`/home/isaiah/dev/sketchist`), not the sshfs-mounted `~/dev/ai` box.
- Commands (all via `just`): `just test` (cargo workspace) · `just lint` (clippy `-D warnings`) · `just container-test` (canonical Flutter analyze+test) · `just container-build` / `container-run` (relocatable Linux release bundle) · `just dev` (Linux debug run, hot reload) · `just ffi-lib` (release `.so` for host runs) · `just codegen` (FRB bindings) · `just bootstrap` / `dev-setup` (one-time toolchain).
- Toolchain: cargo 1.100+ · podman 5.x · Flutter via the container (host snap Flutter 3.50.x drifts — don't gate on it) · Node/pnpm no longer needed (TS app retired 2026-12-11).
- No local Mac. iPad builds/tests happen later via rented Mac (CI macOS runners or Mac rental) + TestFlight — see DESIGN.md §8.