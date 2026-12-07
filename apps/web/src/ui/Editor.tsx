/** Editor route (#/b/<id>): topbar + page thumbnails + drawings menu + toolbar. */
import { useCallback, useEffect, useRef, useState } from "react";
import { CORE_PACK, PagePersistence, type Cell } from "@gutterpen/engine";
import { PAGE_W, PAGE_H, pageLabel, type BookEditor } from "../lib/editor";
import { CanvasView } from "./CanvasView";
import { TemplatePickerGrid } from "./Bookshelf";

export function Editor({ editor, onExit }: { editor: BookEditor; onExit(): void }) {
  const [version, setVersion] = useState(0);
  const [status, setStatus] = useState("idle");
  const [tool, setTool] = useState("core.pen");
  const [showTemplates, setShowTemplates] = useState(false);
  const bump = useCallback(() => setVersion((v) => v + 1), []);

  // engine → chrome status
  useEffect(() => {
    (editor.hooks as { onStatus?(s: string): void }).onStatus = (s: string) => setStatus(s);
  }, [editor]);

  const s = editor.surface;
  const cells = editor.cellsOf(s.pageId);

  // keyboard: tools, undo/redo, Delete in cells mode
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      if ((e.target as HTMLElement)?.tagName === "INPUT") return;
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "z") {
        e.preventDefault();
        if (e.shiftKey) editor.surface.page.redo(); else editor.surface.page.undo();
      } else if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "y") {
        e.preventDefault(); editor.surface.page.redo();
      } else if (e.key >= "1" && e.key <= "9" && editor.mode === "draw") {
        const spec = CORE_PACK[Number(e.key) - 1];
        if (spec) pickTool(spec.id);
      } else if ((e.key === "Delete" || e.key === "Backspace") && editor.mode === "cells" && editor.selectedCellId) {
        removeSelected();
      } else if (e.key === "Escape") {
        if (s.kind === "cell") { void editor.openPage(s.pageId).then(bump); }
        else { editor.selectedCellId = null; bump(); }
      } else if (e.key.toLowerCase() === "c" && !e.ctrlKey && !e.metaKey) {
        editor.mode = editor.mode === "cells" ? "draw" : "cells"; bump();
      }
    };
    addEventListener("keydown", onKey);
    return () => removeEventListener("keydown", onKey);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [editor, version]);

  function pickTool(id: string) {
    editor.surface.page.setTool(id);
    setTool(id);
  }

  async function removeSelected() {
    const next = editor.cellsOf(s.pageId).filter((c) => c.id !== editor.selectedCellId);
    editor.selectedCellId = null;
    editor.setCells(s.pageId, next);
    await editor.saveBook();
    bump();
  }

  async function applyTemplate(templateId: string) {
    await editor.applyTemplate(s.pageId, templateId);
    setShowTemplates(false);
    bump();
  }

  return (
    <div id="editor">
      <div id="topbar">
        <button onClick={async () => { await editor.saveAll(); onExit(); }} title="Back to bookshelf">← Library</button>
        <span className="title">{editor.book.meta.title}</span>
        <span className="sep" />
        <button disabled={editor.book.pageOrder.length <= 1} onClick={async () => {
          await editor.removePage(s.pageId); bump();
        }}>− Remove page</button>
        <button onClick={async () => { const id = await editor.duplicatePage(s.pageId); await editor.openPage(id); bump(); }}>Duplicate</button>
        <button onClick={() => setShowTemplates(true)}>Template…</button>
        <button onClick={async () => {
          const name = prompt("Template name:", `${editor.book.meta.title} layout`);
          if (name) { await editor.saveAsUserTemplate(name); setStatus("template saved"); }
        }}>Save as template</button>
        <span id="status">{s.kind === "cell" ? "CELL CANVAS · " : ""}{status}</span>
      </div>
      <div id="main">
        <SidePanel editor={editor} version={version} bump={bump} />
        <CanvasView editor={editor} version={version} requestRerender={bump} />
      </div>
      <Toolbar editor={editor} tool={tool} pickTool={pickTool} bump={bump} cells={cells} />
      {showTemplates && (
        <div className="modal-back" onClick={() => setShowTemplates(false)}>
          <div className="modal" onClick={(e) => e.stopPropagation()}>
            <h2>Apply template to this page</h2>
            <TemplatePickerGrid selected="" onSelect={(id) => void applyTemplate(id)} />
            <UserTemplateList editor={editor} onPick={(tpl) => {
              editor.setCells(s.pageId, JSON.parse(JSON.stringify(tpl.cells)) as Cell[]);
              void editor.saveBook();
              setShowTemplates(false);
              bump();
            }} />
          </div>
        </div>
      )}
    </div>
  );
}

