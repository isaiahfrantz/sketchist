import { defaultBorder, identityTransform, type Cell, type CellShape } from "./types.js";

/** Stock page templates (DESIGN §6.13): grid comics, 4-koma, manga page. */
export interface Template { id: string; name: string; make(w: number, h: number): Cell[]; }

let seq = 0;
export function newCellId(): string { return `cell-${Date.now().toString(36)}-${(seq++).toString(36)}`; }

export function makeCell(id: string, shape: CellShape, over: Partial<Cell> = {}): Cell {
  return {
    id, shape, border: defaultBorder(), transform: identityTransform(),
    clipOverlying: true, canvasDocId: id + "-canvas", ...over,
  };
}

function rect(w: number, h: number): CellShape {
  return { kind: "rect", points: [{ x: 0, y: 0 }, { x: w, y: h }] };
}
function cellRect(x: number, y: number, w: number, h: number): CellShape {
  return { kind: "rect", points: [{ x, y }, { x: x + w, y: y + h }] };
}

export const TEMPLATES: Template[] = [
  { id: "blank", name: "Blank", make: () => [] },
  { id: "single", name: "Single panel", make: (w, h) => [makeCell(newCellId(), cellRect(w * .06, h * .06, w * .88, h * .88))] },
  { id: "grid-2", name: "2 panels (stacked)", make: (w, h) => {
      const g = h * .03, m = w * .06;
      return [
        makeCell(newCellId(), cellRect(m, m, w - 2 * m, (h - 2 * m - g) / 2)),
        makeCell(newCellId(), cellRect(m, m + (h - 2 * m - g) / 2 + g, w - 2 * m, (h - 2 * m - g) / 2)),
      ];
    } },
  { id: "grid-3x3", name: "Nine panel grid", make: (w, h) => {
      const m = w * .05, g = Math.min(w, h) * .025, out: Cell[] = [];
      for (let r = 0; r < 3; r++) for (let c = 0; c < 3; c++)
        out.push(makeCell(newCellId(), cellRect(
          m + c * ((w - 2 * m - 2 * g) / 3 + g), m + r * ((h - 2 * m - 2 * g) / 3 + g),
          (w - 2 * m - 2 * g) / 3, (h - 2 * m - 2 * g) / 3)));
      return out;
    } },
  { id: "4koma", name: "4-koma (vertical)", make: (w, h) => {
      const m = w * .04, g = h * .02, ph = (h - 2 * m - 3 * g) / 4, out: Cell[] = [];
      for (let i = 0; i < 4; i++)
        out.push(makeCell(newCellId(), cellRect(m, m + i * (ph + g), w - 2 * m, ph)));
      return out;
    } },
  { id: "manga-4", name: "Manga page (4 dynamic)", make: (w, h) => [
      makeCell(newCellId(), cellRect(w * .05, h * .04, w * .9, h * .3)),
      makeCell(newCellId(), cellRect(w * .05, h * .36, w * .42, h * .34)),
      makeCell(newCellId(), cellRect(w * .49, h * .36, w * .46, h * .34)),
      makeCell(newCellId(), cellRect(w * .05, h * .72, w * .9, h * .24)),
    ] },
];

export function getTemplate(id: string): Template {
  const t = TEMPLATES.find((t) => t.id === id);
  if (!t) throw new Error(`unknown template: ${id}`);
  return t;
}
