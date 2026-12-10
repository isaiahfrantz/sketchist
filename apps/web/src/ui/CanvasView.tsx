/**
 * CanvasView: owns the visible <canvas>, the viewport, the render loop and ALL
 * pointer input. Modes:
 *  - page + draw      → strokes into the page raster (M1 pipeline)
 *  - page + cells     → cell designer: click select, drag body/edge to move or
 *                       resize rect/ellipse, drag vertices on polygon/freehand,
 *                       double-click a cell → open its canvas; "add" drag draws
 *                       a new freehand cell
 *  - cell canvas      → strokes into the cell's own raster; pinch/pan adjusts
 *                       the cell VIEW transform (what shows through the cell)
 */
import { useEffect, useRef, useState } from "react";
import {
  shapeBounds, withMovedVertex, withResizedBox, pointInShape, newCellId, makeCell, defaultBorder, balloonPolygon,
  cellDocId, PagePersistence, pageToCanvas, rotateCellView, wrapText,
  pageContentBounds, clampPointToBox, clampShapeToBox, floodSelect, rotateCellShape, scaleCellShape,
  CellTemplateStore,
  type BalloonObject, type Cell, type CellTransform, type StylusSample, type TopObject, type TileGrid, type Pt, type TextObject,
  type CellTemplate,
} from "@gutterpen/engine";
import { PAGE_W, PAGE_H, type BookEditor } from "../lib/editor";
import { view, setViewportSize, fitWidth, subscribeView, notifyView, viewReset } from "../lib/view";
import { subscribeRotation, canvasLocalPoint } from "../lib/orientation";
import { clipboard } from "../lib/clipboard";
import { cachedBorderWidth } from "../lib/prefs";
import { toolCursorCss } from "./toolCursors";
import {
  drawFrame, hitTestCells, nearCellEdge, screenToPage, cellRotateHandlePos,
  hitTestTopObjects, resizeBalloonCorner, rotateBalloonTo, rotatedCorners,
  syncTextParent, textWorldFrame, clampTextInsideBubble, drawBalloon, drawLetteringInBox,
} from "../lib/compositor";
import { exportPagePngBytes, exportBookCbzBytes, exportBookPdfBytes, exportBookWebtoonBytes } from "../lib/exporter";

interface Props {
  editor: BookEditor;
  version: number;             // bump → re-attach scene state
  requestRerender(): void;     // chrome refresh after model edits
  notify?: (msg: string) => void; // status-line feedback (§6.37c)
  /** §6.38f: long-press on the selected cell's knob opens the outline popup */
  onCellOutline?: () => void;
  onTextProps?: () => void;
  /** user batch: the bubble being edited in the blank-page bubble view */
  bubbleEditId?: string | null;
  onBubbleEdit?: (id: string) => void;
}