function Toolbar({ editor, tool, pickTool, bump, cells }: {
  editor: BookEditor; tool: string; pickTool(id: string): void; bump(): void; cells: Cell[];
}) {
  const s = editor.surface;
  const selected = cells.find((c) => c.id === editor.selectedCellId);
  return (
    <div id="toolbar">
      {s.kind === "page" && (
        <>
          <button className={editor.mode === "draw" ? "active" : ""} onClick={() => { editor.mode = "draw"; bump(); }}>✏️ Draw</button>
          <button className={editor.mode === "cells" ? "active" : ""} onClick={() => { editor.mode = "cells"; bump(); }}>▦ Cells</button>
          <span className="sep" />
        </>
      )}
      {s.kind === "cell" && (
        <>
          <button className="active" onClick={async () => { await editor.openPage(s.pageId); bump(); }}>← Back to page</button>
          <span className="sep" />
        </>
      )}
      {(s.kind === "page" && editor.mode === "draw") || s.kind === "cell" ? (
        <>
          {CORE_PACK.map((spec) => (
            <button key={spec.id} className={tool === spec.id ? "active" : ""} data-tool={spec.id}
              onClick={() => pickTool(spec.id)}>{spec.name}</button>
          ))}
          <span className="sep" />
          <button onClick={() => editor.surface.page.undo()} title="Ctrl+Z">Undo</button>
          <button onClick={() => editor.surface.page.redo()} title="Ctrl+Shift+Z">Redo</button>
        </>
      ) : (
        <>
          <span style={{ color: "#7d8694" }}>
            {selected ? "drag body=move · edge=resize · handles=vertices · alt-drag/wheel=cell view · dbl-click=open · Del=remove"
              : "click a cell · drag empty space = new freehand cell"}
          </span>
          {selected && (
            <>
              <span className="sep" />
              <label>border
                <select value={selected.border.style} onChange={(e) => {
                  const next = cells.map((c) => c.id === selected.id
                    ? { ...c, border: { ...c.border, style: e.target.value as Cell["border"]["style"] } } : c);
                  editor.setCells(s.pageId, next); void editor.saveBook(); bump();
                }}>
                  {["solid", "calligraphy", "jagged", "dashed", "none"].map((x) => <option key={x}>{x}</option>)}
                </select>
              </label>
              <label>clip
                <input type="checkbox" checked={selected.clipOverlying} onChange={(e) => {
                  const next = cells.map((c) => c.id === selected.id ? { ...c, clipOverlying: e.target.checked } : c);
                  editor.setCells(s.pageId, next); void editor.saveBook(); bump();
                }} />
              </label>
            </>
          )}
        </>
      )}
    </div>
  );
}

function SidePanel({ editor, version, bump }: { editor: BookEditor; version: number; bump(): void }) {
  const activePageId = editor.activePageId;
  return (
    <div id="side">
      <div>
        <h3>Pages</h3>
        <div id="thumbs">
          {editor.book.pageOrder.map((pid, i) => (
            <div key={pid} className={"thumb" + (pid === activePageId ? " active" : "")} data-page-id={pid}
              onClick={async () => { await editor.openPage(pid); bump(); }}>
              <PageThumb editor={editor} pageId={pid} version={version} />
              <span className="n">{i + 1}</span>
            </div>
          ))}
          <button onClick={async () => { const id = await editor.addPage("blank"); await editor.openPage(id); bump(); }}>＋ Add page</button>
        </div>
      </div>
      <DrawingsMenu editor={editor} version={version} bump={bump} />
    </div>
  );
}

