# Device test matrix

Fill per release. Stylus-lab (`apps/stylus-lab`) is the probe tool;
probe exports live in `docs/testing/probes/`, headed smoke evidence in
`docs/testing/screenshots/`.

- Probe every Chromium browser: `node scripts/probe-browsers.mjs`
- Vivaldi quirk (this build hangs under playwright's pipe-launch and native
  `--headless`; headed + CDP port works): `scripts/probe-vivaldi-cdp.mjs`
- Headed smoke + screenshot: `node scripts/smoke-headed.mjs [browserExe]`
- Full E2E against any browser: `GPEN_E2E_BROWSER=/path/to/browser pnpm test:e2e`
- Clean-room build/test (no host toolchain): `podman build -t gutterpen-build . && podman run --rm gutterpen-build pnpm test`
- Tablet/phone testing over wifi: `pnpm dev:lan` or `pnpm preview:lan`
  (`scripts/serve-lan.sh`) serves the web app on `0.0.0.0` and prints the LAN
  URL; on a plain-http origin persistence falls back to IndexedDB
  (`e2e/idb-fallback.mjs` locks this in) — see dev-quickstart §"Testing on
  tablets / other devices over LAN".

## Stylus hardware inventory

Fill in what we actually test against (DESIGN.md §10.6): device, brand/model, driver version,
form factor (pen tablet / pen display / pen PC), display server (Linux: X11 vs Wayland).

| Device | Brand/model | Driver | Form factor | OS / session |
|---|---|---|---|---|
| dev machine (this box) | (pen TBD) | — | — | Ubuntu 26.10 / **Wayland** (XWayland :0) |
| (user pen devices) | TBD | TBD | TBD | TBD |

## Results

| Device / OS | Browser or shell | Pressure | Tilt (alt/az) | Coalesced | Hover | Palm reject OK | Latency feel | Notes |
|---|---|---|---|---|---|---|---|---|
| Ubuntu 26.10 / Wayland | Edge 158.0.4370.61 | API ✓ (real pen: pending) | API ✓ | API ✓ | pending | n/a (no pen yet) | pending | **Full E2E suite 113/113 ✓** (2026-12-07); headed smoke ✓ (`screenshots/linux-headed-2026-12-07.png`); probe `probes/linux-edge-2026-12-07.json` |
| Ubuntu 26.10 / Wayland | Brave 157.1.99.57 | API ✓ (real pen: pending) | API ✓ | API ✓ | pending | n/a | pending | **Full E2E suite 113/113 ✓**; probe `probes/linux-brave-2026-12-07.json` |
| Ubuntu 26.10 / Wayland | Vivaldi 8.3.4191.52 (Chromium 156 core) | API ✓ | API ✓ | API ✓ | pending | n/a | pending | Probe ✓ via headed CDP (`probes/linux-vivaldi-2026-12-07.json`); **full E2E blocked**: this build hangs under playwright pipe-launch AND native `--headless` — harness quirk, app page loads fine headed; manual smoke recommended |
| Ubuntu 26.10 / Wayland | Firefox 161.0.1 (snap) | expected ✓ | expected ✓ | expected ✓ | pending | n/a | pending | **Automation blocked**: snap confinement — playwright cannot launch the snap build (both wrapper and inner binary); run manually when convenient (FF ≥148 → rawUpdate per spec table) |
| desktop Chrome | | | | | n/a | | | not installed on this box |
| desktop Safari (rented Mac, later) | | | | | n/a | | | |
| iPad (model, iPadOS) | Safari | | | | | | | pending TestFlight build (M6); web build testable **now** via `pnpm dev:lan` over wifi (IndexedDB fallback on plain http) |
| iPad (model, iPadOS) | WKWebView (TestFlight) | | | | | | | pending (M6) |
| Android tablet (model) | Chrome | | | | | | | pending (M6); web build testable **now** via `pnpm dev:lan` over wifi (IndexedDB fallback on plain http) |

Capability source: `detectStylusCapabilities` (API presence — `coalesced/predicted/altAzTilt/rawUpdate/secureContext` all true on every probed browser, localhost = secure context). Real-pen columns (pressure feel, hover, palm rejection, latency) need the hardware inventory filled — run stylus-lab on the pen device and export the JSON.
