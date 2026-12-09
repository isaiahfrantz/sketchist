/**
 * Shared viewport transform (pan/zoom) — lifted out of CanvasView so the
 * toolbar's view controls (fit width / fit height / zoom ± / percent) and the
 * keyboard shortcuts can command it (user request 2026-12-08). CanvasView
 * reads/mutates this same object every frame; `setViewportSize` is fed from
 * its ResizeObserver so fit-* math knows the drawing area.
 */
import { PAGE_W, PAGE_H } from "./editor";
import type { ViewTransform } from "./compositor";

export const MIN_SCALE = 0.05;
export const MAX_SCALE = 8;

export const view: ViewTransform = { scale: 0.35, ox: 20, oy: 20 };

let vw = 0, vh = 0;
const listeners = new Set<() => void>();

export function setViewportSize(w: number, h: number) { vw = w; vh = h; }
export function viewportSize() { return { w: vw, h: vh }; }
export function subscribeView(fn: () => void): () => void {
  listeners.add(fn);
  return () => { listeners.delete(fn); };
}
export function notifyView() { for (const fn of listeners) fn(); }

const clampScale = (s: number) => Math.max(MIN_SCALE, Math.min(MAX_SCALE, s));

/** Full-width mode: page width spans the view width; the bottom overflows (user request). */
export function fitWidth() {
  if (!vw || !vh) return;
  view.scale = clampScale(vw / PAGE_W);
  view.ox = 0;
  view.oy = 0;
  notifyView();
}
/** Whole page visible: fit vertically, centred horizontally. */
export function fitHeight() {
  if (!vw || !vh) return;
  view.scale = clampScale(vh / PAGE_H);
  view.ox = (vw - PAGE_W * view.scale) / 2;
  view.oy = (vh - PAGE_H * view.scale) / 2;
  notifyView();
}
/** Zoom about the view centre (wheel-style anchoring, no cursor needed). */
export function zoomTo(scale: number) {
  if (!vw || !vh) return;
  const s = clampScale(scale);
  const cx = (vw / 2 - view.ox) / view.scale;
  const cy = (vh / 2 - view.oy) / view.scale;
  view.scale = s;
  view.ox = vw / 2 - cx * s;
  view.oy = vh / 2 - cy * s;
  notifyView();
}
export function zoomBy(factor: number) { zoomTo(view.scale * factor); }
export function setPercent(pct: number) { zoomTo(pct / 100); }
export function percent(): number { return Math.round(view.scale * 100); }

/** Pan so the centre of a page-space rect lands at the viewport centre
 *  (§6.38d — clicking a cell row centres its cell). Keeps the current zoom. */
export function centerOnPageRect(x: number, y: number, w: number, h: number) {
  if (!vw || !vh) return;
  view.ox = vw / 2 - (x + w / 2) * view.scale;
  view.oy = vh / 2 - (y + h / 2) * view.scale;
  notifyView();
}

/** Deterministic test view (e2e specs compute coordinates against it). */
export function viewReset() {
  view.scale = 0.35; view.ox = 20; view.oy = 20;
  notifyView();
}