/** "Drawings menu" (DESIGN §3.3): every page + cell drawing, open any one. */
function DrawingsMenu({ editor, version, bump }: { editor: BookEditor; version: number; bump(): void }) {
  const items: { docId: string; label: string; open(): Promise<void> }[] = [];
  for (const pid of editor.book.pageOrder) {
    const label = pageLabel(editor.book, pid);
    items.push({ docId: `${editor.book.meta.id}--${pid}`, label, open: () => editor.openPage(pid) });
    for (const c of editor.cellsOf(pid)) {
      items.push({
        docId: `${editor.book.meta.id}--${pid}--${c.id}`,
        label: `${label} · cell`,
        open: () => editor.openCellCanvas(pid, c.id),
      });
    }
  }
  void version;
  return (
    <div>
      <h3>Drawings</h3>
      <div id="drawings">
        {items.map((it) => (
          <button key={it.docId} data-drawing={it.docId}
            className={editor.activeDocId === it.docId ? "active" : ""}
            onClick={async () => { await it.open(); bump(); }}>{it.label}</button>
        ))}
      </div>
    </div>
  );
}

function PageThumb({ editor, pageId, version }: { editor: BookEditor; pageId: string; version: number }) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const el = ref.current!;
    let dead = false;
    (async () => {
      const docId = `${editor.book.meta.id}--${pageId}`;
      const loaded = await PagePersistence.load(docId, editor.store, editor.codec);
      if (dead) return;
      const ctx = el.getContext("2d")!;
      ctx.clearRect(0, 0, el.width, el.height);
      const scale = Math.min(el.width / PAGE_W, el.height / PAGE_H);
      ctx.save(); ctx.scale(scale, scale);
      if (loaded) {
        const buf = new Uint8ClampedArray(PAGE_W * PAGE_H * 4);
        loaded.grid.copyTilesInto(buf, PAGE_W);
        const off = new OffscreenCanvas(PAGE_W, PAGE_H);
        off.getContext("2d")!.putImageData(new ImageData(buf, PAGE_W, PAGE_H), 0, 0);
        ctx.drawImage(off, 0, 0);
      }
      // vector cells always visible on the thumb
      ctx.strokeStyle = "#39414e";
      ctx.lineWidth = 10;
      for (const c of editor.cellsOf(pageId)) {
        const b = { x: Math.min(c.shape.points[0].x, c.shape.points[c.shape.kind === "rect" || c.shape.kind === "ellipse" ? 1 : 0].x), y: 0 };
        void b;
        const pts = c.shape.points;
        ctx.beginPath();
        if (c.shape.kind === "rect" || c.shape.kind === "ellipse") {
          const [a, d] = pts;
          if (c.shape.kind === "rect") ctx.strokeRect(Math.min(a.x, d.x), Math.min(a.y, d.y), Math.abs(d.x - a.x), Math.abs(d.y - a.y));
          else ctx.ellipse((a.x + d.x) / 2, (a.y + d.y) / 2, Math.abs(d.x - a.x) / 2, Math.abs(d.y - a.y) / 2, 0, 0, Math.PI * 2);
        } else {
          ctx.moveTo(pts[0].x, pts[0].y);
          for (const p of pts.slice(1)) ctx.lineTo(p.x, p.y);
          ctx.closePath();
        }
        ctx.stroke();
      }
      ctx.restore();
    })();
    return () => { dead = true; };
  }, [editor, pageId, version]);
  return <canvas ref={ref} width={120} height={165} />;
}

function UserTemplateList({ editor, onPick }: { editor: BookEditor; onPick(t: { cells: unknown[] }): void }) {
  const [list, setList] = useState<{ id: string; name: string; cells: unknown[] }[]>([]);
  useEffect(() => { editor.listUserTemplates().then(setList); }, [editor]);
  if (!list.length) return null;
  return (
    <>
      <div style={{ marginTop: 10, color: "#7d8694" }}>Your templates</div>
      <div className="row" style={{ flexWrap: "wrap" }}>
        {list.map((t) => (
          <button key={t.id} onClick={() => onPick(t)}>{t.name}</button>
        ))}
      </div>
    </>
  );
}
