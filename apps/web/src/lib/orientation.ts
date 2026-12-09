/**
 * Whole-app 90° rotation — the browser-side "screen rotation lock"
 * (user request 2026-12-08, DESIGN §6.27). The layout is landscape-native.
 * On coarse-pointer devices (tablets/phones) the app follows the physical
 * orientation: portrait ⇒ the landscape layout is rotated 90° so it fills the
 * screen and reads upright once the device is turned to landscape. Desktop
 * stays at 0 and the ⟳ button toggles an explicit override; a physical
 * orientation change drops the override and follows the device again.
 */
export type Rotation = 0 | 90;

let manual: Rotation | null = null;
const listeners = new Set<(r: Rotation) => void>();

function coarsePointer(): boolean {
  return typeof window !== "undefined" && !!window.matchMedia?.("(pointer: coarse)").matches;
}

/**
 * Portrait signal. On a tablet in normal (fullscreen) use the window aspect
 * (matchMedia) tracks the physical device; screen.orientation adds the
 * hardware truth for odd cases (split view). Headless browsers report
 * landscape-primary regardless of the emulated viewport, so the window aspect
 * is consulted too — filling the *window* is what the rotated layout needs.
 */
function portraitNow(): boolean {
  const so = typeof screen !== "undefined" ? screen.orientation?.type : undefined;
  if (so?.startsWith("portrait")) return true;
  return !!window.matchMedia?.("(orientation: portrait)").matches;
}

/** What the UI should use right now: manual override, else device-follow (coarse pointers only). */
export function effectiveRotation(): Rotation {
  if (manual !== null) return manual;
  return coarsePointer() && portraitNow() ? 90 : 0;
}

/** BUG-01: canvas-local CSS coords for a client point. Under the 90°
 *  `#root.rotated` transform getBoundingClientRect() returns the axis-aligned
 *  viewport box while the canvas's local +X points down (+clientY) and +Y
 *  points left (−clientX), origin at the rect's top-right corner. Every
 *  canvas that lives inside #root (main view AND modals) must route through
 *  here — raw `clientX - rect.left` draws 90° sideways on portrait tablets. */
export function canvasLocalPoint(
  canvas: HTMLCanvasElement, clientX: number, clientY: number,
): { x: number; y: number } {
  const rect = canvas.getBoundingClientRect();
  return effectiveRotation() === 90
    ? { x: clientY - rect.top, y: rect.right - clientX }
    : { x: clientX - rect.left, y: clientY - rect.top };
}

function apply() {
  const r = effectiveRotation();
  document.getElementById("root")?.classList.toggle("rotated", r === 90);
  document.documentElement.dataset.appRotation = String(r);
  // portrait-ish layout (wrapped bars + overlay side panel): rotated app OR a
  // portrait-shaped window on desktop.
  document.documentElement.classList.toggle(
    "app-portrait", r === 90 || window.innerHeight > window.innerWidth);
  for (const fn of listeners) fn(r);
}

/** ⟳ button: toggle between upright and 90°-rotated (explicit override). */
export function toggleRotation() {
  manual = effectiveRotation() === 0 ? 90 : 0;
  apply();
}

/** Subscribe to rotation changes (button state); returns the unsubscribe fn. */
export function subscribeRotation(fn: (r: Rotation) => void): () => void {
  listeners.add(fn);
  return () => { listeners.delete(fn); };
}

/** Call once at boot: apply the initial rotation; follow physical orientation changes. */
export function initRotation(): void {
  apply();
  // A device turn (tablet) drops the manual override and follows again; on
  // desktop (fine pointer) the ⟳ button stays authoritative across resizes.
  const onDeviceTurn = () => { if (coarsePointer()) manual = null; apply(); };
  const so = typeof screen !== "undefined" ? screen.orientation : undefined;
  so?.addEventListener?.("change", onDeviceTurn);
  window.matchMedia?.("(orientation: portrait)")?.addEventListener?.("change", onDeviceTurn);
  // Touch capability / split-view resizes can change what "coarse + portrait" means.
  window.addEventListener("resize", apply);
}