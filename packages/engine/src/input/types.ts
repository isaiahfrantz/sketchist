/** Normalized stylus sample — the unit every tool consumes (DESIGN.md §2.3). */
export interface StylusSample {
  x: number;
  y: number;
  t: number;                 // ms timestamp on the PointerEvent timeOrigin
  pressure: number;          // 0..1; 0.5 from mouse/finger means "no sensor" (spec sentinel)
  tiltX: number;             // -90..90, 0 = no tilt hardware
  tiltY: number;
  altitudeAngle?: number;    // present Safari 18.2+ / Chrome / Firefox
  azimuthAngle?: number;
  twist?: number;            // 0..359; rarely delivered on the web
  pointerType: "pen" | "mouse" | "touch" | "";
  buttons: number;           // PointerEvent.buttons bitfield
  isPrimary: boolean;
}

export const PRESSURE_SENTINEL = 0.5;
export const PEN_BUTTONS = {
  /** secondary barrel button */
  barrel: 2,
  /** pen eraser end, where the driver reports it */
  eraser: 32,
} as const;

export function hasBarrelButton(buttons: number): boolean {
  return (buttons & PEN_BUTTONS.barrel) !== 0;
}
export function hasEraserEnd(buttons: number): boolean {
  return (buttons & PEN_BUTTONS.eraser) !== 0;
}
