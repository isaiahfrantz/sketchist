/** Cell (panel) model — DESIGN.md §3.1. Pure data; serializes into PageDoc.cells. */
export interface Pt { x: number; y: number; }

export type CellShapeKind = "rect" | "ellipse" | "polygon" | "freehand";

export interface CellShape {
  kind: CellShapeKind;
  /** page-space points; rect: [tl, br]; ellipse: bounding box corners [topleft, bottomright];
      polygon/freehand: closed vertex list (drag-editable) */
  points: Pt[];
}

export type BorderStyle = "solid" | "calligraphy" | "jagged" | "dashed" | "none";

export interface CellBorder {
  style: BorderStyle;
  width: number;          // px
  color: { r: number; g: number; b: number };
  /** calligraphy nib angle, radians */
  nibAngle?: number;
  /** rough "textured" stroke: deterministic perpendicular jitter (§6.38f) */
  texture?: boolean;
}

export interface CellTransform {
  x: number;              // view offset inside the cell canvas (px)
  y: number;
  scale: number;          // pinch-zoom into the cell canvas
  rotation: number;       // radians
}

export interface Cell {
  id: string;
  shape: CellShape;
  border: CellBorder;
  transform: CellTransform;
  /** clip page paint layers to this cell (on by default per spec) */
  clipOverlying: boolean;
  /** id used for the cell's own canvas doc (persistence) */
  canvasDocId: string;
}

export function defaultBorder(): CellBorder {
  return { style: "solid", width: 4, color: { r: 16, g: 16, b: 20 } };
}
export function identityTransform(): CellTransform {
  return { x: 0, y: 0, scale: 1, rotation: 0 };
}
