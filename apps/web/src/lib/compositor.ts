/**
 * Page compositor: draws the active surface (page or cell canvas) plus the
 * vector cell overlay — borders, clip of page paint to cells, selection and
 * designer handles. Pure drawing; state lives in BookEditor + CanvasView.
 */
import {
  shapePolygon, shapeBounds, pointInShape, borderPolylines, polygonFlatPoints,
  type Cell,
} from "@gutterpen/engine";

export interface ViewTransform { scale: number; ox: number; oy: number; }

export function screenToPage(view: ViewTransform, sx: number, sy: number) {
  return { x: (sx - view.ox) / view.scale, y: (sy - view.oy) / view.scale };
}

function pathFromPoly(ctx: CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D, poly: { x: number; y: number }[]) {
  ctx.beginPath();
  addPolyToPath(ctx, poly);
}

/** Append a closed polygon as a new subpath of the CURRENT path (no beginPath). */
function addPolyToPath(ctx: CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D, poly: { x: number; y: number }[]) {
  const f = polygonFlatPoints(poly);
  ctx.moveTo(f[0], f[1]);
  for (let i = 2; i < f.length; i += 2) ctx.lineTo(f[i], f[i + 1]);
  ctx.closePath();
}

/** Normalize winding (screen coords: positive shoelace = clockwise) so the
 *  nonzero-fill union of subpaths equals the geometric union of the shapes. */
function ensurePositiveWinding(poly: { x: number; y: number }[]): { x: number; y: number }[] {
  let a = 0;
  for (let i = 0; i < poly.length; i++) {
    const p = poly[i], q = poly[(i + 1) % poly.length];
    a += p.x * q.y - q.x * p.y;
  }
  return a < 0 ? poly.slice().reverse() : poly;
}

/** Stroke a cell border per its line style (solid/dashed/calligraphy/jagged). */
export function drawCellBorder(ctx: CanvasRenderingContext2D, cell: Cell) {
  const b = cell.border;
  if (b.style === "none") return;
  ctx.save();
  ctx.strokeStyle = `rgb(${b.color.r},${b.color.g},${b.color.b})`;
  ctx.lineWidth = b.width;
  ctx.lineJoin = "round";
  ctx.lineCap = "butt";
  if (b.style === "dashed") ctx.setLineDash([b.width * 3, b.width * 2.4]);
  for (const poly of borderPolylines(cell.shape, b)) {
    pathFromPoly(ctx, poly);
    ctx.stroke();
  }
  ctx.restore();
}

