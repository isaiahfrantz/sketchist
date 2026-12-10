/** Bookshelf route (#/): list/create/delete books, template picker on create. */
import { useEffect, useState } from "react";
import { LibraryStore, TEMPLATES, shapeBounds, type BookMeta, type PageStore } from "@gutterpen/engine";
import { PAGE_W, PAGE_H, createBookWithFirstPage } from "../lib/editor";
import { RotateToggle } from "./RotateToggle";

export function Bookshelf({ store, tick, onOpen }: {
  store: PageStore;
  tick: number; // bump to refresh
  onOpen: (id: string) => void;
}) {
  const [books, setBooks] = useState<BookMeta[]>([]);
  const [creating, setCreating] = useState(false);

  useEffect(() => {
    new LibraryStore(store).listBooks().then(setBooks).catch(() => setBooks([]));
  }, [store, tick]);

  const del = async (e: React.MouseEvent, id: string) => {
    e.stopPropagation();
    if (!confirm("Delete this book? Its pages and drawings are removed.")) return;
    await new LibraryStore(store).deleteBook(id);
    setBooks(await new LibraryStore(store).listBooks());
  };

  return (
    <div id="shelf">
      <h1>GutterPen</h1>
      <div className="sub">comic drawing — offline-first · local library
        <button style={{ marginLeft: 10 }} data-storage-link onClick={() => { location.hash = "/storage"; }}>Storage…</button>
        <button style={{ marginLeft: 6 }} data-settings-link onClick={() => { location.hash = "/settings"; }}>Settings…</button>
        <button style={{ marginLeft: 6 }} data-gear title="Preferences" aria-label="Preferences"
          onClick={() => { location.hash = "/settings"; }}>⚙</button>
        <span style={{ marginLeft: 6 }}><RotateToggle /></span>
      </div>
      <div className="books">
        {books.map((b) => (
          <div key={b.id} className="book" onClick={() => onOpen(b.id)} data-book-id={b.id}
            role="button" tabIndex={0} aria-label={`Open ${b.title}`}
            onKeyDown={(e) => { if (e.key === "Enter" || e.key === " ") { e.preventDefault(); onOpen(b.id); } }}>
            <button className="del" onClick={(e) => void del(e, b.id)} title="Delete book" aria-label={`Delete book "${b.title}"`}>✕</button>
            <div className="cover"><BookCover store={store} bookId={b.id} /></div>
            <div className="title">{b.title}</div>
            <div className="meta">{new Date(b.updatedAt).toLocaleDateString()}</div>
          </div>
        ))}
        <button className="book newbook" onClick={() => setCreating(true)}>＋ New book</button>
      </div>
      {creating && (
        <NewBookModal store={store} onClose={() => setCreating(false)} onCreated={(id) => { setCreating(false); onOpen(id); }} />
      )}
    </div>
  );
}

function BookCover({ store, bookId }: { store: PageStore; bookId: string }) {
  const ref = useEffectCanvasCover(store, bookId);
  return <canvas ref={ref} width={120} height={165} aria-hidden="true" />;
}

function useEffectCanvasCover(store: PageStore, bookId: string) {
  const [el, setEl] = useState<HTMLCanvasElement | null>(null);
  useEffect(() => {
    if (!el) return;
    let dead = false;
    (async () => {
      const book = await new LibraryStore(store).loadBook(bookId);
      if (dead || !book) return;
      const pageId = book.meta.coverPageId ?? book.pageOrder[0];
      const vec = pageId ? book.pages[pageId] : undefined;
      const ctx = el.getContext("2d")!;
      const s = Math.min(el.width / PAGE_W, el.height / PAGE_H);
      ctx.clearRect(0, 0, el.width, el.height);
      ctx.save();
      ctx.scale(s, s);
      for (const c of vec?.cells ?? []) {
        const b = shapeBounds(c.shape);
        ctx.strokeStyle = "#39414e";
        ctx.lineWidth = 8;
        ctx.strokeRect(b.x, b.y, b.w, b.h);
      }
      ctx.restore();
    })();
    return () => { dead = true; };
  }, [store, bookId, el]);
  return setEl;
}

export function TemplatePickerGrid({ selected, onSelect }: { selected: string; onSelect: (id: string) => void }) {
  return (
    <div className="tpl-grid">
      {TEMPLATES.map((t) => (
        <div key={t.id} className={"tpl" + (selected === t.id ? " sel" : "")} onClick={() => onSelect(t.id)} data-template={t.id}>
          <TemplateThumb templateId={t.id} />
          <div className="name">{t.name}</div>
        </div>
      ))}
    </div>
  );
}

export function TemplateThumb({ templateId }: { templateId: string }) {
  const t = TEMPLATES.find((x) => x.id === templateId);
  if (!t) return null;
  const cells = t.make(PAGE_W, PAGE_H);
  return (
    <svg viewBox={`0 0 ${PAGE_W} ${PAGE_H}`} preserveAspectRatio="xMidYMid meet">
      <rect x="0" y="0" width={PAGE_W} height={PAGE_H} fill="#f4f1ea" rx="20" />
      {cells.map((c) => {
        const b = shapeBounds(c.shape);
        return <rect key={c.id} x={b.x} y={b.y} width={b.w} height={b.h} fill="none" stroke="#39414e" strokeWidth="14" />;
      })}
    </svg>
  );
}

function NewBookModal({ store, onClose, onCreated }: {
  store: PageStore; onClose(): void; onCreated(bookId: string): void;
}) {
  const [title, setTitle] = useState("Untitled comic");
  const [tpl, setTpl] = useState("single");
  return (
    <div className="modal-back" onClick={onClose}>
      <div className="modal" role="dialog" aria-modal="true" aria-label="New book" onClick={(e) => e.stopPropagation()}>
        <h2>New book</h2>
        <input type="text" value={title} autoFocus aria-label="Book title" style={{ width: "100%" }}
          onChange={(e) => setTitle(e.target.value)} placeholder="Book title" />
        <div style={{ marginTop: 12, color: "#7d8694" }}>First page template</div>
        <TemplatePickerGrid selected={tpl} onSelect={setTpl} />
        <div className="row spread">
          <button onClick={onClose}>Cancel</button>
          <button className="active" disabled={!title.trim()} data-create
            onClick={async () => {
              const b = await createBookWithFirstPage(store, title.trim(), tpl);
              onCreated(b.meta.id);
            }}>Create</button>
        </div>
      </div>
    </div>
  );
}
