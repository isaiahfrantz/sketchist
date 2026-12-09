import type { StylusSample } from "./types.js";
import { PRESSURE_SENTINEL } from "./types.js";

/** Structural minimum we read off events — keeps this DOM-free and testable. */
export interface PointerLike {
  clientX: number;
  clientY: number;
  timeStamp: number;
  pressure: number;
  tiltX: number;
  tiltY: number;
  altitudeAngle?: number;
  azimuthAngle?: number;
  twist?: number;
  pointerType: string;
  buttons: number;
  isPrimary: boolean;
  getCoalescedEvents?: () => PointerLike[];
  getPredictedEvents?: () => PointerLike[];
}

export interface StylusCapabilities {
  pointerEvents: boolean;
  coalesced: boolean;
  predicted: boolean;
  altAzTilt: boolean;
  /** feature-probe via window property; false negatives possible — the lab also counts OBSERVED raw events */
  rawUpdate: boolean;
  secureContext: boolean;
}

export function detectStylusCapabilities(w: any): StylusCapabilities {
  const PET = typeof w.PointerEvent === "function" ? w.PointerEvent.prototype : undefined;
  return {
    pointerEvents: typeof w.PointerEvent === "function",
    coalesced: !!PET && "getCoalescedEvents" in PET,
    predicted: !!PET && "getPredictedEvents" in PET,
    altAzTilt: !!PET && "altitudeAngle" in PET,
    rawUpdate: typeof w === "object" && w !== null && "onpointerrawupdate" in w,
    secureContext: !!w?.isSecureContext,
  };
}

/** Expand a dispatched move into raw samples; returns []-safe array. Never draw only the dispatched event. */
export function expandCoalesced(e: PointerLike): PointerLike[] {
  if (typeof e.getCoalescedEvents === "function") {
    const raw = e.getCoalescedEvents();
    if (raw && raw.length > 0) return raw;
  }
  return [e];
}

export function predictedSamples(e: PointerLike): PointerLike[] {
  if (typeof e.getPredictedEvents === "function") {
    const p = e.getPredictedEvents();
    return p ?? [];
  }
  return [];
}

export function toSample(e: PointerLike): StylusSample {
  const t = e.pointerType;
  return {
    x: e.clientX,
    y: e.clientY,
    t: e.timeStamp,
    pressure: e.pressure,
    tiltX: e.tiltX ?? 0,
    tiltY: e.tiltY ?? 0,
    altitudeAngle: e.altitudeAngle,
    azimuthAngle: e.azimuthAngle,
    twist: e.twist,
    pointerType: t === "pen" || t === "mouse" || t === "touch" ? t : "",
    buttons: e.buttons,
    isPrimary: e.isPrimary,
  };
}

/** True when pressure reads exactly the spec's "no sensor" sentinel. */
export function isPressureSentinel(pressure: number): boolean {
  return pressure === PRESSURE_SENTINEL;
}

export interface EnvInfo {
  platform: string;   // e.g. "Win32", "Linux x86_64"
  userAgent: string;
}

/**
 * Live diagnostic hints while the user draws (stylus-lab + triage).
 * Returns remediation strings; empty = nothing suspicious.
 */
export function diagnosePointer(e: PointerLike, env: EnvInfo): string[] {
  const hints: string[] = [];
  const sentinel = isPressureSentinel(e.pressure);
  if (e.pointerType === "mouse" && sentinel) {
    hints.push(
      "Input arrived as MOUSE with pressure stuck at 0.5 (no-sensor sentinel). " +
      "If this was your stylus: enable Windows Ink in the tablet driver " +
      "(Wacom Tablet Properties → Mapping → \u201cUse Windows Ink\u201d; Huion/XP-Pen equivalents), then restart the browser.",
    );
  }
  if (e.pointerType === "pen" && sentinel) {
    hints.push(
      "Pen detected but pressure is the 0.5 sentinel — pressure is not reaching the browser. " +
      "Check the driver; on Linux note your session: X11/XWayland is reliable, native Wayland needs " +
      "the wp_tablet protocol in BOTH compositor and browser (else pressure is dropped).",
    );
  }
  if (e.pointerType === "pen" && (e.tiltX === 0 && e.tiltY === 0) && e.altitudeAngle === undefined) {
    hints.push("Pen tilt reads 0/0 with no altitudeAngle — engine lacks tilt or needs Safari 18.2+ for altitude/azimuth.");
  }
  if (e.pointerType === "touch" && sentinel) {
    // fingers: normal on iOS (fixed 0.5) — not an error, so no hint.
  }
  return hints;
}

/** BUG-15 (round 3): engine probe samples carry RAW client coords; canvas-local
 *  coords subtract the canvas rect. Extracted + unit-tested so the stylus-lab
 *  "380 px sidebar jump" regression can never come back silently. */
export function canvasLocalSample<T extends { x: number; y: number }>(
  s: T, left: number, top: number,
): T {
  return { ...s, x: s.x - left, y: s.y - top };
}
