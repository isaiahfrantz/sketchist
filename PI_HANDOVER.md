# Handover for pi — continue from here

**Read first:** `AGENTS.md` (standing rules), `HANDOVER.md` (state of play, gates, Remaining), `DESIGN.md` §11 (decision log). This file is the cold-start briefing for the session that continues after 2026-12-12.

## Your first action

Run the canonical gate and confirm it is green:

```bash
cd ~/dev/sketchist && just container-test    # ~3-4 min; expect: analyze 0 issues + "All tests passed!" (127)
```

The full container suite has **not** been re-run since the last four test-assertion fixes (only the single `ctrl+delete removes` test was re-run on the host — green). Everything previously red has been addressed; if anything is still red it will be inside the four touched tests (listed below). If green, continue with the backlog (next section) — do not re-litigate the finished work.

## Where the tree stands (2026-12-12, end of session)

- Branch `wordbubble`. `origin/main` is far behind; `origin/wordbubble` is at `98e516f`.
- **Unpushed commits:** `ed0a7c2` (SFTP endpoint type), `b2f88fa` (sidebar click → tool switch), `174d6cd` (balloons carry their lettering) + the pending WIP commit you are reading this in (test-assertion updates + this handover).
- The working tree at handover time contains: `flutter/lib/home.dart` (Dart `num`→`double` type fixes in `_containChildText`) and `flutter/test/home_test.dart` (four assertion updates) — commit them as part of your first commit or keep them separate, your call; they are gate-relevant.
- **Push discipline:** pushing is outward-facing — confirm with the user before `git push` (AGENTS rule 6). The user has approved pushes twice already and CI was green both times (last green run: `98e516f`, run 49019947157… actually the most recent verified-green push was the `7e3c11a..98e516f` range).

## The feature you are continuing: "balloons always carry their lettering" (contract — don't break it)

Implemented in `174d6cd` + the pending WIP fixes, all in `flutter/lib/home.dart`:

1. **Auto child text field:** `_balloonAt` creates the balloon **and** a child `TextFieldSpec` (`parent: b.id`, `borderWidth: 0` — borderless by design, centred inside at 62%×50% of the balloon). Both persist via `lettering.addObject` — **every balloon creation now adds exactly 2 lettering objects**.
2. **Containment:** the child rides balloon drags (existing `_moveBalloonDrag` delta logic) and `_containChildText(balloonId)` clamps it fully inside the balloon (4px margin, shrinks oversized fields) at gesture end (pointer-up handler calls it before persisting).
3. **Delete cascade:** `_deleteTopObject('balloon', id)` deletes the child lettering in the same step; the delete-op undo snapshot (`_pushDeleteUndo`) captures every object, so **one undo restores balloon + child, one redo re-deletes both**.
4. **Hover:** `_updateTopHover` (hooked into the mouse branch of `onPointerMove`, guarded against active drags/pan) sets `_hoveredTopId` in letter/text/select modes; the painter path `hoveredId: _sidebarHoveredTopId ?? _hoveredTopId` draws the blue highlight ring — independent of the object's own border, so the borderless child still highlights.
5. **Sidebar click → tool switch** (`b2f88fa`): clicking a sidebar cell/balloon/text item selects it exclusively and switches `_mode` — cell → `cellEdit`, balloon → `letter`, text → `text`.

### Test-maintenance pattern (you will hit this again)

Any test asserting counts around **balloon creation/deletion** must account for the child: `lettering.added`/`deleted`/`objCount()` in balloon flows are **+1 per balloon**. Already updated (verify, don't redo): `top objects list in the sidebar…` (hasLength 2 + `.first`), `speech-bubble toolbar…` (hasLength 2 after placement, **4** after the thought balloon), `select tool grabs objects…` (hasLength 2), `ctrl+delete removes selected balloon…` (objCount 2 after placement, 0 after delete, 2 after undo, 0 after redo).

## Backlog (HANDOVER.md *Remaining* — the authoritative list)

- **#5 parity remainder:** `.gpen` book archive, `.gtoolkit` packs, repeat-cell builder UI (`buildRepeat` FFI exists, no UI), lettering preset UI (backend exists, no entry point; note: `TextFieldSpec` lacks allCaps/outline fields — extending the model + an outline-rendering approach is part of that batch), vector undo beyond deletions, per-cell zoomed canvas mode, page presets (1600×2200 hardcoded in Rust `EXPORT_PAGE_W/H` + Dart), RTL UI, image import (needs a picker-plugin OK from the user), rulers/guides/layers/gradients, full-library backup zip (the zip writer exists: `sketchist-export/src/zip.rs`).
- **#6 test gaps:** golden-image stroke tests (DESIGN §7 promise; none exist in the Rust stack), integration/E2E for the 16 user flows (no `integration_test/`).
- **#1 perf (user-deferred):** the 8ms release frame benchmark measures ~11ms on the dev box (6.38ms at the round-3 audit under the old release profile). Don't touch unless asked.
- **New-crate rule:** the project honors a confirmed-libraries-only rule (precedent: `flutter_launcher_icons` rejected). `russh`/`russh-sftp`/`tokio` were added with explicit user approval for SFTP. Anything else (image picker, ssh alternatives) — ask the user first.

## Environment gotchas (each one cost real time this session)

- **The container is the canonical Flutter gate.** Host snap Flutter (3.50.3) drifts; `just container-test` (podman) is the only trusted `flutter analyze`/`flutter test`. It takes 3–4 minutes.
- **Pipe exit codes lie:** `just container-test | tail` reports `tail`'s exit code. Use `just container-test > /tmp/x.log 2>&1; echo EXIT=$?` or read the task output's `EXIT=` line.
- **rustc 1.100 `TextAlign` quirk:** the bare name `TextAlign` in qualified pattern/expression positions fails to resolve under *same-crate* imports ("expected a pattern, found an expression"). `sketchist-core/src/lettering/render.rs` aliases it (`use super::types::TextAlign as Align`) — keep that. Cross-crate imports (sketchist-ffi) are unaffected.
- **Dart `clamp` typing:** `double.clamp(double, double)` returns `num` in this SDK — assigning to a `double` needs an explicit `.toDouble()` (int-literal bounds like `.clamp(0, 24)` happen to work, which is why old code looks inconsistent). This bit `_containChildText` twice.
- **FRB codegen:** `just codegen` runs the cargo-installed `flutter_rust_bridge_codegen` (2.13.0 = the frb pin). The `dart pub global run` path in older docs is broken on this host. After any Rust FFI signature change: codegen → container-test.
- **SFTP is unverified against a live server** — no SSH server exists in the gate loop. The user's NAS is the first real test; `ensure_dir` fails fast so StorageDialog's Test connection is a genuine credentials+write probe. Host keys are accepted unverified (TOFU pinning is a documented follow-up).

## Gates as of handover

- `cargo test --workspace`: **252 ok** (core 122 / ffi 72+1 ign / export 16 / format 4 / storage 38) — verified.
- `cargo clippy --workspace --all-targets -- -D warnings`: clean — verified.
- `just container-test`: analyze 0 + 127/127 — verified at `98e516f`; **pending re-run after the four test-assertion fixes** (your first action above). The host single-test run of `ctrl+delete removes` is green post-fix.

Work the backlog top-down, one milestone per commit, docs in the same commit (AGENTS rule 1), and re-run the gates before repeating any claim (rule: falsifiable claims only). Good luck.