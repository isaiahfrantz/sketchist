/**
 * Lettering style presets (DESIGN.md §3.2: "SFX styles are just preset
 * generators fed from the same style registry as line styles"). Pure
 * generators: base style in, styled style out — testable, data-only, and
 * composed at draw time like every other style.
 */
import type { LetteringStyle } from "../objects/types.js";

export interface LetteringPreset {
  id: string;
  name: string;
  apply(base: LetteringStyle): LetteringStyle;
}

export const LETTERING_PRESETS: LetteringPreset[] = [
  {
    id: "plain", name: "Plain",
    apply: (b) => ({ ...b, bold: false, outline: null, outlineWidth: 0 }),
  },
  {
    id: "inked", name: "Inked",
    apply: (b) => ({
      ...b, bold: true, allCaps: true,
      outline: { r: 255, g: 255, b: 255 },
      outlineWidth: Math.max(2, b.fontSize * 0.1),
    }),
  },
  {
    id: "sfx", name: "SFX",
    apply: (b) => ({
      ...b, bold: true, allCaps: true,
      fontSize: Math.round(b.fontSize * 1.35),
      outline: { r: 255, g: 255, b: 255 },
      outlineWidth: Math.max(3, b.fontSize * 0.2),
    }),
  },
  {
    id: "outline-only", name: "Outline",
    apply: (b) => ({
      ...b, bold: false, allCaps: true,
      color: { r: 255, g: 255, b: 255 },
      outline: { r: 16, g: 16, b: 20 },
      outlineWidth: Math.max(2, b.fontSize * 0.12),
    }),
  },
];

export function getPreset(id: string): LetteringPreset | undefined {
  return LETTERING_PRESETS.find((p) => p.id === id);
}