/** Full composite of one frame onto the visible canvas. */
export function drawFrame(opts: {
  ctx: CanvasRenderingContext2D;
  dpr: number;
  viewW: number; viewH: number;
  view: ViewTransform;
  pageW: number; pageH: number;
  raster: OffscreenCanvas | null;       // active surface's composited raster (null until first blit)
  cells: Cell[];                        // vector scene of the page being shown
  showCells: boolean;                   // page mode: overlay cells + clip preview
  selectedCellId: string | null;
  designVertex?: { cellId: string; index: number } | null;
  /** page mode: each cell's own canvas raster, composited transformed+clipped (DESIGN §3.1) */
  cellLayers?: { cell: Cell; raster: OffscreenCanvas }[];
}): void {
  const { ctx, dpr, view, viewW, viewH, pageW, pageH, raster, cells, showCells, selectedCellId } = opts;
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, viewW, viewH);
  ctx.setTransform(dpr * view.scale, 0, 0, dpr * view.scale, dpr * view.ox, dpr * view.oy);

  // paper
  ctx.fillStyle = "#f4f1ea";
  ctx.fillRect(0, 0, pageW, pageH);

  if (showCells && cells.length) {
    // Clip page paint to the union of clip-enabled cells (DESIGN §3.1).
    // All cell polygons go into ONE path (nonzero fill, normalized winding) —
    // calling beginPath per cell would drop every but the last subpath.
    ctx.save();
    ctx.beginPath();
    let any = false;
    for (const c of cells) if (c.clipOverlying) { addPolyToPath(ctx, ensurePositiveWinding(shapePolygon(c.shape))); any = true; }
    if (any) ctx.clip();
    if (raster) ctx.drawImage(raster, 0, 0);
    ctx.restore();
  } else if (raster) {
    ctx.drawImage(raster, 0, 0);
  }

  if (showCells) {
    // Cell canvases (DESIGN §3.1): each cell shows a transformed window into
    // its own drawing surface. Matrix maps cell-canvas px -> page px, matching
    // the engine's canvasToPage(): q = s·R(θ)·(p - t). Clipped to the cell path.
    for (const { cell, raster } of opts.cellLayers ?? []) {
      const t = cell.transform;
      const cos = Math.cos(t.rotation), sin = Math.sin(t.rotation);
      const sc = t.scale;
      ctx.save();
      pathFromPoly(ctx, shapePolygon(cell.shape));
      ctx.clip();
      ctx.transform(
        sc * cos, sc * sin, -sc * sin, sc * cos,
        -(sc * cos) * t.x + (sc * sin) * t.y,
        -(sc * sin) * t.x - (sc * cos) * t.y,
      );
      ctx.drawImage(raster, 0, 0);
      ctx.restore();
    }
    for (const c of cells) {
      drawCellBorder(ctx, c);
      if (c.id === selectedCellId) drawSelection(ctx, c);
    }
    // designer vertex handles on top
    if (opts.designVertex) {
      const c = cells.find((x) => x.id === opts.designVertex!.cellId);
      if (c && (c.shape.kind === "polygon" || c.shape.kind === "freehand")) {
        ctx.save();
        ctx.fillStyle = "#5b83b8";
        ctx.strokeStyle = "#fff";
        ctx.lineWidth = Math.max(1, 1.5 / view.scale);
        const hs = 5 / view.scale;
        for (const p of c.shape.points) {
          ctx.beginPath(); ctx.rect(p.x - hs, p.y - hs, hs * 2, hs * 2); ctx.fill(); ctx.stroke();
        }
        ctx.restore();
      }
    }
  }

  // page outline
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.strokeStyle = "#39414e";
  ctx.lineWidth = 1;
  ctx.strokeRect(view.ox - 0.5, view.oy - 0.5, pageW * view.scale + 1, pageH * view.scale + 1);
}

function drawSelection(ctx: CanvasRenderingContext2D, cell: Cell) {
  ctx.save();
  ctx.strokeStyle = "#3a86ff";
  ctx.lineWidth = Math.max(1.5, cell.border.width * 0.4);
  ctx.setLineDash([8, 6]);
  pathFromPoly(ctx, shapePolygon(cell.shape));
  ctx.stroke();
  ctx.restore();
}

// ---------- hit testing (cells mode) ----------
export interface CellHit { cellId: string; vertexIndex: number }

/** Vertex handle hit first, then shape interior (topmost = last drawn wins). */
export function hitTestCells(cells: Cell[], p: { x: number; y: number }, viewScale: number, selectedCellId: string | null): CellHit | null {
  for (let i = cells.length - 1; i >= 0; i--) {
    const c = cells[i];
    if (c.id === selectedCellId && (c.shape.kind === "polygon" || c.shape.kind === "freehand")) {
      const tol = 10 / viewScale;
      for (let k = 0; k < c.shape.points.length; k++) {
        const v = c.shape.points[k];
        if (Math.abs(v.x - p.x) <= tol && Math.abs(v.y - p.y) <= tol) return { cellId: c.id, vertexIndex: k };
      }
    }
  }
  for (let i = cells.length - 1; i >= 0; i--) {
    if (pointInShape(p, cells[i].shape)) return { cellId: cells[i].id, vertexIndex: -1 };
  }
  return null;
}

/** Distance from p to the cell outline (for edge-grab on rect/ellipse). */
export function nearCellEdge(cell: Cell, p: { x: number; y: number }, viewScale: number): boolean {
  const inside = pointInShape(p, cell.shape);
  const b = shapeBounds(cell.shape);
  const tol = 12 / viewScale;
  const nearBox =
    Math.abs(p.x - b.x) <= tol || Math.abs(p.x - (b.x + b.w)) <= tol ||
    Math.abs(p.y - b.y) <= tol || Math.abs(p.y - (b.y + b.h)) <= tol;
  if (cell.shape.kind === "rect" || cell.shape.kind === "ellipse") {
    return nearBox && (inside || (p.x >= b.x - tol && p.x <= b.x + b.w + tol && p.y >= b.y - tol && p.y <= b.y + b.h + tol));
  }
  return false;
}
