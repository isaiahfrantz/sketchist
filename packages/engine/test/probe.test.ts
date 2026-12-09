import { describe, expect, it } from "vitest";
import { canvasLocalSample } from "@gutterpen/engine";
import {
  detectStylusCapabilities, expandCoalesced, predictedSamples,
  toSample, isPressureSentinel, diagnosePointer,
  hasBarrelButton, hasEraserEnd,
  type PointerLike,
} from "@gutterpen/engine";

function ev(over: Partial<PointerLike> = {}): PointerLike {
  return {
    clientX: 10, clientY: 20, timeStamp: 1000, pressure: 0.42,
    tiltX: 5, tiltY: -5, pointerType: "pen", buttons: 1, isPrimary: true, ...over,
  };
}

describe("capability detection", () => {
  it("all present", () => {
    class PE { getCoalescedEvents() { return []; } getPredictedEvents() { return []; } get altitudeAngle() { return 1; } }
    const caps = detectStylusCapabilities({ PointerEvent: PE, onpointerrawupdate: null, isSecureContext: true });
    expect(caps).toEqual({ pointerEvents: true, coalesced: true, predicted: true, altAzTilt: true, rawUpdate: true, secureContext: true });
  });
  it("bare window", () => {
    const caps = detectStylusCapabilities({});
    expect(caps.pointerEvents).toBe(false);
    expect(caps.coalesced).toBe(false);
    expect(caps.rawUpdate).toBe(false);
  });
  it("old Safari-ish: PE without coalesced/alt-az/raw", () => {
    class PE {}
    const caps = detectStylusCapabilities({ PointerEvent: PE });
    expect(caps).toMatchObject({ pointerEvents: true, coalesced: false, predicted: false, altAzTilt: false, rawUpdate: false });
  });
});

describe("sample expansion", () => {
  it("uses raw samples when available", () => {
    const raws = [ev({ clientX: 1 }), ev({ clientX: 2 }), ev({ clientX: 3 })];
    const e = ev({ getCoalescedEvents: () => raws });
    expect(expandCoalesced(e).map((s) => s.clientX)).toEqual([1, 2, 3]);
  });
  it("falls back to the dispatched event", () => {
    expect(expandCoalesced(ev())).toHaveLength(1);
  });
  it("tolerates empty coalesced array", () => {
    const e = ev({ getCoalescedEvents: () => [] });
    expect(expandCoalesced(e)).toEqual([e]);
  });
  it("predicted missing => []", () => {
    expect(predictedSamples(ev())).toEqual([]);
  });
});

describe("toSample", () => {
  it("passes through stylus fields", () => {
    const s = toSample(ev({ pressure: 0.7, altitudeAngle: 1.2, azimuthAngle: 0.3, twist: 45 }));
    expect(s).toMatchObject({ x: 10, y: 20, t: 1000, pressure: 0.7, pointerType: "pen", altitudeAngle: 1.2, azimuthAngle: 0.3, twist: 45 });
  });
  it("maps unknown pointerType to empty string", () => {
    expect(toSample(ev({ pointerType: "eraser" } as Partial<PointerLike>)).pointerType).toBe("");
  });
});

describe("diagnostics", () => {
  const win: any = { platform: "Win32", userAgent: "ua" };
  const lin: any = { platform: "Linux x86_64", userAgent: "ua" };

  it("flags pen-as-mouse (Windows Ink) combo", () => {
    const hints = diagnosePointer(ev({ pointerType: "mouse", pressure: 0.5 }), win);
    expect(hints.some((h) => /Windows Ink/.test(h))).toBe(true);
  });
  it("flags pen with sentinel pressure", () => {
    const hints = diagnosePointer(ev({ pointerType: "pen", pressure: 0.5, altitudeAngle: 1 }), lin);
    expect(hints.some((h) => /wp_tablet|driver/.test(h))).toBe(true);
  });
  it("healthy pen stroke => no hints", () => {
    expect(diagnosePointer(ev({ pressure: 0.3, altitudeAngle: 1.1 }), win)).toEqual([]);
  });
  it("finger sentinel => no hint (normal on iOS)", () => {
    expect(diagnosePointer(ev({ pointerType: "touch", pressure: 0.5 }), lin)).toEqual([]);
  });
  it("button bits", () => {
    expect(hasBarrelButton(3)).toBe(true);
    expect(hasEraserEnd(32)).toBe(true);
    expect(hasEraserEnd(2)).toBe(false);
  });
  it("sentinel check is exact", () => {
    expect(isPressureSentinel(0.5)).toBe(true);
    expect(isPressureSentinel(0.5001)).toBe(false);
  });
});

describe("BUG-15 canvas-local sample offset", () => {
  it("subtracts the canvas rect (sidebar offset cannot regress)", () => {
    const s = canvasLocalSample({ x: 480, y: 400, t: 1 }, 380, 12);
    expect(s.x).toBe(100);
    expect(s.y).toBe(388);
    expect(s.t).toBe(1);
  });
  it("zero rect is identity", () => {
    expect(canvasLocalSample({ x: 7, y: 9 }, 0, 0)).toEqual({ x: 7, y: 9 });
  });
});