export function CanvasView({ editor, version, requestRerender, notify, onCellOutline, onTextProps, bubbleEditId, onBubbleEdit }: Props) {
  const wrapRef = useRef<HTMLDivElement>(null);
  const canvasRef = useRef<HTMLCanvasElement>(null);
  // notify arrives as a fresh closure each render; the pointer effect lives
  // for the editor's lifetime, so read it through a ref (§6.37c)
  const notifyRef = useRef(notify);
  notifyRef.current = notify;
  const outlineRef = useRef(onCellOutline);
  const objLongPress = useRef<{ x: number; y: number; t: number; id: string } | null>(null);
  // PERF-02: version bumps (model edits outside the canvas) schedule a frame
  const scheduleRef = useRef<(() => void) | null>(null);
  useEffect(() => { scheduleRef.current?.(); }, [version]);
  // user batch: bubble-edit view (blank page, bubble outline + handles)
  const bEditIdRef = useRef<string | null>(null);
  bEditIdRef.current = bubbleEditId ?? null;
  const bEditDrag = useRef<{
    kind: "child" | "childCorner" | "balloonCorner";
    index?: number;
    before: unknown;
  } | null>(null);
  // user batch: fit the bubble to the viewport when the bubble view opens;
  // restore the page view when it closes
  const prevBEdit = useRef<string | null>(null);
  useEffect(() => {
    const id = bubbleEditId ?? null;
    const was = prevBEdit.current;
    prevBEdit.current = id;
    if (!id) {
      if (was) viewReset();
      return;
    }
    const sF = editor.surface;
    if (sF.kind !== "page") return;
    const bF = editor.objectsOf(sF.pageId).find((o) => o.id === id);
    if (bF?.kind !== "balloon") return;
    const cw = canvasRef.current?.clientWidth ?? 800;
    const chh = canvasRef.current?.clientHeight ?? 600;
    const sc = Math.min(cw / (bF.w * 1.25), chh / (bF.h * 1.25));
    view.scale = sc;
    view.ox = cw / 2 - (bF.x + bF.w / 2) * sc;
    view.oy = chh / 2 - (bF.y + bF.h / 2) * sc;
    notifyView();
  }, [bubbleEditId, editor]);
  outlineRef.current = onCellOutline;
  // inline lettering editor (M4): double-click a balloon/text to edit content
  const [textEdit, setTextEdit] = useState<{ id: string; value: string; left: number; top: number; width: number } | null>(null);

  const commitTextEdit = (value: string) => {
    const te = textEdit;
    setTextEdit(null);
    if (!te) return;
    const s = editor.surface;
    if (s.kind !== "page") return;
    const objects = editor.objectsOf(s.pageId);
    const i = objects.findIndex((o) => o.id === te.id);
    if (i < 0) return;
    const o = objects[i];
    const updated: TopObject = { ...o, text: { ...o.text, content: value } };
    if (updated.kind === "text") {
      // re-measure the block so hit-testing + wrap stay honest
      const m = document.createElement("canvas").getContext("2d")!;
      const st = updated.text;
      m.font = `${st.bold ? "bold " : ""}${st.fontSize}px ${st.fontFamily}`;
      const transform = st.allCaps || st.smallCaps ? (w: string) => w.toUpperCase() : (w: string) => w;
      const lines = wrapText(value, Math.max(40, updated.w), (w) => m.measureText(transform(w)).width, transform);
      let maxW = 0;
      for (const l of lines) maxW = Math.max(maxW, m.measureText(transform(l)).width);
      updated.w = Math.ceil(maxW) + 8;
      updated.h = Math.ceil(lines.length * st.fontSize * 1.15) + 8;
    }
    const vecBefore = editor.snapshotScene(s.pageId);
    objects[i] = updated;
    editor.setObjects(s.pageId, objects);
    editor.commitVector(s.pageId, "text", vecBefore,
      { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
    void editor.saveBook();
    requestRerender();
  };

  useEffect(() => {
    const canvas = canvasRef.current!, wrap = wrapRef.current!;
    const ctx = canvas.getContext("2d")!;
    // viewport transform lives in lib/view (toolbar controls + shortcuts command it)
    // cells are page-bound: all cell gestures clamp to the page content area
    const contentBox = pageContentBounds(PAGE_W, PAGE_H);
    let dpr = 1;
    let raf = 0;
    let running = true;
    // PERF-02: demand-driven rendering — at most one rAF in flight
    let rafPending = false;
    let antsTimer: number | null = null;
    function scheduleFrame() {
      if (rafPending || !running) return;
      rafPending = true;
      raf = requestAnimationFrame(() => { rafPending = false; drawOnce(); });
    }
    scheduleRef.current = scheduleFrame;
    // BUG-07/PERF-02 e2e: count drawOnce invocations (idle-frame assertions)
    let frames = 0;

    // per-surface last blit cache so we only putImageData dirty tiles
    const rasters = new Map<string, OffscreenCanvas>();
    const fullyBlitted = new Set<string>();

    function rasterFor(docId: string) {
      let r = rasters.get(docId);
      if (!r) {
        r = new OffscreenCanvas(PAGE_W, PAGE_H);
        rasters.set(docId, r);
      }
      return r;
    }

    // Cell canvases shown through the page: lazily loaded from persistence
    // (the cell's own doc), then kept in sync via the shared raster cache when
    // the user edits the cell (active surface shares the same cache entry).
    const cellLoading = new Set<string>();
    function ensureCellRaster(cd: string): OffscreenCanvas {
      const r = rasterFor(cd);
      if (!fullyBlitted.has(cd) && !cellLoading.has(cd)) {
        cellLoading.add(cd);
        void (async () => {
          try {
            const loaded = await PagePersistence.load(cd, editor.store, editor.codec);
            if (loaded) {
              const buf = new Uint8ClampedArray(PAGE_W * PAGE_H * 4);
              loaded.grid.copyTilesInto(buf, PAGE_W);
              r.getContext("2d")!.putImageData(new ImageData(buf, PAGE_W, PAGE_H), 0, 0);
            }
            fullyBlitted.add(cd);
          } catch { /* fresh cell canvas — stays empty */ }
          cellLoading.delete(cd);
          scheduleFrame();
        })();
      }
      return r;
    }

    function resize() {
      dpr = window.devicePixelRatio || 1;
      canvas.width = Math.round(wrap.clientWidth * dpr);
      canvas.height = Math.round(wrap.clientHeight * dpr);
      setViewportSize(wrap.clientWidth, wrap.clientHeight);
      scheduleFrame();
    }
    const ro = new ResizeObserver(resize);
    ro.observe(wrap);
    resize();
    // Full-width mode (user request 2026-12-08): the sheet spans the drawing
    // area on open and whenever the orientation toggles; bottom overflows.
    fitWidth();
    const unsubRot = subscribeRotation(() => fitWidth());

    function surface() { return editor.surface; }

    let lastActiveDoc = "";
    let lastCursorTool: string | null = null;
    function drawOnce() {
      if (!running) return;
      frames++;
      // PERF-02: marching ants animate on a 90ms timer only while a selection
      // is live; idle pages draw nothing at all.
      if (editor.selectionMask || editor.selectionShape) {
        if (antsTimer === null) {
          antsTimer = window.setTimeout(() => { antsTimer = null; scheduleFrame(); }, 90);
        }
      } else if (antsTimer !== null) {
        clearTimeout(antsTimer);
        antsTimer = null;
      }
      const s = surface();
      // tool-icon cursor (§6.37c): swap only when the active tool changes
      if (s.page.tool.id !== lastCursorTool) {
        lastCursorTool = s.page.tool.id;
        canvas.style.cursor = toolCursorCss(lastCursorTool);
      }
      // Surface switch: rebuild the active raster from its authoritative grid
      // (cheap, only on switch) and drop caches for pages that no longer exist.
      if (s.docId !== lastActiveDoc) {
        lastActiveDoc = s.docId;
        fullyBlitted.delete(s.docId);
        const livePages = new Set(editor.book.pageOrder);
        for (const k of [...rasters.keys()]) {
          const pid = k.split("--")[1];
          if (pid && !livePages.has(pid)) rasters.delete(k);
        }
      }
      const r = rasterFor(s.docId);
      const rctx = r.getContext("2d")!;
      // Dirty tiles in one step: the editor hands them to autosave AND to us
      // (Page drains the grid's dirty set into BookEditor.dirtyByDoc — polling
      // grid.takeDirty() here would always see an empty set).
      const dirty = new Set(editor.flushDirty(s.docId));
      if (!fullyBlitted.has(s.docId)) {
        // full blit: rebuild the whole raster from tiles
        const buf = new Uint8ClampedArray(PAGE_W * PAGE_H * 4);
        s.page.grid.copyTilesInto(buf, PAGE_W);
        rctx.putImageData(new ImageData(buf, PAGE_W, PAGE_H), 0, 0);
        fullyBlitted.add(s.docId);
      } else if (dirty.size) {
        for (const key of dirty) {
          const [tx, ty] = s.page.grid.tileIndex(key);
          rctx.putImageData(
            new ImageData(new Uint8ClampedArray(s.page.grid.getTile(tx, ty)), 256, 256),
            tx * 256, ty * 256,
          );
        }
      }
      const showCells = s.kind === "page";
      // Cell-canvas view: outline the cell's clip window (grey dashes) so the
      // user sees what shows through the cell and what gets clipped.
      const outlineCell = s.kind === "cell" && s.cellId
        ? editor.cellsOf(s.pageId).find((c) => c.id === s.cellId) ?? null
        : null;
      // Composite each cell's own canvas through the page (transformed + clipped).
      const cellLayers = showCells
        ? editor.cellsOf(s.pageId).map((c) => ({
            cell: c, raster: ensureCellRaster(cellDocId(editor.book.meta.id, s.pageId, c.id)),
          }))
        : undefined;
      // user batch: the bubble-edit view replaces the page render — blank
      // paper, the bubble outline with corner handles, and the child lettering
      // clipped to the bubble body
      const bEdit = bubbleEditId
        ? editor.objectsOf(s.pageId).find((o) => o.id === bubbleEditId && o.kind === "balloon") as
            BalloonObject | undefined
        : undefined;
      if (bEdit) {
        const cellsB = editor.cellsOf(s.pageId);
        ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
        ctx.fillStyle = "#f4f1ea";
        ctx.fillRect(0, 0, canvas.width / dpr, canvas.height / dpr);
        ctx.translate(view.ox, view.oy);
        ctx.scale(view.scale, view.scale);
        drawBalloon(ctx, bEdit, cellsB);
        const child = editor.objectsOf(s.pageId).find(
          (o) => o.kind === "text" && o.parent && o.parent.id === bEdit.id) as TextObject | undefined;
        if (child && child.parent) {
          const fr = textWorldFrame(child, bEdit);
          const cos = Math.cos(bEdit.rotation), sin = Math.sin(bEdit.rotation);
          ctx.save();
          const poly = balloonPolygon(bEdit);
          ctx.beginPath();
          ctx.moveTo(poly[0].x, poly[0].y);
          for (const q of poly.slice(1)) ctx.lineTo(q.x, q.y);
          ctx.closePath();
          ctx.clip();
          ctx.translate(fr.x, fr.y);
          ctx.rotate(bEdit.rotation);
          const iw = bEdit.w * 0.84, ih = bEdit.h * 0.78;
          const bx = child.parent.dx - child.w / 2, by = child.parent.dy - child.h / 2;
          const ix = Math.max(bx, -iw / 2), iy = Math.max(by, -ih / 2);
          const ix2 = Math.min(bx + child.w, iw / 2), iy2 = Math.min(by + child.h, ih / 2);
          if (ix2 - ix > 4 && iy2 - iy > 4) {
            drawLetteringInBox(ctx, child.text, { x: ix, y: iy, w: ix2 - ix, h: iy2 - iy });
          }
          ctx.setLineDash([6 / view.scale, 4 / view.scale]);
          ctx.strokeStyle = "#4a90d9";
          ctx.lineWidth = 1.5 / view.scale;
          ctx.strokeRect(bx, by, child.w, child.h);
          ctx.setLineDash([]);
          ctx.restore();
        }
        ctx.fillStyle = "#4a90d9";
        for (const c of rotatedCorners(bEdit)) {
          ctx.fillRect(c.x - 5 / view.scale, c.y - 5 / view.scale, 10 / view.scale, 10 / view.scale);
        }
        return;
      }
      drawFrame({
        ctx, dpr, viewW: canvas.width / dpr, viewH: canvas.height / dpr,
        view, pageW: PAGE_W, pageH: PAGE_H, raster: r,
        cells: editor.cellsOf(s.pageId),
        showCells,
        selectedCellId: editor.mode === "cells" ? editor.selectedCellId : null,
        designVertex: editor.mode === "cells" && editor.selectedCellId
          ? { cellId: editor.selectedCellId, index: 0 } : null,
        cellLayers,
        topObjects: showCells ? editor.objectsOf(s.pageId) : undefined,
        selectedObjectId: editor.selectedObjectId,
        letterMode: showCells && editor.mode === "letter",
        selection: editor.mode === "select" ? editor.selectionRect : null,
        selectionShape: editor.selectionShape,
        selectionMask: editor.selectionMask,
        ants: performance.now(),
        cellOutline: outlineCell ? { cell: outlineCell } : undefined,
        cellGap: editor.cellGap,
        hairline: 1 / view.scale,
      });
    }

    // PERF-02: demand-driven — no perpetual rAF; frames happen on events
    const unsubView = subscribeView(() => scheduleFrame());
    const unsubSurface = editor.subscribeSurface(() => scheduleFrame());

    document.addEventListener("visibilitychange", onVis);
    function onVis() { if (!document.hidden) scheduleFrame(); }

    scheduleFrame();

    // ---------------- input ----------------
    const touches = new Map<number, { x: number; y: number }>();
    let drawPointer: number | null = null;
    let panStart: { x: number; y: number; ox: number; oy: number } | null = null;
    let pinch: { dist: number; scale: number; cx: number; cy: number } | null = null;
    let spaceDown = false;
    // BUG-19: space must not pan while typing, and a window blur must not
    // leave the pan lock stuck on
    const isFormField = (t: EventTarget | null) => {
      const el = t as HTMLElement | null;
      return !!el && /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName);
    };
    const onKeyDown = (e: KeyboardEvent) => { if (e.code === "Space" && !isFormField(e.target)) spaceDown = true; };
    const onKeyUp = (e: KeyboardEvent) => { if (e.code === "Space") spaceDown = false; };
    const onBlur = () => { spaceDown = false; };
    addEventListener("keydown", onKeyDown);
    addEventListener("keyup", onKeyUp);
    addEventListener("blur", onBlur);

    function toSample(e: PointerEvent): StylusSample {
      const l = locOf(e.clientX, e.clientY);
      const p = screenToPage(view, l.x, l.y);
      return {
        x: p.x, y: p.y, t: e.timeStamp, pressure: e.pressure,
        tiltX: e.tiltX, tiltY: e.tiltY,
        pointerType: (e.pointerType || "") as StylusSample["pointerType"],
        buttons: e.buttons, isPrimary: e.isPrimary,
      };
    }
    function pagePoint(e: PointerEvent) {
      const l = locOf(e.clientX, e.clientY);
      return screenToPage(view, l.x, l.y);
    }

    /** BUG-01: canvas-local CSS coords for a client point. Under the 90°
     *  `#root.rotated` transform getBoundingClientRect() returns the
     *  axis-aligned viewport box while the canvas's local +X points down
     *  (+clientY) and +Y points left (−clientX), origin at the rect's
     *  top-right corner. Every pointer/wheel/pinch site routes through here. */
    function locOf(cx: number, cy: number): { x: number; y: number } {
      return canvasLocalPoint(canvas, cx, cy);
    }

    // --- cells-mode drag state ---
    type CellDrag =
      | { kind: "move"; cellId: string; start: { x: number; y: number }; orig: Cell["shape"] }
      | { kind: "resize"; cellId: string; anchor: { x: number; y: number } }
      | { kind: "vertex"; cellId: string; index: number }
      | { kind: "knob"; cellId: string; cp: Pt; angle0: number; dist0: number; origShape: Cell["shape"] }
      | { kind: "newfreehand"; points: { x: number; y: number }[] };
    let cellDrag: CellDrag | null = null;

    // §6.38f: long-press on the multi-use knob (450ms, <10px — same pattern
    // as the tool buttons) opens the cell-outline popup instead of gesturing
    let knobTimer: number | null = null;
    let knobPress: { x: number; y: number } | null = null;
    const clearKnobPress = () => {
      if (knobTimer !== null) { clearTimeout(knobTimer); knobTimer = null; }
      knobPress = null;
    };
    const startKnobPress = (e: PointerEvent) => {
      clearKnobPress();
      knobPress = { x: e.clientX, y: e.clientY };
      knobTimer = window.setTimeout(() => {
        knobTimer = null;
        knobPress = null;
        cellDrag = null;      // it was a press, not a gesture
        vecBefore = null;
        outlineRef.current?.();
        requestRerender();
      }, 450);
    };

    // --- letter-mode drag state (M4) ---
    type ObjDrag =
      | { kind: "move"; id: string; start: { x: number; y: number }; orig: TopObject }
      | { kind: "corner" | "rotate" | "anchor"; id: string; index: number; orig: TopObject };
    let objDrag: ObjDrag | null = null;

    // --- select-mode rect selection lives on the editor (clipboard, DESIGN §3.3) ---
    let selDrag: { start: { x: number; y: number } } | null = null;

    // --- vector undo (DESIGN §3.4): snapshot at gesture start, commit at end ---
    let vecBefore: { pageId: string; cells: unknown[]; objects: unknown[] } | null = null;

    // --- cell VIEW transform gestures (cells mode + selected cell) ---
    // Pan/zoom/rotate the window a cell shows into its own canvas (DESIGN §3.1).
    // Desktop: alt-drag pans, alt-wheel zooms, rotate-handle drag turns (Shift
    // snaps 15°). Touch: 1 finger pans, 2-finger pinch zooms + twists.
    let cellPan: { cellId: string; x: number; y: number; orig: CellTransform; ox0: number; oy0: number; s0: number } | null = null;
    let cellPinch: { cellId: string; dist: number; angle0: number; scale: number; orig: CellTransform; ox0: number; oy0: number; s0: number } | null = null;
    let cellRotate: { cellId: string; angle0: number; orig: CellTransform; cp: { x: number; y: number } } | null = null;
    let cellSaveTimer: ReturnType<typeof setTimeout> | null = null;

    function selectedCellForGesture(): Cell | null {
      const s = surface();
      // cell-canvas view: the cell being edited IS the gesture target
      if (s.kind === "cell" && s.cellId) {
        return editor.cellsOf(s.pageId).find((c) => c.id === s.cellId) ?? null;
      }
      if (s.kind !== "page" || editor.mode !== "cells" || !editor.selectedCellId) return null;
      return editor.cellsOf(s.pageId).find((c) => c.id === editor.selectedCellId) ?? null;
    }
    function setCellTransform(cellId: string, t: CellTransform) {
      const s = surface();
      const cells = editor.cellsOf(s.pageId);
      const i = cells.findIndex((c) => c.id === cellId);
      if (i < 0) return;
      cells[i] = { ...cells[i], transform: t };
      editor.setCells(s.pageId, cells);
    }
    /**
     * Cell-canvas view: keep the clip-window outline visually FIXED while the
     * drawing moves. The gesture changes cell.transform (the real operation —
     * it changes what shows through the cell on the page); we compensate the
     * viewport (absolutely, from the gesture-start view state) so the
     * inverse-mapped window stays at the same screen position/size. Net: the
     * outline is a stable frame and the drawing slides/zooms beneath it.
     */
    function keepOutlineFixed(orig: CellTransform, next: CellTransform, ox0: number, oy0: number, s0: number) {
      const s = surface();
      if (s.kind !== "cell" || !s.cellId) return;
      const cell = editor.cellsOf(s.pageId).find((c) => c.id === s.cellId);
      if (!cell) return;
      // Pin the cell centre's canvas-space image (the outline's anchor).
      const b = shapeBounds(cell.shape);
      const ref = { x: b.x + b.w / 2, y: b.y + b.h / 2 };
      const w0 = pageToCanvas(ref, { ...cell, transform: orig });
      const w1 = pageToCanvas(ref, { ...cell, transform: next });
      view.scale = s0 * (next.scale / orig.scale);
      view.ox = ox0 + w0.x * s0 - w1.x * view.scale;
      view.oy = oy0 + w0.y * s0 - w1.y * view.scale;
      notifyView();
    }
    /** Drag content by dPage (page px): t' = t - scale⁻¹·R(-θ)·dPage. */
    function panCellFrom(cell: Cell, orig: CellTransform, d: { x: number; y: number }): CellTransform {
      const c = Math.cos(orig.rotation), s = Math.sin(orig.rotation);
      return {
        x: orig.x - (d.x * c + d.y * s) / orig.scale,
        y: orig.y - (-d.x * s + d.y * c) / orig.scale,
        scale: orig.scale, rotation: orig.rotation,
      };
    }
    /** Zoom keeping the cell's center anchored: t' = p0 - scale'⁻¹·R(-θ)·center. */
    function zoomCellTransform(cell: Cell, newScale: number): CellTransform {
      const b = shapeBounds(cell.shape);
      const cp = { x: b.x + b.w / 2, y: b.y + b.h / 2 };
      const p0 = pageToCanvas(cp, cell);
      const t = cell.transform;
      const c = Math.cos(t.rotation), s = Math.sin(t.rotation);
      return {
        x: p0.x - (cp.x * c + cp.y * s) / newScale,
        y: p0.y - (-cp.x * s + cp.y * c) / newScale,
        scale: newScale, rotation: t.rotation,
      };
    }
    function scheduleCellSave() {
      if (cellSaveTimer) clearTimeout(cellSaveTimer);
      cellSaveTimer = setTimeout(() => { cellSaveTimer = null; void editor.saveBook(); }, 500);
    }

    /** Commit (or discard) an in-flight cell drag; shared by pointerup and by
     *  a second finger taking over the gesture. */
    function finishCellDrag() {
      const s = surface();
      if (cellDrag) {
        if (cellDrag.kind === "newfreehand") {
          if (cellDrag.points.length >= 8) {
            const cell = makeCell(newCellId(), { kind: "freehand", points: cellDrag.points },
              { border: { ...defaultBorder(), width: cachedBorderWidth() } });
            const cells = [...editor.cellsOf(s.pageId), cell];
            editor.selectedCellId = cell.id;
            editor.setCells(s.pageId, cells);
          } else {
            editor.selectedCellId = null; // tap on empty = deselect
          }
          requestRerender();
        } else {
          void editor.saveBook(); // persist vector edits when a drag ends
        }
        if (vecBefore) {
          editor.commitVector(vecBefore.pageId, "cells", vecBefore,
            { cells: editor.cellsOf(vecBefore.pageId), objects: editor.objectsOf(vecBefore.pageId) });
          vecBefore = null;
        }
        cellDrag = null;
      }
    }

    /**
     * Cells-mode designer interaction (rotate handle → vertex → move/resize →
     * empty). Returns true when a cell gesture started. `emptyAction` decides
     * the no-hit case: "freehand" draws a new cell (mouse/pen), "none" leaves
     * the caller to pan (touch: a finger on empty space pans the view).
     */
    function beginCellsInteraction(e: PointerEvent, emptyAction: "freehand" | "none"): boolean {
      const s = surface();
      const p = pagePoint(e);
      // multi-use knob on the selected cell (§6.38f): checked before the
      // shape hit-test so it wins over move/resize. Plain drag = rotate the
      // SHAPE (horizontal) + grow/shrink it (radial); Alt-drag = the legacy
      // VIEW rotation; a 450ms hold without movement opens the outline popup.
      const selForRotate = selectedCellForGesture();
      if (selForRotate) {
        const hp = cellRotateHandlePos(selForRotate, view.scale);
        if (Math.hypot(hp.x - p.x, hp.y - p.y) <= 14 / view.scale) {
          const b = shapeBounds(selForRotate.shape);
          const cp = { x: b.x + b.w / 2, y: b.y + b.h / 2 };
          if (e.altKey) {
            cellRotate = {
              cellId: selForRotate.id, cp,
              angle0: Math.atan2(p.y - cp.y, p.x - cp.x),
              orig: { ...selForRotate.transform },
            };
            return true;
          }
          vecBefore = { pageId: s.pageId, ...editor.snapshotScene(s.pageId) };
          cellDrag = {
            kind: "knob", cellId: selForRotate.id, cp,
            angle0: Math.atan2(p.y - cp.y, p.x - cp.x),
            dist0: Math.max(1, Math.hypot(p.x - cp.x, p.y - cp.y)),
            origShape: JSON.parse(JSON.stringify(selForRotate.shape)) as Cell["shape"],
          };
          startKnobPress(e);
          requestRerender();
          return true;
        }
      }
      vecBefore = { pageId: s.pageId, ...editor.snapshotScene(s.pageId) };
      const cells = editor.cellsOf(s.pageId);
      const hit = hitTestCells(cells, p, view.scale, editor.selectedCellId);
      if (hit && hit.vertexIndex >= 0) {
        cellDrag = { kind: "vertex", cellId: hit.cellId, index: hit.vertexIndex };
        return true;
      }
      if (hit) {
        const cell = cells.find((c) => c.id === hit.cellId)!;
        editor.selectedCellId = cell.id;
        if (nearCellEdge(cell, p, view.scale) && (cell.shape.kind === "rect" || cell.shape.kind === "ellipse")) {
          // grab the corner OPPOSITE to the pointer as the fixed anchor
          const b = shapeBounds(cell.shape);
          const fx = p.x < b.x + b.w / 2 ? b.x + b.w : b.x;
          const fy = p.y < b.y + b.h / 2 ? b.y + b.h : b.y;
          cellDrag = { kind: "resize", cellId: cell.id, anchor: { x: fx, y: fy } };
        } else {
          cellDrag = { kind: "move", cellId: cell.id, start: p, orig: cell.shape };
        }
        requestRerender();
        return true;
      }
      // §6.38e: a grab on the SELECTED rect/ellipse's corner or edge resizes
      // even when the point sits exactly on the outline — pointInShape is
      // ambiguous at the boundary, and the visible corner handles are drawn
      // centred on it (without this, grabbing a corner spawned a stray
      // freehand cell instead of resizing)
      const selForEdge = selectedCellForGesture();
      if (selForEdge && (selForEdge.shape.kind === "rect" || selForEdge.shape.kind === "ellipse")
          && nearCellEdge(selForEdge, p, view.scale)) {
        const b = shapeBounds(selForEdge.shape);
        const fx = p.x < b.x + b.w / 2 ? b.x + b.w : b.x;
        const fy = p.y < b.y + b.h / 2 ? b.y + b.h : b.y;
        cellDrag = { kind: "resize", cellId: selForEdge.id, anchor: { x: fx, y: fy } };
        requestRerender();
        return true;
      }
      if (emptyAction === "freehand") {
        // empty spot: start a new freehand cell (points clamped to the page)
        cellDrag = { kind: "newfreehand", points: [clampPointToBox(p, contentBox)] };
        requestRerender();
      }
      return false;
    }

    /** Magic select tool (§6.37/§6.38): a click/tap selects the DRAWN INK
     *  under the pointer — the contiguous same-colour strokes, bridging small
     *  gaps (the house, not the panel) — and never paints. Returns true when
     *  the magic tool handled the pointer (touch taps must reach this before
     *  the finger-pans-the-view path, §6.37b). */
    const tryMagicSelect = (e: PointerEvent): boolean => {
      const s = surface();
      if (s.page.tool.id !== "core.magic") return false;
      // the cells designer and lettering own the pointer in their modes
      // (§6.38c): a wand click there must not block cell/object gestures
      if (editor.mode === "cells" || editor.mode === "letter") return false;
      const pm = pagePoint(e);
      clipboard.setCursorHint(pm);
      const m = floodSelect(s.page.grid, Math.floor(pm.x), Math.floor(pm.y));
      editor.selectionMask = m;
      editor.selectionShape = null;
      editor.selectionRect = null;
      requestRerender();
      notifyRef.current?.(m
        ? "ink selected — effects in the bar above"
        : "no ink under the pointer — click on a drawn line");
      return true;
    };

    const onDown = (e: PointerEvent) => {
      scheduleFrame();
      // user batch: bubble view swallows gestures — child move/resize,
      // balloon corner resize; nothing else does anything here
      const sB = surface();
      const bE0 = bEditIdRef.current && sB.kind === "page"
        ? editor.objectsOf(sB.pageId)
            .find((o) => o.id === bEditIdRef.current && o.kind === "balloon") as
            BalloonObject | undefined
        : undefined;
      if (bE0) {
        const sD = surface();
        if (sD.kind !== "page") return;
        const pD = pagePoint(e);
        const objsD = editor.objectsOf(sD.pageId);
        const chD = objsD.find(
          (o) => o.kind === "text" && o.parent && o.parent.id === bE0.id) as TextObject | undefined;
        const beforeD = editor.snapshotScene(sD.pageId);
        const cos = Math.cos(bE0.rotation), sin = Math.sin(bE0.rotation);
        if (chD && chD.parent) {
          const fr = textWorldFrame(chD, bE0);
          const lx = chD.parent.dx + chD.w / 2, ly = chD.parent.dy + chD.h / 2;
          const wx = fr.x + lx * cos - ly * sin, wy = fr.y + lx * sin + ly * cos;
          if (Math.hypot(pD.x - wx, pD.y - wy) <= 16 / view.scale) {
            bEditDrag.current = { kind: "childCorner", before: beforeD };
            return;
          }
          const rx = pD.x - fr.x, ry = pD.y - fr.y;
          const lxp = rx * cos + ry * sin, lyp = -rx * sin + ry * cos;
          if (Math.abs(lxp) <= chD.w / 2 && Math.abs(lyp) <= chD.h / 2) {
            bEditDrag.current = { kind: "child", before: beforeD };
            return;
          }
        }
        const cs = rotatedCorners(bE0);
        const ci = cs.findIndex((c) => Math.hypot(pD.x - c.x, pD.y - c.y) <= 16 / view.scale);
        if (ci >= 0) {
          bEditDrag.current = { kind: "balloonCorner", index: ci, before: beforeD };
          return;
        }
        return;
      }
      try { canvas.setPointerCapture(e.pointerId); } catch { /* synthetic */ }
      if (e.pointerType === "touch") {
        const lT = locOf(e.clientX, e.clientY);
        touches.set(e.pointerId, { x: lT.x, y: lT.y });
        const sel = selectedCellForGesture();
        if (touches.size === 2) {
          if (drawPointer !== null) { surface().page.endStroke(); drawPointer = null; }
          // a cell drag in flight yields to the two-finger gesture
          finishCellDrag();
          const [a, b] = [...touches.values()];
          if (sel) {
            cellPinch = {
              cellId: sel.id, dist: Math.hypot(a.x - b.x, a.y - b.y),
              angle0: Math.atan2(b.y - a.y, b.x - a.x),
              scale: sel.transform.scale, orig: { ...sel.transform },
              ox0: view.ox, oy0: view.oy, s0: view.scale,
            };
          } else {
            pinch = { dist: Math.hypot(a.x - b.x, a.y - b.y), scale: view.scale, cx: (a.x + b.x) / 2, cy: (a.y + b.y) / 2 };
          }
        } else if (touches.size === 1) {
          // the wand selects with a finger too (§6.37b) — before the
          // cell-move/pan gestures below claim the tap
          if (tryMagicSelect(e)) return;
          // §6.38h: a finger on a bubble grabs it in Letter mode; the touch
          // move path drags it like the mouse path does
          const sT = surface();
          if (sT.kind === "page") {
            const pk = pagePoint(e);
            const hitT = hitTestTopObjects(editor.objectsOf(sT.pageId), editor.selectedObjectId, pk, view.scale);
            if (hitT) {
              const oT = editor.objectsOf(sT.pageId).find((o) => o.id === hitT.id)!;
              editor.mode = "letter";
              editor.selectedObjectId = hitT.id;
              vecBefore = { pageId: sT.pageId, ...editor.snapshotScene(sT.pageId) };
              objDrag = hitT.part !== "body"
                ? { kind: hitT.part, id: hitT.id, index: hitT.index ?? 0, orig: JSON.parse(JSON.stringify(oT)) as TopObject }
                : { kind: "move", id: hitT.id, start: pk, orig: JSON.parse(JSON.stringify(oT)) as TopObject };
              requestRerender();
              return;
            }
          }
          // cells mode: a finger on a cell moves/resizes it (the designer
          // gestures are pointer-type agnostic); on empty space the finger pans
          const s = surface();
          const handled = s.kind === "page" && editor.mode === "cells"
            ? beginCellsInteraction(e, "none") : false;
          if (!handled) {
            const lP = locOf(e.clientX, e.clientY);
            panStart = { x: lP.x, y: lP.y, ox: view.ox, oy: view.oy };
          }
        }
        return; // fingers never draw
      }
      // §6.38f: alt+drag ON the selected cell's knob turns the cell VIEW —
      // the knob gesture must win over both alt-pan blocks below, so detect
      // the knob hit here and exempt it
      const sPre = surface();
      const selPre = sPre.kind === "page" && editor.mode === "cells"
        ? selectedCellForGesture() : null;
      let onKnob = false;
      if (selPre) {
        const pk = pagePoint(e);
        const hp = cellRotateHandlePos(selPre, view.scale);
        onKnob = Math.hypot(hp.x - pk.x, hp.y - pk.y) <= 14 / view.scale;
      }
      // cells mode + selected cell: alt-drag pans the CELL VIEW (not the page)
      const selCell = selectedCellForGesture();
      if (e.button === 0 && e.altKey && selCell && !onKnob) {
        const lC = locOf(e.clientX, e.clientY);
        cellPan = { cellId: selCell.id, x: lC.x, y: lC.y, orig: { ...selCell.transform }, ox0: view.ox, oy0: view.oy, s0: view.scale };
        return;
      }
      const wantPan = spaceDown || e.button === 1 || (e.button === 0 && e.altKey && !onKnob);
      if (wantPan) {
        const lP = locOf(e.clientX, e.clientY);
        panStart = { x: lP.x, y: lP.y, ox: view.ox, oy: view.oy };
        return;
      }

      // magic select tool (§6.37): the click turns the topmost shape under the
      // pointer into the selection perimeter — it never paints
      if (tryMagicSelect(e)) return;

      const s = surface();
      if (s.kind === "cell") {
        // drawing inside the cell canvas — the wand never paints there
        // (§6.37); in cells/letter modes its pointer falls through to the
        // mode's own gestures instead (§6.38c)
        if (s.page.tool.id === "core.magic") return;
        if (drawPointer === null) { drawPointer = e.pointerId; s.page.beginStroke(toSample(e)); }
        return;
      }
      // §6.38h: clicking a bubble in any mode jumps to Letter mode with the
      // gesture already in hand — no mode-button round trip; the letter
      // branch below picks the object up from here
      if (editor.mode !== "letter" && s.kind === "page") {
        const pk = pagePoint(e);
        if (hitTestTopObjects(editor.objectsOf(s.pageId), editor.selectedObjectId, pk, view.scale)) {
          editor.mode = "letter";
        }
      }
      // page surface
      if (editor.mode === "draw") {
        if (drawPointer === null) {
          const sample = toSample(e);
          // fill on a page is clipped to the cell containing the seed (user
          // request 2026-12-08): no cell under the click => whole page
          if (s.page.tool.renderer === "fill") {
            const cell = editor.cellsOf(s.pageId).find((c) => pointInShape(sample, c.shape));
            s.page.fillRegion = cell ? (x, y) => pointInShape({ x, y }, cell.shape) : null;
          }
          drawPointer = e.pointerId; s.page.beginStroke(sample);
        }
        return;
      }
      // select mode: rect selection for the clipboard (DESIGN §3.3)
      if (editor.mode === "select") {
        const p = pagePoint(e);
        selDrag = { start: p };
        editor.selectionShape = null; // rect drag replaces a magic selection
        editor.selectionRect = { x: p.x, y: p.y, w: 0, h: 0 };
        requestRerender();
        return;
      }
      // letter mode (M4): balloon/text manipulation — handles first, then bodies
      if (editor.mode === "letter") {
        const p = pagePoint(e);
        vecBefore = { pageId: s.pageId, ...editor.snapshotScene(s.pageId) };
        const objects = editor.objectsOf(s.pageId);
        const hit = hitTestTopObjects(objects, editor.selectedObjectId, p, view.scale);
        if (hit && hit.part !== "body") {
          const oP = objects.find((x) => x.id === hit.id)!;
          objDrag = { kind: hit.part, id: hit.id, index: hit.index ?? 0, orig: JSON.parse(JSON.stringify(oP)) as TopObject };
          return;
        }
        if (hit) {
          editor.selectedObjectId = hit.id;
          objLongPress.current = { x: e.clientX, y: e.clientY, t: performance.now(), id: hit.id };
          const o = objects.find((x) => x.id === hit.id)!;
          objDrag = { kind: "move", id: hit.id, start: p, orig: JSON.parse(JSON.stringify(o)) as TopObject };
          requestRerender();
          return;
        }
        editor.selectedObjectId = null;
        requestRerender();
        return;
      }
      // cells designer mode
      beginCellsInteraction(e, "freehand");
    };

    function applyCellPan(e: PointerEvent) {
      if (!cellPan) return;
      const s = surface();
      const cell = editor.cellsOf(s.pageId).find((c) => c.id === cellPan!.cellId);
      if (!cell) return;
      const lP = locOf(e.clientX, e.clientY);
      const d = { x: (lP.x - cellPan.x) / view.scale, y: (lP.y - cellPan.y) / view.scale };
      const next = panCellFrom(cell, cellPan.orig, d);
      setCellTransform(cellPan.cellId, next);
      keepOutlineFixed(cellPan.orig, next, cellPan.ox0, cellPan.oy0, cellPan.s0);
    }
    function applyCellPinch() {
      if (!cellPinch || touches.size < 2) return;
      const s = surface();
      const cell = editor.cellsOf(s.pageId).find((c) => c.id === cellPinch!.cellId);
      if (!cell) return;
      const [a, b] = [...touches.values()];
      const dist = Math.hypot(a.x - b.x, a.y - b.y);
      const ns = Math.max(0.05, Math.min(8, (cellPinch.scale * dist) / cellPinch.dist));
      const zoomed = zoomCellTransform({ ...cell, transform: cellPinch.orig }, ns);
      // twist: rotate the view about the cell center (seam-safe angle delta)
      let d = Math.atan2(b.y - a.y, b.x - a.x) - cellPinch.angle0;
      d = Math.atan2(Math.sin(d), Math.cos(d));
      const bt = shapeBounds(cell.shape);
      const next = d
        ? rotateCellView({ ...cell, transform: zoomed }, d, { x: bt.x + bt.w / 2, y: bt.y + bt.h / 2 })
        : zoomed;
      setCellTransform(cellPinch.cellId, next);
      keepOutlineFixed(cellPinch.orig, next, cellPinch.ox0, cellPinch.oy0, cellPinch.s0);
    }

    const onMove = (e: PointerEvent) => {
      scheduleFrame();
      const dM = bEditDrag.current;
      const sM0 = surface();
      const bEM = dM && sM0.kind === "page"
        ? editor.objectsOf(sM0.pageId)
            .find((o) => o.id === bEditIdRef.current && o.kind === "balloon") as
            BalloonObject | undefined
        : undefined;
      if (dM && bEM && sM0.kind === "page") {
        const pM = pagePoint(e);
        const objsM = editor.objectsOf(sM0.pageId);
        if (dM.kind === "balloonCorner") {
          const nb = resizeBalloonCorner(bEM, dM.index ?? 0, pM);
          editor.setObjects(sM0.pageId, objsM.map((o) => (o.id === nb.id ? nb : o)));
        } else {
          const chM = objsM.find(
            (o) => o.kind === "text" && o.parent && o.parent.id === bEM.id) as TextObject | undefined;
          if (chM && chM.parent) {
            const par0 = chM.parent;
            const cx = bEM.x + bEM.w / 2, cy = bEM.y + bEM.h / 2;
            const cos = Math.cos(bEM.rotation), sin = Math.sin(bEM.rotation);
            const rx = pM.x - cx, ry = pM.y - cy;
            const dx = rx * cos + ry * sin, dy = -rx * sin + ry * cos;
            if (dM.kind === "child") {
              editor.setObjects(sM0.pageId, objsM.map((o) => o.id === chM.id
                ? { ...chM, parent: { ...par0, dx, dy } } : o));
            } else {
              const fr = textWorldFrame(chM, bEM);
              const lx = (pM.x - fr.x) * cos + (pM.y - fr.y) * sin;
              const ly = -(pM.x - fr.x) * sin + (pM.y - fr.y) * cos;
              const w = Math.max(20, lx + chM.w / 2), h = Math.max(12, ly + chM.h / 2);
              editor.setObjects(sM0.pageId, objsM.map((o) => o.id === chM.id
                ? { ...chM, w, h } : o));
            }
          }
        }
        requestRerender();
        return;
      }
      if (objLongPress.current) {
        const ddx = e.clientX - objLongPress.current.x;
        const ddy = e.clientY - objLongPress.current.y;
        if (ddx * ddx + ddy * ddy > 100) objLongPress.current = null;
      }
      if (e.pointerType === "touch") {
        if (!touches.has(e.pointerId)) return;
        const lM = locOf(e.clientX, e.clientY);
        touches.set(e.pointerId, { x: lM.x, y: lM.y });
        // a bubble drag in flight applies to touch moves too (§6.38h)
        if (touches.size === 1 && objDrag) { applyObjDrag(e); return; }
        // a cell drag in flight applies to touch moves too (the designer
        // gestures are pointer-type agnostic)
        if (touches.size === 1 && cellDrag) { applyCellDrag(e); return; }
        if (touches.size === 1 && cellPan) { applyCellPan(e); return; }
        if (touches.size === 1 && panStart) {
          const lP = locOf(e.clientX, e.clientY);
          view.ox = panStart.ox + (lP.x - panStart.x);
          view.oy = panStart.oy + (lP.y - panStart.y);
          return;
        }
        if (touches.size === 2 && cellPinch) { applyCellPinch(); return; }
        if (touches.size === 2 && pinch) {
          applyPinch(e);
        }
        return;
      }
      if (cellRotate) {
        const s = surface();
        const cell = editor.cellsOf(s.pageId).find((c) => c.id === cellRotate!.cellId);
        if (!cell) return;
        const pt = pagePoint(e);
        let d = Math.atan2(pt.y - cellRotate.cp.y, pt.x - cellRotate.cp.x) - cellRotate.angle0;
        if (e.shiftKey) { const step = Math.PI / 12; d = Math.round(d / step) * step; } // 15° snap
        // always rotate from the gesture-start transform (no drift while dragging)
        setCellTransform(cellRotate.cellId,
          rotateCellView({ ...cell, transform: cellRotate.orig }, d, cellRotate.cp));
        return;
      }
      if (cellPan) { applyCellPan(e); return; }
      if (panStart) {
        const lP = locOf(e.clientX, e.clientY);
        view.ox = panStart.ox + (lP.x - panStart.x);
        view.oy = panStart.oy + (lP.y - panStart.y);
        return;
      }
      const s = surface();
      if (drawPointer === e.pointerId) {
        e.preventDefault();
        const raws: PointerEvent[] = typeof (e as PointerEvent & { getCoalescedEvents?: () => PointerEvent[] }).getCoalescedEvents === "function"
          ? (e as PointerEvent & { getCoalescedEvents: () => PointerEvent[] }).getCoalescedEvents()
          : [e];
        s.page.appendStroke((raws.length ? raws : [e]).map(toSample));
        return;
      }
      const p = pagePoint(e);
      clipboard.setCursorHint(p);
      if (selDrag) {
        editor.selectionRect = {
          x: Math.min(selDrag.start.x, p.x), y: Math.min(selDrag.start.y, p.y),
          w: Math.abs(p.x - selDrag.start.x), h: Math.abs(p.y - selDrag.start.y),
        };
        return;
      }
      if (objDrag) { applyObjDrag(e); return; }
      if (!cellDrag) return;
      applyCellDrag(e);
    };

    /** Apply an in-flight object drag (move/corner/rotate/anchor). Shared by
     *  the mouse and touch move paths (§6.38h — a finger on a bubble drags it
     *  like the mouse does). */
    function applyObjDrag(e: PointerEvent) {
      const drag = objDrag;
      if (!drag) return;
      const s2 = surface();
      const objects = editor.objectsOf(s2.pageId);
      const i = objects.findIndex((o) => o.id === drag.id);
      if (i < 0) return;
      const o = objects[i];
      const p = pagePoint(e);
      if (drag.kind === "move") {
        if (o.kind === "text" && o.parent) {
          // §6.38i: a child of a bubble drags in the bubble's local frame
          const b = objects.find((x) => x.id === o.parent!.id);
          if (b?.kind === "balloon") {
            const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
            const cos = Math.cos(-b.rotation), sin = Math.sin(-b.rotation);
            objects[i] = {
              ...o,
              parent: {
                ...o.parent,
                dx: (p.x - cx) * cos - (p.y - cy) * sin,
                dy: (p.x - cx) * sin + (p.y - cy) * cos,
              },
            };
            editor.setObjects(s2.pageId, objects);
            return;
          }
        }
        const dx = p.x - drag.start.x, dy = p.y - drag.start.y;
        objects[i] = { ...o, x: drag.orig.x + dx, y: drag.orig.y + dy };
        editor.setObjects(s2.pageId, objects);
      } else if (drag.kind === "corner" && o.kind === "balloon") {
        const next = resizeBalloonCorner(o, drag.index, p);
        // §6.38h/round-6: scale lettering by the AREA ratio (geometric mean of
        // the width and height ratios) so non-proportional resizes stay sane;
        // the auto-fit shrinker then trims anything that still overflows
        const fw = drag.orig.w > 1e-9 ? next.w / drag.orig.w : 1;
        const fh = drag.orig.h > 1e-9 ? next.h / drag.orig.h : 1;
        const f = Math.sqrt(fw * fh);
        const fs = drag.orig.kind === "balloon" ? drag.orig.text?.fontSize : undefined;
        if (fs !== undefined) {
          next.text = { ...next.text, fontSize: Math.max(6, Math.min(200, fs * f)) };
        }
        // §6.38i/round-6: child text objects scale with the bubble — offset,
        // font AND box (a stale box re-wraps text against the wrong width)
        const out = objects.map((o2) =>
          o2.kind === "text" && o2.parent && o2.parent.id === drag.id
            ? clampTextInsideBubble({
                ...o2,
                w: Math.max(20, o2.w * f),
                h: Math.max(12, o2.h * f),
                parent: { ...o2.parent, dx: o2.parent.dx * f, dy: o2.parent.dy * f },
                text: { ...o2.text, fontSize: Math.max(6, Math.min(200, o2.text.fontSize * f)) },
              } as TextObject, next)
            : o2,
        );
        const k = out.findIndex((x) => x.id === drag.id);
        if (k >= 0) out[k] = next;
        editor.setObjects(s2.pageId, out);
      } else if (drag.kind === "rotate" && o.kind === "balloon") {
        objects[i] = rotateBalloonTo(o, p);
        editor.setObjects(s2.pageId, objects);
      } else if (drag.kind === "anchor" && o.kind === "balloon" && o.tail) {
        objects[i] = { ...o, tail: { ...o.tail, anchor: p } };
        editor.setObjects(s2.pageId, objects);
      }
    }

    /** Apply an in-flight cell drag (move/resize/vertex/newfreehand). Shared
     *  by the mouse/pen path and the touch path (§6.31: touch must move cells). */
    function applyCellDrag(e: PointerEvent) {
      const drag = cellDrag; // const capture: narrows the union for the body
      if (!drag) return;
      const s = surface();
      const p = pagePoint(e);
      const cells = editor.cellsOf(s.pageId);
      const dragCellId = drag.kind !== "newfreehand" ? drag.cellId : "";
      const idx = cells.findIndex((c) => c.id === dragCellId);
      if (drag.kind === "move" && idx >= 0) {
        const dx = p.x - drag.start.x, dy = p.y - drag.start.y;
        // page-bound: the shape translates but never leaves the content area
        const moved: Cell["shape"] = { ...drag.orig, points: drag.orig.points.map((q) => ({ x: q.x + dx, y: q.y + dy })) };
        cells[idx] = { ...cells[idx], shape: clampShapeToBox(moved, contentBox) };
        editor.setCells(s.pageId, cells);
      } else if (drag.kind === "resize" && idx >= 0) {
        const cell = cells[idx];
        // page-bound: resize stops at the margins (both corners clamped)
        cells[idx] = { ...cell, shape: withResizedBox(cell.shape, clampPointToBox(drag.anchor, contentBox), clampPointToBox(p, contentBox)) };
        editor.setCells(s.pageId, cells);
      } else if (drag.kind === "vertex" && idx >= 0) {
        cells[idx] = { ...cells[idx], shape: withMovedVertex(cells[idx].shape, drag.index, clampPointToBox(p, contentBox)) };
        editor.setCells(s.pageId, cells);
      } else if (drag.kind === "knob" && idx >= 0) {
        // §6.38f multi-use knob: horizontal drag rotates the shape, radial
        // drag grows/shrinks it; both apply from the gesture-start shape
        // (no drift). Shift snaps the rotation to 15°. A hold under 10px is
        // a long-press (popup), never a gesture.
        if (knobPress) {
          if (Math.hypot(e.clientX - knobPress.x, e.clientY - knobPress.y) <= 10) return;
          clearKnobPress();
        }
        let d = Math.atan2(p.y - drag.cp.y, p.x - drag.cp.x) - drag.angle0;
        if (e.shiftKey) { const step = Math.PI / 12; d = Math.round(d / step) * step; }
        const f = Math.max(0.1, Math.min(10,
          Math.hypot(p.x - drag.cp.x, p.y - drag.cp.y) / drag.dist0));
        cells[idx] = {
          ...cells[idx],
          shape: scaleCellShape(rotateCellShape(drag.origShape, d, drag.cp), f, drag.cp),
        };
        editor.setCells(s.pageId, cells);
      } else if (drag.kind === "newfreehand") {
        const last = drag.points[drag.points.length - 1];
        if (Math.hypot(p.x - last.x, p.y - last.y) > 6 / view.scale) drag.points.push(clampPointToBox(p, contentBox));
      }
    }

    function applyPinch(_e: PointerEvent) {
      if (!pinch) return;
      const [a, b] = [...touches.values()];
      const dist = Math.hypot(a.x - b.x, a.y - b.y);
      const cx = (a.x + b.x) / 2, cy = (a.y + b.y) / 2;
      const ns = Math.max(0.05, Math.min(8, (pinch.scale * dist) / pinch.dist));
      // touches are canvas-local (BUG-01) — no rect subtraction
      const wx = (cx - view.ox) / view.scale, wy = (cy - view.oy) / view.scale;
      view.scale = ns;
      view.ox = cx - wx * ns;
      view.oy = cy - wy * ns;
    }

    const onUp = (e: PointerEvent) => {
      scheduleFrame();
      if (bEditDrag.current) {
        const dU = bEditDrag.current;
        bEditDrag.current = null;
        const sU = surface();
        if (sU.kind === "page") {
          const objsU = editor.objectsOf(sU.pageId);
          const cl = objsU.map((o) => {
            if (o.kind !== "text" || !o.parent) return o;
            const par = objsU.find((x) => x.id === o.parent!.id);
            return par?.kind === "balloon" ? clampTextInsideBubble(o, par) : o;
          });
          editor.setObjects(sU.pageId, cl);
          editor.commitVector(sU.pageId, "objects", dU.before as never,
            { cells: editor.cellsOf(sU.pageId), objects: editor.objectsOf(sU.pageId) });
          void editor.saveBook();
        }
        requestRerender();
        return;
      }
      if (objLongPress.current) {
        const d0 = objLongPress.current;
        objLongPress.current = null;
        if (performance.now() - d0.t > 450) {
          const sL = surface();
          const oL = sL.kind === "page"
            ? editor.objectsOf(sL.pageId).find((o) => o.id === d0.id) : undefined;
          const parL = oL?.kind === "text" && oL.parent
            ? editor.objectsOf(sL.pageId).find((o) => o.id === oL.parent!.id) : oL;
          if (parL?.kind === "balloon") onBubbleEdit?.(parL.id);
          else onTextProps?.();
        }
      }
      const wasCellGesture = !!(cellPan || cellPinch);
      touches.delete(e.pointerId);
      if (touches.size < 2) pinch = null;
      if (touches.size === 1 && !wasCellGesture) {
        const [t] = [...touches.values()];
        panStart = { x: t.x, y: t.y, ox: view.ox, oy: view.oy };
      }
      if (touches.size === 0 && e.pointerType === "touch") panStart = null;
      if (e.pointerId === drawPointer) { surface().page.endStroke(); drawPointer = null; }
      if (panStart && e.pointerType !== "touch" && e.buttons === 0) panStart = null;
      if (wasCellGesture && touches.size === 0) {
        // gesture fully ended: persist the new cell transform
        cellPan = null; cellPinch = null;
        scheduleCellSave();
      }
      if (cellRotate) { cellRotate = null; scheduleCellSave(); }
      clearKnobPress();

      if (objDrag) {
        const kindUp = objDrag.kind;
        const idUp = objDrag.id;
        objDrag = null;
        // §6.38i: dropping a text into / out of a bubble re-parents it
        if (kindUp === "move") {
          const sUp = surface();
          const objsUp = editor.objectsOf(sUp.pageId);
          const syncedUp = syncTextParent(objsUp, idUp);
          // user batch: a child that stays in the bubble ends locked inside it
          const clampedUp = syncedUp.map((o2) => {
            if (o2.kind !== "text" || !o2.parent) return o2;
            const par = syncedUp.find((x) => x.id === o2.parent!.id);
            return par?.kind === "balloon" ? clampTextInsideBubble(o2, par) : o2;
          });
          editor.setObjects(sUp.pageId, clampedUp);
        }
        void editor.saveBook();
        if (vecBefore) {
          editor.commitVector(vecBefore.pageId, "objects", vecBefore,
            { cells: editor.cellsOf(vecBefore.pageId), objects: editor.objectsOf(vecBefore.pageId) });
          vecBefore = null;
        }
        requestRerender();
      }
      if (selDrag) {
        selDrag = null;
        const sel = editor.selectionRect;
        if (sel && (sel.w < 4 || sel.h < 4)) editor.selectionRect = null; // tap clears
        requestRerender();
      }
      finishCellDrag();
    };

    const onDblClick = async (e: MouseEvent) => {
      const s = surface();
      if (s.kind !== "page") return;
      const lD = locOf(e.clientX, e.clientY);
      const p = screenToPage(view, lD.x, lD.y);
      if (editor.mode === "letter") {
        const hit = hitTestTopObjects(editor.objectsOf(s.pageId), editor.selectedObjectId, p, view.scale);
        if (hit && hit.part === "body") {
          editor.selectedObjectId = hit.id;
          // user batch: dblclick on a bubble (or its caption) opens the
          // bubble-edit view; free text still opens the inline editor
          const oD = editor.objectsOf(s.pageId).find((o) => o.id === hit.id);
          if (bEditIdRef.current) {
            // inside the bubble view a dblclick edits the lettering in place
            openTextEdit(hit.id);
          } else if (oD?.kind === "balloon") {
            // balloon body opens the bubble-edit view; captions and free
            // text keep the inline editor
            onBubbleEdit?.(oD.id);
          } else {
            openTextEdit(hit.id);
          }
        }
        requestRerender();
        return;
      }
      if (editor.mode !== "cells") return;
      const hit = hitTestCells(editor.cellsOf(s.pageId), p, view.scale, null);
      if (hit) await editor.openCellCanvas(s.pageId, hit.cellId);
      requestRerender();
    };

    /** Open the inline lettering editor over a balloon/text object. */
    function openTextEdit(id: string) {
      const o = editor.objectsOf(surface().pageId).find((x) => x.id === id);
      if (!o) return;
      // BUG-14: a parented text's o.x/o.y are stale — place the textarea at
      // its world frame (the bubble's rotated frame), not the raw coords
      const objs = editor.objectsOf(surface().pageId);
      const par = o.kind === "text" && o.parent ? objs.find((x) => x.id === o.parent!.id) : undefined;
      const fr = o.kind === "text" && o.parent && par?.kind === "balloon"
        ? textWorldFrame(o, par) : null;
      const wx = fr ? fr.x - o.w / 2 : o.x;
      const wy = fr ? fr.y - o.h / 2 : o.y;
      setTextEdit({
        id, value: o.text.content,
        left: view.ox + wx * view.scale,
        top: view.oy + wy * view.scale,
        width: Math.max(140, o.w * view.scale),
      });
    }

    const onWheel = (e: WheelEvent) => {
      e.preventDefault();
      const factor = Math.exp(-e.deltaY * 0.0015);
      // cells mode + selected cell: alt-wheel zooms the CELL VIEW
      const sel = selectedCellForGesture();
      if (sel && e.altKey) {
        const orig = { ...sel.transform };
        const ns = Math.max(0.05, Math.min(8, sel.transform.scale * factor));
        const next = zoomCellTransform(sel, ns);
        setCellTransform(sel.id, next);
        // cell-canvas view: keep the clip outline fixed while the drawing zooms
        keepOutlineFixed(orig, next, view.ox, view.oy, view.scale);
        scheduleCellSave();
        return;
      }
      const ns = Math.max(0.05, Math.min(8, view.scale * factor));
      const lW = locOf(e.clientX, e.clientY);
      const wx = (lW.x - view.ox) / view.scale;
      const wy = (lW.y - view.oy) / view.scale;
      view.scale = ns;
      view.ox = lW.x - wx * ns;
      view.oy = lW.y - wy * ns;
      notifyView();
    };

    canvas.addEventListener("pointerdown", onDown, { passive: false });
    canvas.addEventListener("pointermove", onMove, { passive: false });
    for (const up of ["pointerup", "pointercancel"] as const) canvas.addEventListener(up, onUp);
    canvas.addEventListener("dblclick", onDblClick);
    canvas.addEventListener("wheel", onWheel, { passive: false });

    // expose for E2E (documented in dev quickstart)
    (window as any).__gpen = {
      editor, view, drawFrame: drawOnce, rasters, viewReset,
      /** flush persistence now (debounced saves otherwise) — e2e determinism */
      saveNow: () => editor.saveAll(),
      /** BUG-07/PERF-02: drawOnce invocation counter (idle-frame assertions) */
      frameCount: () => frames,
      exportPagePngBytes: (pageId?: string) => exportPagePngBytes(editor, pageId ?? editor.activePageId),
      exportBookCbzBytes: () => exportBookCbzBytes(editor),
      exportBookPdfBytes: (dpi?: number) => exportBookPdfBytes(editor, { dpi }),
      exportBookWebtoonBytes: () => exportBookWebtoonBytes(editor),
      forceFullRedraw: (docId: string) => fullyBlitted.delete(docId ?? editor.activeDocId),
      // §6.38f e2e: seed/read the custom-cell template library
      listTemplates: () => new CellTemplateStore(editor.store).list(),
      saveTemplate: (t: CellTemplate) => new CellTemplateStore(editor.store).save(t),
      screenToPage: (sx: number, sy: number) => screenToPage(view, sx, sy),
      floodSelect: (g: TileGrid, x: number, y: number) => floodSelect(g, x, y),
      /** page-space position of the selected cell's rotate handle (cells mode) */
      cellRotateHandle: () => {
        const s = surface();
        if (s.kind !== "page" || !editor.selectedCellId) return null;
        const c = editor.cellsOf(s.pageId).find((x) => x.id === editor.selectedCellId);
        return c ? cellRotateHandlePos(c, view.scale) : null;
      },
    };

    return () => {
      running = false;
      scheduleRef.current = null;
      cancelAnimationFrame(raf);
      if (antsTimer !== null) { clearTimeout(antsTimer); antsTimer = null; }
      unsubView();
      unsubSurface();
      // BUG-16: flush a pending cell-view saveBook instead of dropping it
      if (cellSaveTimer) { clearTimeout(cellSaveTimer); void editor.saveBook(); }
      ro.disconnect();
      unsubRot();
      document.removeEventListener("visibilitychange", onVis);
      removeEventListener("keydown", onKeyDown);
      removeEventListener("keyup", onKeyUp);
      removeEventListener("blur", onBlur);
      canvas.removeEventListener("pointerdown", onDown);
      canvas.removeEventListener("pointermove", onMove);
      for (const up of ["pointerup", "pointercancel"] as const) canvas.removeEventListener(up, onUp);
      canvas.removeEventListener("dblclick", onDblClick);
      canvas.removeEventListener("wheel", onWheel);
      delete (window as any).__gpen;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [editor]); // NOTE: not `version` — the frame loop reads all scene state
  // live from `editor` every tick; re-running this effect would throw away the
  // warm raster cache (and force disk reloads) on every selection/mode/surface
  // change. React chrome re-renders via the version prop elsewhere.

  return (
    <div id="canvasWrap" ref={wrapRef}>
      <canvas id="view" ref={canvasRef} role="img" aria-label="Drawing canvas" />
      {textEdit && (
        <textarea
          autoFocus
          data-text-edit
          value={textEdit.value}
          onChange={(e) => setTextEdit({ ...textEdit, value: e.target.value })}
          onBlur={() => commitTextEdit(textEdit.value)}
          onKeyDown={(e) => {
            e.stopPropagation(); // don't let editor shortcuts fire while typing
            if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); commitTextEdit(textEdit.value); }
            if (e.key === "Escape") { e.preventDefault(); setTextEdit(null); }
          }}
          style={{
            position: "absolute", left: textEdit.left, top: textEdit.top,
            width: textEdit.width, minHeight: 44, font: "16px sans-serif",
            background: "#fff", color: "#111", border: "2px solid #3a86ff",
            borderRadius: 4, padding: 4, zIndex: 10, resize: "vertical",
          }}
        />
      )}
    </div>
  );
}

// keep TS aware these are used by helpers above
void pointInShape;
