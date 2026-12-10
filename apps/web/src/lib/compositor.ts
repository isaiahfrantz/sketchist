/**
 * Page compositor: draws the active surface (page or cell canvas) plus the
 * vector overlays — cell borders, clip of page paint to cells, selection and
 * designer handles, and the topmost lettering layer (balloons/text, M4).
 * Pure drawing; state lives in BookEditor + CanvasView.
 */
import {
  shapePolygon, shapeBounds, pointInShape, borderPolylines, polygonFlatPoints, pageToCanvas,
  balloonPolygon, pointInBalloon, tailPolylines, wrapText, fitFontSize, objectCenter, offsetPolygon,
  type Cell, type TopObject, type BalloonObject, type TextObject, type LetteringStyle, type Pt, type CellShape, type SelMask,
} from "@gutterpen/engine";

export interface ViewTransform { scale: number; ox: number; oy: number; }

/** Any 2D context: visible canvas or offscreen (exporter). */
export type AnyCtx = CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D;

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

/** Same, for a standalone Path2D (used for evenodd gap-exclusion clips). */
function addPolyToPath2D(p: Path2D, poly: { x: number; y: number }[]) {
  const f = polygonFlatPoints(poly);
  p.moveTo(f[0], f[1]);
  for (let i = 2; i < f.length; i += 2) p.lineTo(f[i], f[i + 1]);
  p.closePath();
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
export function drawCellBorder(ctx: AnyCtx, cell: Cell) {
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

/**
 * Document content in page space — shared by the live frame (drawFrame) and
 * the offscreen page exporter (lib/exporter.ts), so exports match the screen
 * exactly. No UI chrome, no view transform: the caller sets the transform.
 */
export function paintPage(ctx: AnyCtx, opts: {
  pageW: number; pageH: number;
  raster: OffscreenCanvas | null;       // active surface's composited raster (null until first blit)
  cells: Cell[];
  cellLayers?: { cell: Cell; raster: OffscreenCanvas | null }[];
  topObjects?: TopObject[];
  /** clip page paint to the union of cells (page view/export); false = cell-canvas editing */
  clipPaint?: boolean;
  /** draw cell borders (page view + export); false hides them */
  borders?: boolean;
  /** Inter-cell gap in page px (§6.31): cells behind are clipped by the
   *  offset outline of every cell in front, and the offset outline is stroked
   *  as the gap line. 0 = shared border line. */
  cellGap?: number;
  /** page px per device px for hairline strokes (gap line); default 1 */
  hairline?: number;
}): void {
  const { pageW, pageH, raster, cells } = opts;

  // paper
  ctx.fillStyle = "#f4f1ea";
  ctx.fillRect(0, 0, pageW, pageH);

  if (opts.clipPaint !== false && cells.length) {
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

  // Cell canvases (DESIGN §3.1): each cell shows a transformed window into
  // its own drawing surface. Matrix maps cell-canvas px -> page px, matching
  // the engine's canvasToPage(): q = s·R(θ)·(p - t). Clipped to the cell path.
  // §6.31: a cell is also clipped by the offset outline of every cell in
  // front (z-order = array order), with the gap stroked as a line on the
  // clipped cell; its border draws inside the same clip so back-cell borders
  // don't bleed into the front cell's gap.
  const gap = opts.cellGap ?? 0;
  // BUG-05: iterate the page's cells in z-order with an optional raster per
  // cell — a front cell without a cell-canvas raster (never drawn in) still
  // clips the cells behind it and still gets its border in true z-order
  // (the exporter used to drop such cells from `cellLayers`, so behind art
  // bled under them with no clip and no gap line).
  const rasters = new Map((opts.cellLayers ?? []).map((l) => [l.cell.id, l.raster]));
  cells.forEach((cell, i) => {
    const fronts = cells.slice(i + 1);
    const t = cell.transform;
    const cos = Math.cos(t.rotation), sin = Math.sin(t.rotation);
    const sc = t.scale;
    ctx.save();
    for (const f of fronts) {
      const hole = new Path2D();
      hole.rect(-pageW, -pageH, pageW * 3, pageH * 3);
      addPolyToPath2D(hole, offsetPolygon(shapePolygon(f.shape), gap));
      ctx.clip(hole, "evenodd");
    }
    pathFromPoly(ctx, shapePolygon(cell.shape));
    ctx.clip();
    const raster = rasters.get(cell.id);
    if (raster) {
      ctx.save();
      ctx.transform(
        sc * cos, sc * sin, -sc * sin, sc * cos,
        -(sc * cos) * t.x + (sc * sin) * t.y,
        -(sc * sin) * t.x - (sc * cos) * t.y,
      );
      ctx.drawImage(raster, 0, 0);
      ctx.restore(); // page space again, clips still active
    }
    if (opts.borders !== false) drawCellBorder(ctx, cell);
    if (fronts.length) {
      // gap line (§6.38g): the BEHIND cell draws the separation line parallel
      // to the front cell's outline at the default gap, at the behind cell's
      // own border width and colour. gap 0 (or a borderless behind cell)
      // draws none — "the gap is removable".
      if (gap > 0 && cell.border.style !== "none") {
        for (const f of fronts) {
          ctx.save();
          ctx.strokeStyle = `rgb(${cell.border.color.r},${cell.border.color.g},${cell.border.color.b})`;
          ctx.lineWidth = cell.border.width;
          ctx.lineJoin = "round";
          // centred half a width outside the clip hole, so the line sits just
          // outside the gap band at the behind cell's full border width
          pathFromPoly(ctx, offsetPolygon(shapePolygon(f.shape), gap + cell.border.width / 2));
          ctx.stroke();
          ctx.restore();
        }
      }
    }
    ctx.restore();
  });

  // topmost lettering layer (balloons/text) — over cells, under nothing
  const topObjs = opts.topObjects ?? [];
  for (const o of topObjs) {
    if (o.kind === "balloon") drawBalloon(ctx, o, cells);
    else {
      // §6.38i: child text draws inside the parent bubble's rotated frame
      const par = o.parent ? topObjs.find((x) => x.id === o.parent!.id) : undefined;
      if (o.parent && par?.kind === "balloon") {
        const fr = textWorldFrame(o, par);
        // BUG-03: the contain-in-cell clip must be built in PAGE space at the
        // world frame — drawTextObject's own clip would test the translated
        // local origin — so clip here and disable the inner one
        ctx.save();
        if (o.containInCell) {
          const c = cells.find((cell) => pointInShape({ x: fr.x, y: fr.y }, cell.shape));
          if (c) { pathFromPoly(ctx, shapePolygon(c.shape)); ctx.clip(); }
        }
        ctx.save();
        ctx.translate(fr.x, fr.y);
        ctx.rotate(par.rotation);
        // round-6: wrap + auto-fit inside the intersection of the child box and
        // the balloon's inner box, so typed text can never escape the bubble
        const iw = par.w * 0.84, ih = par.h * 0.78;
        const bx = o.parent.dx - o.w / 2, by = o.parent.dy - o.h / 2;
        const ix = Math.max(bx, -iw / 2), iy = Math.max(by, -ih / 2);
        const ix2 = Math.min(bx + o.w, iw / 2), iy2 = Math.min(by + o.h, ih / 2);
        if (ix2 - ix > 8 && iy2 - iy > 8) {
          drawLetteringInBox(ctx, o.text, { x: ix, y: iy, w: ix2 - ix, h: iy2 - iy });
        }
        ctx.restore();
        ctx.restore();
      } else drawTextObject(ctx, o, cells);
    }
  }
}

/** UI chrome in page space: cell selection dashes, designer vertices, letter handles. */
export function paintPageChrome(ctx: CanvasRenderingContext2D, opts: {
  cells: Cell[];
  topObjects?: TopObject[];
  viewScale: number;
  selectedCellId?: string | null;
  designVertex?: { cellId: string; index: number } | null;
  selectedObjectId?: string | null;
  letterHandles?: boolean;
}): void {
  const { cells, viewScale } = opts;
  if (opts.selectedCellId) {
    const c = cells.find((x) => x.id === opts.selectedCellId);
    if (c) drawSelection(ctx, c, viewScale);
  }
  if (opts.designVertex) {
    const c = cells.find((x) => x.id === opts.designVertex!.cellId);
    if (c && (c.shape.kind === "polygon" || c.shape.kind === "freehand")) {
      ctx.save();
      ctx.fillStyle = "#5b83b8";
      ctx.strokeStyle = "#fff";
      ctx.lineWidth = Math.max(1, 1.5 / viewScale);
      const hs = 5 / viewScale;
      for (const p of c.shape.points) {
        ctx.beginPath(); ctx.rect(p.x - hs, p.y - hs, hs * 2, hs * 2); ctx.fill(); ctx.stroke();
      }
      ctx.restore();
    }
  }
  if (opts.letterHandles && opts.selectedObjectId && opts.topObjects?.length) {
    const sel = opts.topObjects.find((o) => o.id === opts.selectedObjectId);
    if (sel) drawObjectHandles(ctx, sel, viewScale);
  }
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
  cellLayers?: { cell: Cell; raster: OffscreenCanvas | null }[];
  /** topmost lettering layer (balloons/text), drawn over everything (DESIGN §3.2) */
  topObjects?: TopObject[];
  selectedObjectId?: string | null;
  /** letter mode: draw selection handles on the selected object */
  letterMode?: boolean;
  /** select mode: rect selection highlight (page space) */
  selection?: { x: number; y: number; w: number; h: number } | null;
  /** magic-select perimeter outline (§6.37) */
  selectionShape?: CellShape | null;
  /** ms timestamp driving the magic-select marching ants (§6.37c) */
  ants?: number;
  /** content-aware ink selection (§6.38): mask with precomputed edge pixels */
  selectionMask?: SelMask | null;
  /** cell-canvas view: the cell whose clip window to outline (grey dashes) */
  cellOutline?: { cell: Cell };
  /** inter-cell gap in page px (§6.31); 0 = shared border */
  cellGap?: number;
  /** page px per device px for hairline strokes (gap line) */
  hairline?: number;
}): void {
  const { ctx, dpr, view, viewW, viewH, pageW, pageH, raster, cells, showCells, selectedCellId } = opts;
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.clearRect(0, 0, viewW, viewH);
  ctx.setTransform(dpr * view.scale, 0, 0, dpr * view.scale, dpr * view.ox, dpr * view.oy);

  paintPage(ctx, {
    pageW, pageH, raster, cells,
    cellLayers: opts.cellLayers,
    topObjects: opts.topObjects,
    clipPaint: showCells,
    borders: showCells,
    cellGap: opts.cellGap ?? 0,
    hairline: opts.hairline,
  });
  if (showCells) {
    paintPageChrome(ctx, {
      cells, topObjects: opts.topObjects, viewScale: view.scale,
      selectedCellId, designVertex: opts.designVertex,
      selectedObjectId: opts.selectedObjectId, letterHandles: opts.letterMode === true,
    });
  }
  if (opts.selection && opts.selection.w > 0 && opts.selection.h > 0) {
    const s = opts.selection;
    ctx.save();
    ctx.fillStyle = "rgba(58, 134, 255, 0.12)";
    ctx.strokeStyle = "#3a86ff";
    ctx.lineWidth = Math.max(1, 1.5 / view.scale);
    ctx.setLineDash([6 / view.scale, 4 / view.scale]);
    ctx.fillRect(s.x, s.y, s.w, s.h);
    ctx.strokeRect(s.x, s.y, s.w, s.h);
    ctx.restore();
  }
  // magic-select perimeter (§6.37): marching-ants outline of the selected
  // shape — white halo + animated blue dashes so it is unmistakable (§6.37c)
  if (opts.selectionShape) {
    ctx.save();
    ctx.setLineDash([6 / view.scale, 4 / view.scale]);
    ctx.lineDashOffset = -(((opts.ants ?? 0) / 50) % (10 / view.scale));
    pathFromPoly(ctx, shapePolygon(opts.selectionShape));
    ctx.strokeStyle = "rgba(255, 255, 255, 0.85)";
    ctx.lineWidth = Math.max(2.5, 4 / view.scale);
    ctx.stroke();
    ctx.strokeStyle = "#3a86ff";
    ctx.lineWidth = Math.max(1.2, 1.8 / view.scale);
    ctx.stroke();
    ctx.restore();
  }
  // content-aware selection (§6.38): marching ants around the mask's boundary
  // pixels — screen-space pass, white halo under animated blue dashes
  if (opts.selectionMask && opts.selectionMask.edge.length) {
    ctx.save();
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    const m = opts.selectionMask;
    const t = Math.floor((opts.ants ?? 0) / 90);
    const sz = Math.max(1.5, view.scale);
    ctx.fillStyle = "rgba(255, 255, 255, 0.75)";
    for (let i = 0; i < m.edge.length; i++) {
      const e = m.edge[i];
      const x = e >>> 16, y = e & 0xffff;
      ctx.fillRect(view.ox + x * view.scale - sz * 0.25,
        view.oy + y * view.scale - sz * 0.25, sz * 1.5, sz * 1.5);
    }
    ctx.fillStyle = "#3a86ff";
    for (let i = 0; i < m.edge.length; i++) {
      const e = m.edge[i];
      const x = e >>> 16, y = e & 0xffff;
      if (((x + y + t) & 7) >= 4) continue; // dash skip = marching
      ctx.fillRect(view.ox + x * view.scale, view.oy + y * view.scale, sz, sz);
    }
    ctx.restore();
  }

  // page outline
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.strokeStyle = "#39414e";
  ctx.lineWidth = 1;
  ctx.strokeRect(view.ox - 0.5, view.oy - 0.5, pageW * view.scale + 1, pageH * view.scale + 1);

  // Cell-canvas view: grey dashed outline of the cell's visible window — the
  // cell shape inverse-mapped through the cell's view transform into canvas
  // space (user request 2026-12-08). Shows what will be clipped away.
  if (opts.cellOutline) {
    const { cell } = opts.cellOutline;
    const poly = shapePolygon(cell.shape).map((q) => pageToCanvas(q, cell));
    ctx.save();
    ctx.setTransform(dpr * view.scale, 0, 0, dpr * view.scale, dpr * view.ox, dpr * view.oy);
    ctx.strokeStyle = "#8a8f98";
    ctx.lineWidth = Math.max(1, 1.5 / view.scale);
    ctx.setLineDash([8 / view.scale, 6 / view.scale]);
    ctx.beginPath();
    poly.forEach((p, i) => (i ? ctx.lineTo(p.x, p.y) : ctx.moveTo(p.x, p.y)));
    ctx.closePath();
    ctx.stroke();
    ctx.restore();
  }
}

/** Rotate handle for the selected cell: above the top-center of its bounds (page space).
 *  §6.38f: the knob is multi-use — a plain drag rotates the cell SHAPE
 *  (horizontal) and grows/shrinks it (radial); Alt-drag turns the cell VIEW;
 *  a 450ms hold without movement opens the cell-outline popup. */
export function cellRotateHandlePos(cell: Cell, viewScale: number): Pt {
  const b = shapeBounds(cell.shape);
  return { x: b.x + b.w / 2, y: b.y - 36 / viewScale };
}

function drawSelection(ctx: CanvasRenderingContext2D, cell: Cell, viewScale: number) {
  ctx.save();
  ctx.strokeStyle = "#3a86ff";
  ctx.lineWidth = Math.max(1.5, cell.border.width * 0.4);
  ctx.setLineDash([8, 6]);
  pathFromPoly(ctx, shapePolygon(cell.shape));
  ctx.stroke();
  // rotate handle: drag turns the cell VIEW about its center (DESIGN §3.1)
  const b = shapeBounds(cell.shape);
  const hp = cellRotateHandlePos(cell, viewScale);
  ctx.setLineDash([]);
  ctx.lineWidth = Math.max(1, 1.5 / viewScale);
  ctx.beginPath();
  ctx.moveTo(b.x + b.w / 2, b.y);
  ctx.lineTo(hp.x, hp.y);
  ctx.stroke();
  ctx.fillStyle = "#3a86ff";
  ctx.beginPath();
  ctx.arc(hp.x, hp.y, 7 / viewScale, 0, Math.PI * 2);
  ctx.fill();
  // corner resize handles (§6.38e): rect/ellipse get visible corner squares —
  // polygon/freehand vertices come from the designVertex pass
  if (cell.shape.kind === "rect" || cell.shape.kind === "ellipse") {
    const hs = 6 / viewScale;
    ctx.fillStyle = "#fff";
    ctx.strokeStyle = "#3a86ff";
    ctx.lineWidth = Math.max(1, 1.5 / viewScale);
    for (const [hx, hy] of [
      [b.x, b.y], [b.x + b.w, b.y], [b.x + b.w, b.y + b.h], [b.x, b.y + b.h],
    ]) {
      ctx.beginPath();
      ctx.rect(hx - hs, hy - hs, hs * 2, hs * 2);
      ctx.fill();
      ctx.stroke();
    }
  }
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

// ---------- lettering layer (M4, DESIGN §3.2) ----------

const rgb = (c: { r: number; g: number; b: number }) => `rgb(${c.r},${c.g},${c.b})`;

function letteringFont(style: LetteringStyle, size: number): string {
  return `${style.bold ? "bold " : ""}${size}px ${style.fontFamily}`;
}

/** Display transform for all-caps / small-caps lettering conventions. */
function letteringTransform(style: LetteringStyle): (s: string) => string {
  return style.allCaps || style.smallCaps ? (s) => s.toUpperCase() : (s) => s;
}

/**
 * Draw wrapped lettering inside `box` (page space). Auto-fit shrinks the font
 * until the block fits; align + outline + color per style.
 */
// PERF-02: fit/wrap layout is expensive (measureText loops) and purely a
// function of the style + box — memoize with a bounded LRU (~128 entries).
const LETTERING_CACHE_MAX = 128;
const letteringCache = new Map<string, { lines: string[]; size: number }>();
let measureCtx: CanvasRenderingContext2D | null = null;
function getMeasureCtx(): CanvasRenderingContext2D {
  if (!measureCtx) measureCtx = document.createElement("canvas").getContext("2d")!;
  return measureCtx;
}

export function drawLetteringInBox(
  ctx: AnyCtx, style: LetteringStyle, box: { x: number; y: number; w: number; h: number },
): { lines: string[]; size: number } {
  const key = [
    style.content, style.fontFamily, style.fontSize, style.bold,
    style.allCaps, style.smallCaps, style.autoFit, box.w, box.h,
  ].join("\u0000");
  let layout = letteringCache.get(key);
  if (!layout) {
    const m = getMeasureCtx();
    const transform = letteringTransform(style);
    const baseSize = style.smallCaps ? style.fontSize * 0.82 : style.fontSize;
    const size = style.autoFit
      ? fitFontSize({ ...style, fontSize: baseSize }, box.w, box.h,
          (w, s) => { m.font = letteringFont(style, s); return m.measureText(w).width; },
          transform)
      : baseSize;
    m.font = letteringFont(style, size);
    const lines = wrapText(style.content, box.w, (w) => m.measureText(w).width, transform);
    layout = { lines, size };
    if (letteringCache.size >= LETTERING_CACHE_MAX) {
      const oldest = letteringCache.keys().next().value;
      if (oldest !== undefined) letteringCache.delete(oldest);
    }
    letteringCache.set(key, layout);
  }
  const { lines, size } = layout;
  ctx.font = letteringFont(style, size);
  const lh = size * 1.15;
  const totalH = lines.length * lh;
  let y = box.y + (box.h - totalH) / 2 + size * 0.82; // first baseline
  ctx.textAlign = style.align === "center" ? "center" : style.align === "right" ? "right" : "left";
  ctx.textBaseline = "alphabetic";
  const x = style.align === "center" ? box.x + box.w / 2
    : style.align === "right" ? box.x + box.w : box.x;
  for (const line of lines) {
    if (style.outline && style.outlineWidth > 0) {
      ctx.lineWidth = style.outlineWidth;
      ctx.strokeStyle = rgb(style.outline);
      ctx.lineJoin = "round";
      ctx.strokeText(line, x, y);
    }
    ctx.fillStyle = rgb(style.color);
    ctx.fillText(line, x, y);
    y += lh;
  }
  return { lines, size };
}

/** contain-in-cell: clip to the cell containing the object's center (§3.2). */
function clipToCenterCell(ctx: AnyCtx, o: { x: number; y: number; w: number; h: number; containInCell: boolean }, cells: Cell[]): boolean {
  if (!o.containInCell) return false;
  const c = cells.find((cell) => pointInShape({ x: o.x + o.w / 2, y: o.y + o.h / 2 }, cell.shape));
  if (!c) return false;
  pathFromPoly(ctx, shapePolygon(c.shape));
  ctx.clip();
  return true;
}

export function drawBalloon(ctx: AnyCtx, b: BalloonObject, cells: Cell[]): void {
  ctx.save();
  clipToCenterCell(ctx, b, cells);
  // BUG-03: tail + body draw in PAGE space — balloonPolygon/tailPolylines
  // apply b.rotation themselves (the old code rotated ctx on top of that,
  // drawing body/tail at 2× rotation). Only the lettering draws in the
  // rotated frame. One save/restore pair wraps the whole function (the old
  // extra `if (clipped) restore()` popped the caller's state).
  const cx = b.x + b.w / 2, cy = b.y + b.h / 2;

  // tail first (so the body edge covers its base)
  if (b.tail) {
    for (const poly of tailPolylines(b, b.tail)) {
      pathFromPoly(ctx, poly);
      if (b.fillMode === "opaque") { ctx.fillStyle = rgb(b.fillColor); ctx.fill(); }
      ctx.strokeStyle = rgb(b.borderColor);
      ctx.lineWidth = b.borderWidth;
      ctx.lineJoin = "round";
      ctx.stroke();
    }
  }
  // body
  pathFromPoly(ctx, balloonPolygon(b));
  if (b.fillMode === "opaque") { ctx.fillStyle = rgb(b.fillColor); ctx.fill(); }
  ctx.strokeStyle = rgb(b.borderColor);
  ctx.lineWidth = b.borderWidth;
  ctx.stroke();
  // lettering in an inner box, rotated with the bubble
  ctx.save();
  ctx.translate(cx, cy);
  ctx.rotate(b.rotation);
  ctx.translate(-cx, -cy);
  const iw = b.w * 0.84, ih = b.h * 0.78;
  drawLetteringInBox(ctx, b.text, { x: cx - iw / 2, y: cy - ih / 2, w: iw, h: ih });
  ctx.restore();
  ctx.restore(); // pops save(1) — which also removes the contain-in-cell clip
}

function drawTextObject(ctx: AnyCtx, o: TextObject, cells: Cell[]): void {
  ctx.save();
  clipToCenterCell(ctx, o, cells);
  // round-6: auto-fit lettering wraps AND shrinks to the object's own box so
  // typed text always fits (fixed-size lettering stays for autoFit:false)
  if (o.text.autoFit) {
    drawLetteringInBox(ctx, o.text, { x: o.x, y: o.y, w: o.w, h: o.h });
    ctx.restore();
    return;
  }
  const cx = o.x + o.w / 2, cy = o.y + o.h / 2;
  ctx.translate(cx, cy);
  ctx.rotate(o.rotation);
  ctx.translate(-cx, -cy);
  // fixed-size lettering: wrap at the object's measured width
  const style = o.text;
  ctx.font = letteringFont(style, style.fontSize);
  const transform = letteringTransform(style);
  const lines = wrapText(style.content, Math.max(40, o.w), (w) => ctx.measureText(w).width, transform);
  const lh = style.fontSize * 1.15;
  let y = o.y + style.fontSize * 0.82;
  ctx.textAlign = "left";
  for (const line of lines) {
    if (style.outline && style.outlineWidth > 0) {
      ctx.lineWidth = style.outlineWidth;
      ctx.strokeStyle = rgb(style.outline);
      ctx.strokeText(line, o.x, y);
    }
    ctx.fillStyle = rgb(style.color);
    ctx.fillText(line, o.x, y);
    y += lh;
  }
  ctx.restore();
}

/** Selection handles for the letter-mode selected object. */
function drawObjectHandles(ctx: CanvasRenderingContext2D, o: TopObject, viewScale: number): void {
  const hs = 6 / viewScale;
  ctx.save();
  ctx.strokeStyle = "#3a86ff";
  ctx.fillStyle = "#3a86ff";
  ctx.lineWidth = Math.max(1, 1.5 / viewScale);
  ctx.setLineDash([8 / viewScale, 6 / viewScale]);
  if (o.kind === "balloon") {
    for (const p of rotatedCorners(o)) {
      ctx.beginPath();
      ctx.rect(p.x - hs, p.y - hs, hs * 2, hs * 2);
      ctx.fill();
      ctx.stroke();
    }
    const rh = rotateHandlePos(o, viewScale);
    ctx.beginPath();
    ctx.arc(rh.x, rh.y, hs * 1.2, 0, Math.PI * 2);
    ctx.fill();
    if (o.tail) {
      ctx.beginPath();
      ctx.arc(o.tail.anchor.x, o.tail.anchor.y, hs * 1.2, 0, Math.PI * 2);
      ctx.fill();
    }
  } else {
    ctx.strokeRect(o.x, o.y, o.w, o.h);
  }
  ctx.restore();
}

// ---------- letter-mode interaction helpers (pure; page space) ----------

/** The 4 box corners of a balloon, rotated about its center (page space). */
export function rotatedCorners(b: BalloonObject): Pt[] {
  const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
  const cos = Math.cos(b.rotation), sin = Math.sin(b.rotation);
  return [
    { x: b.x, y: b.y }, { x: b.x + b.w, y: b.y }, { x: b.x + b.w, y: b.y + b.h }, { x: b.x, y: b.y + b.h },
  ].map((p) => {
    const ox = p.x - cx, oy = p.y - cy;
    return { x: cx + ox * cos - oy * sin, y: cy + ox * sin + oy * cos };
  });
}

/** Rotation handle: above the top-center edge, in the rotated frame. */
export function rotateHandlePos(b: BalloonObject, viewScale: number): Pt {
  const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
  const off = b.h / 2 + 36 / viewScale;
  const cos = Math.cos(b.rotation), sin = Math.sin(b.rotation);
  // local (0, -off) rotated about the center
  return { x: cx + off * sin, y: cy - off * cos };
}

export type ObjHitPart = "body" | "corner" | "rotate" | "anchor";
export interface ObjHit { id: string; part: ObjHitPart; index?: number; }

/** §6.38i: world frame of a text object. Free text uses its own box; a child
 *  of a bubble resolves dx/dy (centre offsets, bubble's unrotated frame)
 *  through the bubble's rotation. */
export function textWorldFrame(t: TextObject, b: BalloonObject): Pt & { rotation: number } {
  const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
  const cos = Math.cos(b.rotation), sin = Math.sin(b.rotation);
  return {
    x: cx + t.parent!.dx * cos - t.parent!.dy * sin,
    y: cy + t.parent!.dx * sin + t.parent!.dy * cos,
    rotation: b.rotation,
  };
}

/** World centre of a text object (children resolve through their bubble). */
export function textCenter(t: TextObject, objects: TopObject[]): Pt {
  if (!t.parent) return { x: t.x + t.w / 2, y: t.y + t.h / 2 };
  const b = objects.find((o) => o.id === t.parent!.id);
  if (b?.kind === "balloon") {
    const fr = textWorldFrame(t, b);
    return { x: fr.x, y: fr.y };
  }
  return { x: t.x + t.w / 2, y: t.y + t.h / 2 };
}

/** §6.38i: keep a text object's bubble parentage honest — parented while its
 *  centre sits inside a bubble (topmost wins), free otherwise. Returns the
 *  same array when nothing changes. */
export function syncTextParent(objects: TopObject[], textId: string): TopObject[] {
  const i = objects.findIndex((o) => o.id === textId);
  const t = objects[i];
  if (t?.kind !== "text") return objects;
  const center = textCenter(t, objects);
  const par = t.parent ? objects.find((o) => o.id === t.parent!.id) : undefined;
  const inside = par?.kind === "balloon" && pointInBalloon(center, par);
  if (t.parent && !inside) {
    // detach: freeze the current world position as the free position
    const fr = par?.kind === "balloon" ? textWorldFrame(t, par) : null;
    const out = objects.slice();
    out[i] = {
      ...t, parent: undefined,
      x: fr ? center.x - t.w / 2 : t.x,
      y: fr ? center.y - t.h / 2 : t.y,
    };
    return out;
  }
  if (!t.parent) {
    for (let k = objects.length - 1; k >= 0; k--) {
      const b = objects[k];
      if (b.kind !== "balloon" || !pointInBalloon(center, b)) continue;
      const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
      const cos = Math.cos(-b.rotation), sin = Math.sin(-b.rotation);
      const out = objects.slice();
      out[i] = clampTextInsideBubble({
        ...t, parent: {
          id: b.id,
          dx: (center.x - cx) * cos - (center.y - cy) * sin,
          dy: (center.x - cx) * sin + (center.y - cy) * cos,
        },
      } as TextObject, b);
      return out;
    }
  }
  return objects;
}

/** User batch: measure a lettering block the way the renderer wraps it, so a
 *  new caption's box starts at the text size instead of a fixed default. */
export function measureTextBlock(style: LetteringStyle, maxW: number): { w: number; h: number } {
  const m = document.createElement("canvas").getContext("2d")!;
  const baseSize = style.smallCaps ? style.fontSize * 0.82 : style.fontSize;
  m.font = letteringFont(style, baseSize);
  const transform = letteringTransform(style);
  const lines = wrapText(style.content, Math.max(40, maxW), (w) => m.measureText(w).width, transform);
  let lw = 0;
  for (const l of lines) lw = Math.max(lw, m.measureText(l).width);
  return {
    w: Math.min(Math.ceil(lw) + 8, Math.ceil(maxW)),
    h: Math.ceil(lines.length * baseSize * 1.15) + 8,
  };
}

/** User batch: keep a child text box locked inside the bubble's inner box —
 *  shrink the box to the interior and clamp its anchored offset. */
export function clampTextInsideBubble(t: TextObject, b: BalloonObject): TextObject {
  if (!t.parent || t.parent.id !== b.id) return t;
  const iw = b.w * 0.84, ih = b.h * 0.78;
  const w = Math.min(t.w, iw), h = Math.min(t.h, ih);
  const mx = (iw - w) / 2, my = (ih - h) / 2;
  const dx = Math.max(-mx, Math.min(mx, t.parent.dx));
  const dy = Math.max(-my, Math.min(my, t.parent.dy));
  return { ...t, w, h, parent: { ...t.parent, dx, dy } };
}

/**
 * Hit-test top objects: selected object's handles first (anchor, rotate,
 * corners), then bodies topmost-last. `tol` is screen px (converted here).
 */
export function hitTestTopObjects(
  objects: TopObject[], selectedId: string | null, p: Pt, viewScale: number, tol = 12,
): ObjHit | null {
  const t = tol / viewScale;
  if (selectedId) {
    const sel = objects.find((o) => o.id === selectedId);
    if (sel?.kind === "balloon") {
      if (sel.tail && Math.hypot(sel.tail.anchor.x - p.x, sel.tail.anchor.y - p.y) <= t * 1.2)
        return { id: sel.id, part: "anchor" };
      const rh = rotateHandlePos(sel, viewScale);
      if (Math.hypot(rh.x - p.x, rh.y - p.y) <= t * 1.2) return { id: sel.id, part: "rotate" };
      for (let i = 0; i < 4; i++) {
        const c = rotatedCorners(sel)[i];
        if (Math.abs(c.x - p.x) <= t && Math.abs(c.y - p.y) <= t)
          return { id: sel.id, part: "corner", index: i };
      }
    }
  }
  for (let i = objects.length - 1; i >= 0; i--) {
    const o = objects[i];
    if (o.kind === "balloon") {
      if (pointInBalloon(p, o)) return { id: o.id, part: "body" };
      if (o.tail) {
        for (const poly of tailPolylines(o, o.tail)) {
          for (let k = 0; k < poly.length - 1; k++) {
            if (distToSegment(p, poly[k], poly[k + 1]) <= t) return { id: o.id, part: "body" };
          }
        }
      }
    } else {
      // §6.38i: child text hit-tests in the bubble's rotated frame
      const par = o.parent ? objects.find((x) => x.id === o.parent!.id) : undefined;
      if (o.parent && par?.kind === "balloon") {
        const cx = par.x + par.w / 2, cy = par.y + par.h / 2;
        const cos = Math.cos(-par.rotation), sin = Math.sin(-par.rotation);
        const lx = (p.x - cx) * cos - (p.y - cy) * sin;
        const ly = (p.x - cx) * sin + (p.y - cy) * cos;
        if (Math.abs(lx - o.parent.dx) <= o.w / 2 + t && Math.abs(ly - o.parent.dy) <= o.h / 2 + t)
          return { id: o.id, part: "body" };
      } else if (p.x >= o.x - t && p.x <= o.x + o.w + t && p.y >= o.y - t && p.y <= o.y + o.h + t) {
        return { id: o.id, part: "body" };
      }
    }
  }
  return null;
}

function distToSegment(p: Pt, a: Pt, b: Pt): number {
  const abx = b.x - a.x, aby = b.y - a.y;
  const len2 = abx * abx + aby * aby || 1;
  let t = ((p.x - a.x) * abx + (p.y - a.y) * aby) / len2;
  t = Math.max(0, Math.min(1, t));
  return Math.hypot(p.x - (a.x + abx * t), p.y - (a.y + aby * t));
}

/**
 * Corner resize: the opposite corner stays fixed; the dragged corner follows
 * `p`. Works in the balloon's local (unrotated) frame, so rotated balloons
 * resize along their own axes.
 */
export function resizeBalloonCorner(b: BalloonObject, cornerIndex: number, p: Pt): BalloonObject {
  const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
  const cos = Math.cos(-b.rotation), sin = Math.sin(-b.rotation);
  const toLocal = (q: Pt): Pt => ({
    x: cx + (q.x - cx) * cos - (q.y - cy) * sin,
    y: cy + (q.x - cx) * sin + (q.y - cy) * cos,
  });
  const cornersL: Pt[] = [
    { x: b.x, y: b.y }, { x: b.x + b.w, y: b.y }, { x: b.x + b.w, y: b.y + b.h }, { x: b.x, y: b.y + b.h },
  ];
  const fixed = cornersL[(cornerIndex + 2) % 4];
  const pl = toLocal(p);
  const nx = Math.min(fixed.x, pl.x), ny = Math.min(fixed.y, pl.y);
  const nw = Math.max(16, Math.abs(pl.x - fixed.x));
  const nh = Math.max(16, Math.abs(pl.y - fixed.y));
  // new center in local frame -> back to page frame
  const ncx = nx + nw / 2, ncy = ny + nh / 2;
  const c2 = Math.cos(b.rotation), s2 = Math.sin(b.rotation);
  const pcx = cx + (ncx - cx) * c2 - (ncy - cy) * s2;
  const pcy = cy + (ncx - cx) * s2 + (ncy - cy) * c2;
  return { ...b, x: pcx - nw / 2, y: pcy - nh / 2, w: nw, h: nh };
}

/** Rotation: point the top edge away from `p`'s angle about the center. */
export function rotateBalloonTo(b: BalloonObject, p: Pt): BalloonObject {
  const c = objectCenter(b);
  return { ...b, rotation: Math.atan2(p.y - c.y, p.x - c.x) + Math.PI / 2 };
}
