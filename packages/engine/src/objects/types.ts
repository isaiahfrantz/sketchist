/**
 * Top objects — balloons, captions, text, SFX (DESIGN.md §3.2). Always
 * topmost over cells/paint; their own stacking order. Pure data, serialized
 * into PageVector.objects.
 */
import type { Pt } from "../cells/types.js";
export type { Pt };

export type BalloonShape = "ellipse" | "rect";
export type TailStyle = "pointed" | "rounded" | "thought" | "shout";
export type FillMode = "opaque" | "transparent";

/** Tail: anchor sits at the speaking character (page space, draggable). */
export interface BalloonTail {
  anchor: Pt;
  style: TailStyle;
  /** -1..1: bends the tail sides (pointed/rounded) */
  curvature: number;
  /** width of the tail base on the balloon edge, px */
  width: number;
}

export interface LetteringStyle {
  content: string;
  fontFamily: string;
  fontSize: number;      // px (page space)
  color: { r: number; g: number; b: number };
  bold: boolean;
  allCaps: boolean;
  smallCaps: boolean;
  align: "left" | "center" | "right";
  /** outline (stroke) color; null = none */
  outline: { r: number; g: number; b: number } | null;
  outlineWidth: number;
  /** shrink font to fit the balloon instead of overflowing (auto-fit) */
  autoFit: boolean;
}

export interface BalloonObject {
  kind: "balloon";
  id: string;
  shape: BalloonShape;
  /** page-space bounding box */
  x: number; y: number; w: number; h: number;
  rotation: number;      // radians about the box center
  fillMode: FillMode;    // transparent => stroke-only (show-through)
  fillColor: { r: number; g: number; b: number };
  borderColor: { r: number; g: number; b: number };
  borderWidth: number;
  tail: BalloonTail | null;
  text: LetteringStyle;
  /** clip to the cell containing the balloon center (default off per §3.2) */
  containInCell: boolean;
}

export interface TextObject {
  kind: "text";
  id: string;
  x: number; y: number;  // page-space top-left of the text block
  /** measured block size (app updates on creation/edit; used for hit-testing) */
  w: number; h: number;
  rotation: number;
  text: LetteringStyle;
  containInCell: boolean;
  /** §6.38i: when the text lives inside a bubble it is a **child** of that
   *  bubble: dx/dy are centre offsets in the bubble's unrotated frame, so
   *  every bubble transform (move/rotate/resize) carries the text with it.
   *  Undefined = free page-level object. */
  parent?: { id: string; dx: number; dy: number };
}

export type TopObject = BalloonObject | TextObject;

let objSeq = 0;
export function newObjectId(kind: string): string {
  return `${kind}-${Date.now().toString(36)}-${(objSeq++).toString(36)}`;
}

export function defaultLettering(content = ""): LetteringStyle {
  return {
    content, fontFamily: "sans-serif", fontSize: 42,
    color: { r: 16, g: 16, b: 20 }, bold: false, allCaps: true, smallCaps: false,
    align: "center", outline: null, outlineWidth: 0, autoFit: true,
  };
}

export function makeBalloon(x: number, y: number, w: number, h: number, over: Partial<BalloonObject> = {}): BalloonObject {
  return {
    kind: "balloon", id: newObjectId("balloon"),
    shape: "ellipse", x, y, w, h, rotation: 0,
    fillMode: "opaque",
    fillColor: { r: 255, g: 255, b: 255 },
    borderColor: { r: 16, g: 16, b: 20 },
    borderWidth: 4,
    tail: null, text: defaultLettering(), containInCell: false,
    ...over,
  };
}

export function makeText(x: number, y: number, over: Partial<TextObject> = {}): TextObject {
  return {
    kind: "text", id: newObjectId("text"),
    x, y, w: 200, h: 60, rotation: 0, // w/h: app measures and updates on edit
    text: defaultLettering(), containInCell: false,
    ...over,
  };
}

/** Box center in page space (rotation pivot / move anchor). */
export function objectCenter(o: BalloonObject | TextObject): Pt {
  if (o.kind === "balloon") return { x: o.x + o.w / 2, y: o.y + o.h / 2 };
  return { x: o.x + o.w / 2, y: o.y + o.h / 2 };
}