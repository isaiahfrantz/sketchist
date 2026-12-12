# Device test matrix

Fill per release. **Current era (Flutter + Rust):** device testing is manual
real-device runs — the browser-era probe tooling (stylus-lab, `probe-browsers.mjs`,
`serve-lan.sh`, the browser E2E suite) was retired with the TS app (`f005dbe`);
probe exports in `docs/testing/probes/` and smoke evidence in
`docs/testing/screenshots/` below are historical. There is no Flutter
`integration_test/` suite yet (HANDOVER Remaining #3/#6) — until one exists, fill
this matrix by running the app on the device under test (`just container-build` →
`build/linux/bundle/`, or `flutter run -d <device>` on Android), drawing with
pen/finger/mouse, and recording pressure / tilt / palm rejection / latency feel.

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
| iPad (model, iPadOS) | Sketchist iOS (TestFlight) | | | | | | | pending TestFlight build (M6); native build only — the web build is retired |
| iPad (model, iPadOS) | Safari (reference only) | | | | | | | historical (TS era) |
| Android tablet (model) | Sketchist Android | | | | | | | pending (M6); `flutter build apk` from the Linux dev box |

Capability source (historical, TS era): `detectStylusCapabilities` (API presence — `coalesced/predicted/altAzTilt/rawUpdate/secureContext` all true on every probed browser, localhost = secure context). Real-pen columns (pressure feel, hover, palm rejection, latency) need the hardware inventory filled — run the Flutter app on the pen device and record what you observe. In the Flutter app, stylus input arrives as `PointerDeviceKind.stylus` samples (pressure/tilt natively; no coalesced/predicted event API — the Rust stabilizer does the smoothing).
