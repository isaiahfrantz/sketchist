# Sketchist (formerly GutterPen) — project memory & conventions

**Read DESIGN.md first.** It is the single source of truth for product scope, architecture, and roadmap.

## Standing rules (every session, every change)
1. **Keep docs current with the code.** Any change to behavior, architecture, format, or scope MUST update, in the same commit: `DESIGN.md` (plan/spec/decision log), `HANDOVER.md` (state of play: done/remaining, bump *Last updated*, re-verify gates before repeating a claim), affected docs/tutorials, and affected tests. Outdated docs are a bug.
2. **Tests ship with features.** Unit tests for engine/format logic; golden-image tests for brush rendering; E2E for user flows. Run the full test suite before declaring work done and report real output.
3. **Log real decisions.** Non-obvious technical choices (framework, format, rendering, deps) get a dated entry in DESIGN.md §11 Decision log.
4. **No scope creep past §6 "non-goals"** without updating DESIGN.md first.
5. Browser is the dev/test target; do not add native-shell-specific behavior without a capability-probed fallback that works in the browser.
6. **Commit after every phase/milestone** (and any chunk of work that leaves the gates green) so git history tracks progress. Local-only for now — remote will be set up later; don't wait on it.

## Repo layout
- `DESIGN.md` — living plan (scope, architecture, roadmap, decision log)
- `docs/tutorials/` — user + dev tutorials (create as features land; update with them)
- `docs/testing/device-matrix.md` — real-device results checklist
- `apps/` `packages/` — pnpm workspace (see DESIGN.md §2.2)

## Environment notes
- Dev box for this project is the **local desktop** (`/home/isaiah/dev/gutterpen`), not the sshfs-mounted `~/dev/ai` box.
- Commands: `pnpm install` · `pnpm test` (vitest) · `pnpm build` (typecheck + vite) · `pnpm dev` (stylus-lab). Node ≥ 22, pnpm 12.
- No local Mac. iPad builds/tests happen later via rented Mac (GitHub Actions macOS runners or Mac rental) + TestFlight — see DESIGN.md §8.
