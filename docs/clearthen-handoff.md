---
clearthen:
  context_limit: 130000
  turn_budget: 3
hop: 1
---

## Goal
Original brief (do not edit):

> I notice that when I open the app to test that it isnt showing the scribbles I made in the book during the prior run. If I make some scribbles and then close the app and reopen, they arent there. however, if I make some
>  scribbles go home and create a new book and make scribbles there and then close it, when I reopen the scribbles in the frist book are there but the ones I made in the new book are not

Scope grew through follow-up user reports into: (1) ink autosave data-loss fix, (2) double-click with pen/stamp leaves a mark — specifically "first double-click in a fresh run is clean, EVERY later one leaves a mark", plus collateral balloon two-stage-selection breakage. Definition of done: all fixes green on `just container-test` (expect 175/175), docs current (DESIGN §11 + HANDOVER), everything committed on branch `fix/ink-autosave-live-reports`, pushed to origin, PR opened (user pre-approved push; merge = owner's deliberate bypass-merge from GitHub web UI per ruleset protect-main).

## Standing instructions (do not edit)
(a) When the extension's handoff steer arrives, obey it immediately.
(b) Once the goal is met, stop and do not run /clearthen again.

## State
Repo: /home/isaiah/dev/sketchist, branch `fix/ink-autosave-live-reports` (off main). Commit `a446da2` (autosave debounce+lifecycle flush, balloon residual-selection activation fix, 3 tests, DESIGN+HANDOVER entries, gate line 142→171) — verified by full `just container-test` 171/171 green earlier. **NOT yet pushed.**

UNCOMMITTED working tree (verified by `git status/diff`):
- `flutter/lib/double_press.dart` — THE fix for user's latest symptom: `consume()` now fully disarms (`_armedPointer/_downPos/_downTime` cleared too). Root cause: consumed 2nd press stayed armed → its noteUp re-registered a candidate → `armedTap` stuck true forever → mark-attribution baseline gate `if (!_dblPress.armedTap …)` never fired again → every D2 after the first per run left its dot. Verified by passing unit + widget tests (see below).
- `flutter/lib/home.dart` (+63/−2 vs a446da2, zero debug strings — verified): (i) `wasDrawMode` captured BEFORE `_activateObjectAt` in the D2 block (activation setState rewrote `_mode` before the draw/fill check → baseline dropped for object-activating doubles); (ii) new `_handleStagedPromotionPress(PointerDownEvent)` (near line 4194, records `_promoTs/_promoPos`) wired as `Listener(onPointerDown:)` wrapping the canvas `return ClipRect(...)` in the LayoutBuilder (~line 5020) — ancestor Listener still sees presses when the staged child text field (hit-test-opaque overlay) starves the inner canvas listener. Traced live: prints 'PROMOTED' firing correctly on pair-2's second press.
- `flutter/test/double_press_test.dart` — +unit test 'up of a CONSUMED press does not re-arm a candidate'. PASSED in ctD run.
- `flutter/test/home_test.dart` — top-level `_TrackedFakeRasterBackend extends FakeRasterBackend` (after main(), depth journal) at file end; tests: 'double-press activating an object removes the first-tap mark' (PASSES), 'consecutive double presses EACH remove their first-tap mark' (PASSES — directly encodes user symptom); NEW top-level helper `timedBodyDrag(tester, from, to)` (sendEvent with explicit timestamps, pointer 987654, t0=5s) inserted at file end; ALREADY replaced the staged-balloon test's final drag with `await timedBodyDrag(tester, at, at + const Offset(50, 30));`.
- `DESIGN.md` — three 2026-12-19 §11 entries appended (autosave batch; armedTap latch; staged-promotion-over-live-editor). DONE.
- HANDOVER.md — NOT yet updated for this second batch (needs re-verification log entry + gate count 171→175 once suite green).

Last full gate (ctD, BEFORE timedBodyDrag edits): analyze clean, **172 pass / 2 fail** — 'live-report regression: staged balloon promotion' and '§6.39 select boxes over inactive objects; double press activates'. Both fail ONLY because widget-test event `timeStamp` is ALWAYS 0 (proven by tracing) so any press after a candidate chains as a phantom double (§6.39 window can never expire a t=0 candidate). Promotion itself now works (trace 'DBG-W PROMOTED'). Remediation in progress: replace final drags with explicit-timestamp `timedBodyDrag`. Second replacement still pending.

## Next steps
1. In `flutter/test/home_test.dart` line ~4718 (§6.39 'select boxes over inactive objects' test) replace exactly:
```
    gesture = await tester.startGesture(at, kind: PointerDeviceKind.mouse);
    await gesture.moveTo(at + const Offset(60, 40));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
```
with `await timedBodyDrag(tester, at, at + const Offset(60, 40));`.
2. Run full gate: `nohup just container-test > /tmp/ctF.log 2>&1 &` (≈3 min; poll `tail -c 400 /tmp/ctF.log`). Expect analyze clean + 175/175. Faster iteration: `sh scripts/build-linux-container.sh test --name "staged balloon|select boxes over inactive"`.
3. If still failing: add TEMPORARY debugPrints ONLY at (a) `_handleStagedPromotionPress` entry/promote, (b) letter-mode drag branch `_dragBalloonId` set, (c) `_moveBalloonDrag`/`_persistBalloon`; rerun filtered; REMOVE all prints before commit (`grep -rn DBG flutter/lib flutter/test` must be empty). If `sendEvent` never reaches handlers, fallback: drive promotion assertions via DoublePressTracker-level control or accept mode/selection-state assertions instead of drag-persist for those two tests (document honestly).
4. HANDOVER.md: append dated re-verification log entry at END of file (second 2026-12-19 line: consume-latch + ancestor-listener promotion, gates 'container analyze 0, flutter test 175/175'); update gates line `flutter test 171/171` → actual final count.
5. `grep -rn "DBG" flutter/lib flutter/test` == empty; `git add -A`; commit message e.g. "fix(§6.39): D2 mark-cleanup armedTap latch + staged promotion over live text editor (+timed test gestures)".
6. `git push -u origin fix/ink-autosave-live-reports` (push approved by user) then `gh pr create --fill`. Tell user: merge = their bypass-merge from web UI; rebuild app afterwards to confirm double-click behavior fixed.

## Gotchas
- NEVER run `dart format` on home.dart (or repo files) — reformatted 2k+ lines once and had to restore. Edit surgically; Dart ignores indentation.
- Widget-test pointer events carry `timeStamp=0` always; `tester.pump(Duration)` does NOT advance them. Any §6.39 window math in widget tests needs explicit-timestamp `tester.sendEvent(PointerDownEvent(timestamp:...))`. Production timing is fine — do NOT "fix" product code for this artifact.
- Staged-balloon flow: after first D2 stages the child text, a plain single click between pairs selects the child text → its interactive box becomes hit-test-opaque; NEITHER the canvas Listener nor mode-based branches see subsequent presses at that point — only the ANCESTOR Listener wrapper does (that's the shipped fix; don't move it back inside the inner listener).
- `_dblBalloonStagedId` cleared only in activation paths + promote — toolbar tool switches and zero-travel deselects preserve staging (by design, §6.39).
- Initial editor tool is Select and NEVER draws (by design): any widget test that must draw arms a tool first (tap `byTooltip('Pencil')` with the pumpFakedEditor toolLoader pattern).
- Canonical gate = podman container (`just container-test`); host Flutter drifts, don't gate on it. Filtered runs: `scripts/build-linux-container.sh test --name "<regex>"` (runs analyze first).
- FakeRasterBackend lives in `flutter/test/raster_test.dart` (imported by home_test); DirtyTile/HistoryDto come from bridge/stroke.dart. `_TrackedFakeRasterBackend` + `timedBodyDrag` are top-level AFTER main()'s closing brace in home_test.dart.
- Earlier backups /tmp/home-*.rb exist but the current working tree is authoritative (last restore = /tmp/home-wrap.rb, clean).
- Turn-limit nudges the user kept seeing come from `~/.pi/agent/extensions/turn-limit.ts` (NUDGE_TURN=10, HARD_LIMIT=12) — NOT AGENTS.md; user informed; not in scope to remove.
- Repo rules: docs+tests ship in same commit; no direct pushes to main; CI checks 'Rust' + 'Flutter' must go green on the PR; owner self-approves via web-UI bypass merge.
