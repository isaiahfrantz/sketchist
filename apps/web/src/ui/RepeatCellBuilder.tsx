/**
 * RepeatCellBuilder (DESIGN §3.1 segment-stamp builder): draw ONE segment in
 * a small window, pick a shape (rect / ellipse / polygon), set how many times
 * the segment repeats (tiles per edge for rect/polygon, curve repeats around
 * for ellipse/circle), and stamp it onto the page as a real cell. Recipes can
 * be saved to / reloaded from the custom cell-template library
 * (engine CellTemplateStore, library-wide like user templates).
 */
import { useCallback, useEffect, useRef, useState } from "react";
import {
  buildRepeatCell, newCellId, makeCell, clampShapeToBox, pageContentBounds,
  shapeBounds, fitShapeToBox,
  CellTemplateStore, type CellTemplate, type Pt, type RepeatCellKind, type RepeatCellSpec,
} from "@gutterpen/engine";
import { PAGE_W, PAGE_H, type BookEditor } from "../lib/editor";

const KINDS: { id: RepeatCellKind; label: string }[] = [
  { id: "rect", label: "▭ Rect" },
  { id: "ellipse", label: "◯ Ellipse" },
  { id: "polygon", label: "⬡ Polygon" },
];

export function RepeatCellBuilder({ editor, onClose, onCreated, replaceCellId = null }: {
  editor: BookEditor;
  onClose(): void;
  onCreated(): void;
  /** §6.38f: when set, Create replaces this cell's outline instead of adding
   *  a new cell (the cell-outline popup's "Draw new…" flow) */
  replaceCellId?: string | null;
}) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  // §6.34: a normal sketch area — every stroke is independent; the segment
  // used for the cell is the latest stroke (earlier strokes stay as faint
  // history). No connector is ever drawn between strokes.
  const [strokes, setStrokes] = useState<Pt[][]>([]);
  const drawing = strokes.length ? strokes[strokes.length - 1] : [];
  const [kind, setKind] = useState<RepeatCellKind>("rect");
  const [repeats, setRepeats] = useState(3);
  const [sides, setSides] = useState(6);
  // §6.38d: rect tiling scope — all four edges (§6.34 default) or the top
  // edge only (the segment laid end to end, no wrap)
  const [edges, setEdges] = useState<1 | 4>(4);
  const [w, setW] = useState(600);
  const [h, setH] = useState(400);
  const [rot, setRot] = useState(0);
  const [templates, setTemplates] = useState<CellTemplate[]>([]);
  const [tplName, setTplName] = useState("");
  const [msg, setMsg] = useState("");

  const spec: RepeatCellSpec = { kind, segment: drawing, repeats, sides, w, h, rot, edges };
  const shape = drawing.length >= 2 ? buildRepeatCell(spec) : null;

  const refreshTemplates = useCallback(async () => {
    setTemplates(await new CellTemplateStore(editor.store).list());
  }, [editor]);
  useEffect(() => { void refreshTemplates(); }, [refreshTemplates]);

  // ---------- segment drawing window ----------
  // 1.5× the original 260×120 window (user request 2026-12-08)
  const CW = 390, CH = 180;
  /** pen-down gate: moves without a pressed button must not draw (pen lift) */
  const penDown = useRef(false);
  const drawCanvas = useCallback(() => {
    const c = canvasRef.current;
    if (!c) return;
    const dpr = window.devicePixelRatio || 1;
    if (c.width !== CW * dpr) { c.width = CW * dpr; c.height = CH * dpr; }
    const ctx = c.getContext("2d")!;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, CW, CH);
    ctx.fillStyle = "#f4f1ea";
    ctx.fillRect(0, 0, CW, CH);
    if (!strokes.length) {
      ctx.fillStyle = "#7d8694";
      ctx.font = "12px monospace";
      ctx.fillText("draw a line/curve here…", 12, CH / 2);
    }
    ctx.lineWidth = 2;
    ctx.lineJoin = "round";
    strokes.forEach((st, si) => {
      if (st.length < 2) return;
      // latest stroke = the segment (full ink); earlier strokes stay faint
      ctx.strokeStyle = si === strokes.length - 1 ? "#101216" : "rgba(16,18,22,.35)";
      ctx.beginPath();
      ctx.moveTo(st[0].x, st[0].y);
      for (const p of st.slice(1)) ctx.lineTo(p.x, p.y);
      ctx.stroke();
    });
  }, [strokes]);
  useEffect(drawCanvas, [drawCanvas]);

  const segPoint = (e: React.PointerEvent): Pt => {
    const r = canvasRef.current!.getBoundingClientRect();
    return {
      x: Math.max(0, Math.min(CW, e.clientX - r.left)),
      y: Math.max(0, Math.min(CH, e.clientY - r.top)),
    };
  };

  // ---------- preview (shape scaled into a 260×160 box) ----------
  const previewRef = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const c = previewRef.current;
    if (!c || !shape) return;
    const dpr = window.devicePixelRatio || 1;
    if (c.width !== 260 * dpr) { c.width = 260 * dpr; c.height = 160 * dpr; }
    const ctx = c.getContext("2d")!;
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
    ctx.clearRect(0, 0, 260, 160);
    ctx.fillStyle = "#101216";
    ctx.fillRect(0, 0, 260, 160);
    const pts = shape.points;
    if (!pts.length) return;
    let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
    for (const p of pts) { x0 = Math.min(x0, p.x); y0 = Math.min(y0, p.y); x1 = Math.max(x1, p.x); y1 = Math.max(y1, p.y); }
    const s = Math.min(240 / Math.max(1, x1 - x0), 140 / Math.max(1, y1 - y0));
    ctx.strokeStyle = "#8ab4ff";
    ctx.lineWidth = 1.5;
    ctx.beginPath();
    pts.forEach((p, i) => {
      const x = 10 + (p.x - x0) * s + (240 - (x1 - x0) * s) / 2;
      const y = 10 + (p.y - y0) * s + (140 - (y1 - y0) * s) / 2;
      if (i) ctx.lineTo(x, y); else ctx.moveTo(x, y);
    });
    ctx.closePath();
    ctx.stroke();
  }, [shape]);

  // ---------- actions ----------
  const create = async () => {
    if (!shape) return;
    const s = editor.surface;
    if (s.kind !== "page") return;
    const before = editor.snapshotScene(s.pageId);
    if (replaceCellId) {
      // §6.38f replace mode: the sketched segment takes over the outline of
      // the cell that was selected when "Draw new…" was pressed
      const cells = editor.cellsOf(s.pageId);
      const i = cells.findIndex((c) => c.id === replaceCellId);
      if (i >= 0) {
        cells[i] = { ...cells[i], shape: fitShapeToBox(shape, shapeBounds(cells[i].shape)) };
        editor.setCells(s.pageId, cells);
      }
    } else {
      // stamp centered on the page content area, clamped to the margins
      const box = pageContentBounds(PAGE_W, PAGE_H);
      const placed: typeof shape = {
        ...shape,
        points: shape.points.map((p) => ({ x: p.x + box.x + (box.w - w) / 2, y: p.y + box.y + (box.h - h) / 2 })),
      };
      const cell = makeCell(newCellId(), clampShapeToBox(placed, box));
      editor.setCells(s.pageId, [...editor.cellsOf(s.pageId), cell]);
      editor.selectedCellId = cell.id;
    }
    editor.commitVector(s.pageId, "cells", before,
      { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
    await editor.saveBook();
    onCreated();
    onClose();
  };

  const saveTemplate = async () => {
    if (!drawing.length || !tplName.trim()) return;
    const t: CellTemplate = {
      id: `ctpl-${Date.now().toString(36)}`,
      name: tplName.trim(),
      spec: JSON.parse(JSON.stringify(spec)),
      createdAt: new Date().toISOString(),
    };
    await new CellTemplateStore(editor.store).save(t);
    setTplName("");
    setMsg(`saved template: ${t.name}`);
    await refreshTemplates();
  };

  const loadTemplate = (t: CellTemplate) => {
    setKind(t.spec.kind);
    setRepeats(t.spec.repeats);
    setSides(t.spec.sides ?? 6);
    setEdges(t.spec.edges ?? 4);
    setW(t.spec.w); setH(t.spec.h);
    setStrokes(t.spec.segment && t.spec.segment.length ? [t.spec.segment] : []);
    setMsg(`loaded: ${t.name}`);
  };

  const removeTemplate = async (id: string) => {
    await new CellTemplateStore(editor.store).remove(id);
    await refreshTemplates();
  };

  return (
    <div className="modal-back" onClick={onClose}>
      <div className="modal" role="dialog" aria-modal="true" aria-label="Custom cell"
        onClick={(e) => e.stopPropagation()} style={{ maxWidth: 760 }}>
        <h2>Custom cell</h2>
        <div style={{ display: "flex", gap: 16, flexWrap: "wrap" }}>
          <div>
            <div style={{ color: "#7d8694", fontSize: 11, marginBottom: 4 }}>1 · Draw the segment</div>
            <canvas ref={canvasRef} data-segment-canvas data-stroke-count={strokes.length}
              style={{ width: CW, height: CH, borderRadius: 6, cursor: "crosshair", touchAction: "none", display: "block" }}
              onPointerDown={(e) => {
                (e.target as HTMLCanvasElement).setPointerCapture(e.pointerId);
                penDown.current = true;
                // a new press starts a new stroke — no connector between them
                setStrokes((s) => [...s, [segPoint(e)]]);
              }}
              onPointerMove={(e) => {
                if (!penDown.current) return;
                setStrokes((s) => {
                  if (!s.length) return s;
                  const cur = s[s.length - 1];
                  const p = segPoint(e);
                  const last = cur[cur.length - 1];
                  if (Math.hypot(p.x - last.x, p.y - last.y) <= 2) return s;
                  return [...s.slice(0, -1), [...cur, p]];
                });
              }}
              onPointerUp={() => { penDown.current = false; }}
              onPointerCancel={() => { penDown.current = false; }}
            />
            <button data-segment-clear style={{ marginTop: 6 }} onClick={() => setStrokes([])}>Clear segment</button>
          </div>
          <div>
            <div style={{ color: "#7d8694", fontSize: 11, marginBottom: 4 }}>2 · Preview</div>
            <canvas ref={previewRef} data-cell-preview
              style={{ width: 260, height: 160, borderRadius: 6, display: "block" }} />
          </div>
        </div>
        <div className="row" style={{ flexWrap: "wrap" }}>
          <span style={{ color: "#7d8694", fontSize: 11 }}>3 · Shape</span>
          {KINDS.map((k) => (
            <button key={k.id} data-kind={k.id} className={kind === k.id ? "active" : ""}
              onClick={() => setKind(k.id)}>{k.label}</button>
          ))}
          {kind === "polygon" && (
            <label>sides
              <input type="number" data-sides min={3} max={24} value={sides}
                onChange={(e) => setSides(Math.max(3, Math.min(24, Number(e.target.value) || 3)))} />
            </label>
          )}
          {kind === "rect" && (
            <label title="Where the segment is tiled (§6.38d)">edges
              <select data-seg-edges value={edges}
                onChange={(e) => setEdges(Number(e.target.value) === 1 ? 1 : 4)}>
                <option value={4}>all four</option>
                <option value={1}>top only</option>
              </select>
            </label>
          )}
          <label title="Advanced: rotate the built cell clockwise">rotation
            <select data-seg-rot value={rot} onChange={(e) => setRot(Number(e.target.value))}>
              <option value={0}>0°</option>
              <option value={90}>90° CW</option>
              <option value={180}>180°</option>
              <option value={270}>270° CW</option>
            </select>
          </label>
        </div>
        <div className="row" style={{ flexWrap: "wrap" }}>
          <label>repeat ×
            <input type="number" data-repeats min={1} max={32} value={repeats}
              onChange={(e) => setRepeats(Math.max(1, Math.min(32, Number(e.target.value) || 1)))} />
          </label>
          <span style={{ color: "#7d8694", fontSize: 11 }}>
            {kind === "rect" ? "tiles across the long/short sides"
              : kind === "ellipse" ? "times the curve repeats around"
                : "tiles along each side"}
          </span>
          <label>w <input type="number" data-w min={8} value={w} onChange={(e) => setW(Math.max(8, Number(e.target.value) || 8))} /></label>
          <label>h <input type="number" data-h min={8} value={h} onChange={(e) => setH(Math.max(8, Number(e.target.value) || 8))} /></label>
        </div>
        <div className="row spread" style={{ marginTop: 14 }}>
          <span data-builder-msg style={{ color: "#7d8694" }}>{msg || (drawing.length >= 2 ? `${shape?.points.length ?? 0} points` : "draw a segment to enable")}</span>
          <span className="row" style={{ marginTop: 0 }}>
            <button onClick={onClose}>Cancel</button>
            <button className="active" data-create-cell disabled={!shape} onClick={() => void create()}>＋ Create cell</button>
          </span>
        </div>
        <div style={{ marginTop: 14, borderTop: "1px solid #262b33", paddingTop: 10 }}>
          <div style={{ color: "#7d8694", fontSize: 11, marginBottom: 6 }}>Custom cell templates</div>
          <div className="row" style={{ marginTop: 0, flexWrap: "wrap" }}>
            <input type="text" data-template-name placeholder="Template name" value={tplName}
              onChange={(e) => setTplName(e.target.value)} />
            <button data-save-template disabled={!drawing.length || !tplName.trim()} onClick={() => void saveTemplate()}>Save current…</button>
          </div>
          <div data-cell-templates style={{ marginTop: 8 }}>
            {templates.map((t) => (
              <div key={t.id} style={{ display: "flex", gap: 6, alignItems: "center" }}>
                <button data-template={t.id} onClick={() => loadTemplate(t)} title={`Load ${t.name}`}>
                  {t.name} · {t.spec.kind} ×{t.spec.repeats}
                </button>
                <button data-template-delete={t.id} aria-label={`Delete ${t.name}`}
                  onClick={() => void removeTemplate(t.id)} style={{ color: "#e0645c" }}>✕</button>
              </div>
            ))}
            {!templates.length && <span style={{ color: "#7d8694", fontSize: 11 }}>none saved yet</span>}
          </div>
        </div>
      </div>
    </div>
  );
}