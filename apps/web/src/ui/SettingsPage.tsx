/**
 * Config page (#/settings, user request 2026-12-08): the Keyboard shortcuts
 * section lists every tool/user-function action with its current combo;
 * clicking a combo captures the next key press as the new binding (conflicts
 * rejected), per-row and global reset restore defaults. Persists library-wide
 * at shortcuts.json; the editor reloads it on mount.
 */
import { useEffect, useState } from "react";
import {
  registry, readJson, writeJson, LibraryStore, CELL_BORDER_PRESETS, DEFAULT_CELL_BORDER_WIDTH,
  resolveBorderWidth, type PageStore, type BookMeta,
} from "@gutterpen/engine";
import { DEFAULT_CELL_GAP, CELLS_CONFIG } from "../lib/editor";
import { USER_PREFS, bookPrefsPath, saveUserPrefs, saveBookPrefs, type Prefs } from "../lib/prefs";
import {
  DEFAULT_SHORTCUTS, toolShortcutDefs, effectiveMap, normalizeEvent, comboConflicts, formatCombo,
  type ShortcutDef, type ShortcutMap,
} from "../lib/shortcuts";

/** Radio presets + custom width for one prefs scope (user or book). */
function PrefsWidthRow({ scope, value, onPick }: {
  scope: string; value: number; onPick(w: number): void;
}) {
  return (
    <>
      <div className="row" role="radiogroup" aria-label="Default line thickness" data-pref-presets={scope}>
        {CELL_BORDER_PRESETS.map((pr) => (
          <label key={pr.id}>
            <input type="radio" name={`pref-width-${scope}`} data-pref-preset={`${scope}-${pr.id}`}
              checked={value === pr.width} onChange={() => onPick(pr.width)} />
            {pr.id} ({pr.width})
          </label>
        ))}
      </div>
      <div className="sc-row">
        <span className="sc-label">custom width (page px)</span>
        <input type="number" data-pref-width={scope} min={1} max={48} value={value}
          onChange={(e) => onPick(Math.max(1, Math.min(48, Number(e.target.value) || 1)))} />
      </div>
    </>
  );
}

export function SettingsPage({ store, onBack }: { store: PageStore; onBack(): void }) {
  const [overrides, setOverrides] = useState<ShortcutMap>({});
  const [capturing, setCapturing] = useState<string | null>(null);
  const [conflict, setConflict] = useState("");
  const [cellGap, setCellGap] = useState(DEFAULT_CELL_GAP);
  // user batch: tabbed preferences — user defaults + per-book overrides
  const [tab, setTab] = useState<"user" | "book" | "shortcuts">("user");
  const [userPrefs, setUserPrefs] = useState<Prefs>({});
  const [bookPrefs, setBookPrefs] = useState<Prefs>({});
  const [books, setBooks] = useState<BookMeta[]>([]);
  const [bookId, setBookId] = useState("");
  useEffect(() => {
    let dead = false;
    const m = location.hash.match(/book=([^&/]+)/);
    void (async () => {
      const list = await new LibraryStore(store).listBooks().catch(() => [] as BookMeta[]);
      if (dead) return;
      setBooks(list);
      const id = m?.[1] ?? list[0]?.id ?? "";
      setBookId(id);
      const [u, b] = await Promise.all([
        readJson<Prefs>(store, USER_PREFS).catch(() => null),
        id ? readJson<Prefs>(store, bookPrefsPath(id)).catch(() => null) : null,
      ]);
      if (dead) return;
      setUserPrefs(u ?? {});
      setBookPrefs(b ?? {});
    })();
    return () => { dead = true; };
  }, [store]);
  const pickBook = (id: string) => {
    setBookId(id);
    void readJson<Prefs>(store, bookPrefsPath(id))
      .then((b) => setBookPrefs(b ?? {}))
      .catch(() => setBookPrefs({}));
  };
  const defs: ShortcutDef[] = [
    ...DEFAULT_SHORTCUTS,
    ...toolShortcutDefs(registry.list().map((t) => t.name)),
  ];

  // library-wide cell gap (§6.33)
  useEffect(() => {
    let dead = false;
    void readJson<{ gap?: number }>(store, CELLS_CONFIG)
      .then((c) => { if (!dead && c?.gap !== undefined) setCellGap(c.gap); })
      .catch(() => { /* no setting saved yet */ });
    return () => { dead = true; };
  }, [store]);
  const persistGap = (v: number) => void writeJson(store, CELLS_CONFIG, { gap: v });

  useEffect(() => {
    let dead = false;
    void readJson<ShortcutMap>(store, "shortcuts.json")
      .then((m) => { if (!dead && m) setOverrides(m); })
      .catch(() => { /* no overrides saved yet */ });
    return () => { dead = true; };
  }, [store]);

  // capture the next key press for the action being rebound (Esc cancels)
  useEffect(() => {
    if (!capturing) return;
    const onKey = (e: KeyboardEvent) => {
      e.preventDefault(); e.stopPropagation();
      if (e.key === "Escape") { setCapturing(null); setConflict(""); return; }
      const combo = normalizeEvent(e);
      const cl = comboConflicts(defs, effectiveMap(defs, overrides), combo, capturing);
      if (cl.length) {
        setConflict(`"${combo}" is already used by ${cl.join(", ")} — pick another key (Esc cancels).`);
        return;
      }
      const next = { ...overrides, [capturing]: combo };
      setOverrides(next);
      void writeJson(store, "shortcuts.json", next);
      setCapturing(null); setConflict("");
    };
    addEventListener("keydown", onKey, true);
    return () => removeEventListener("keydown", onKey, true);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [capturing, overrides, store]);

  const combos = effectiveMap(defs, overrides);
  const groups = [...new Set(defs.map((d) => d.group))];
  const persist = (next: ShortcutMap) => {
    setOverrides(next);
    void writeJson(store, "shortcuts.json", next);
  };

  return (
    <div id="shelf">
      <h1>Settings</h1>
      <div className="sub">defaults for new cells &amp; keyboard shortcuts · Esc cancels a capture
        <button style={{ marginLeft: 10 }} onClick={onBack}>← Library</button>
      </div>
      <div className="row" data-prefs-tabs role="tablist">
        <button className={tab === "user" ? "active" : ""} data-tab="user" onClick={() => setTab("user")}>User defaults</button>
        <button className={tab === "book" ? "active" : ""} data-tab="book" onClick={() => setTab("book")}>Book</button>
        <button className={tab === "shortcuts" ? "active" : ""} data-tab="shortcuts" onClick={() => setTab("shortcuts")}>Shortcuts</button>
      </div>
      {tab === "user" && (
        <div style={{ marginBottom: 18 }}>
          <h3 style={{ margin: "0 0 6px", fontSize: 12, color: "#7d8694", textTransform: "uppercase", letterSpacing: ".06em" }}>
            User defaults</h3>
          <div className="sub">Line thickness for NEW cells in every book, unless the book overrides it.</div>
          <PrefsWidthRow scope="user" value={userPrefs.cellBorderWidth ?? DEFAULT_CELL_BORDER_WIDTH}
            onPick={(w) => {
              const n = { ...userPrefs, cellBorderWidth: w };
              setUserPrefs(n);
              void saveUserPrefs(store, n);
            }} />
        </div>
      )}
      {tab === "book" && books.length > 0 && (
        <div style={{ marginBottom: 18 }}>
          <h3 style={{ margin: "0 0 6px", fontSize: 12, color: "#7d8694", textTransform: "uppercase", letterSpacing: ".06em" }}>
            Book</h3>
          <div className="sub">Per-project override — pick a book, then its default line thickness.</div>
          <div className="sc-row">
            <span className="sc-label">book</span>
            <select data-pref-book value={bookId} onChange={(e) => pickBook(e.target.value)}>
              {books.map((b) => <option key={b.id} value={b.id}>{b.title}</option>)}
            </select>
          </div>
          <PrefsWidthRow scope="book" value={bookPrefs.cellBorderWidth ?? userPrefs.cellBorderWidth ?? DEFAULT_CELL_BORDER_WIDTH}
            onPick={(w) => {
              const n = { ...bookPrefs, cellBorderWidth: w };
              setBookPrefs(n);
              void saveBookPrefs(store, bookId, n);
            }} />
          {bookPrefs.cellBorderWidth !== undefined && (
            <button data-pref-inherit onClick={() => { setBookPrefs({}); void saveBookPrefs(store, bookId, {}); }}>
              Inherit user default</button>
          )}
          <div className="sub">Effective for new cells in this book:
            {" "}{resolveBorderWidth(bookPrefs.cellBorderWidth, userPrefs.cellBorderWidth)}.</div>
        </div>
      )}
      {tab === "shortcuts" && (<>
      {conflict && <div className="sub" data-sc-conflict style={{ color: "#e08484" }}>{conflict}</div>}
      <div style={{ marginBottom: 18 }}>
        <h3 style={{ margin: "0 0 6px", fontSize: 12, color: "#7d8694", textTransform: "uppercase", letterSpacing: ".06em" }}>Cells</h3>
        <div className="sc-row">
          <span className="sc-label">cell gap (page px)</span>
          <input type="number" data-cells-gap min={0} max={32} value={cellGap}
            onChange={(e) => {
              const v = Math.max(0, Math.min(32, Number(e.target.value) || 0));
              setCellGap(v); persistGap(v);
            }} />
          <button data-cells-gap-reset title={`Reset cell gap to default (${DEFAULT_CELL_GAP})`}
            onClick={() => { setCellGap(DEFAULT_CELL_GAP); persistGap(DEFAULT_CELL_GAP); }}>
            Reset to {DEFAULT_CELL_GAP}
          </button>
        </div>
        <div className="sub">Space kept between overlapping cells — 0 = shared border.
          Remembered library-wide; also editable in the editor's tool palette.</div>
      </div>
      {groups.map((g) => (
        <div key={g} style={{ marginBottom: 18 }}>
          <h3 style={{ margin: "0 0 6px", fontSize: 12, color: "#7d8694", textTransform: "uppercase", letterSpacing: ".06em" }}>{g}</h3>
          {defs.filter((d) => d.group === g).map((d) => (
            <div key={d.id} className="sc-row" data-sc-row={d.id}>
              <span className="sc-label">{d.label}</span>
              <button data-sc-combo className={capturing === d.id ? "active" : ""}
                title="Click, then press the new shortcut (Esc cancels)"
                onClick={() => { setCapturing(d.id); setConflict(""); }}>
                {capturing === d.id ? "press keys…" : formatCombo(combos[d.id])}
              </button>
              {overrides[d.id] !== undefined && (
                <button data-sc-reset title={`Reset ${d.label} to default (${d.combo})`}
                  onClick={() => { const n = { ...overrides }; delete n[d.id]; persist(n); }}>reset</button>
              )}
            </div>
          ))}
        </div>
      ))}
      <button data-sc-reset-all onClick={() => { persist({}); setCapturing(null); setConflict(""); }}>
        Reset all to defaults
      </button>
      </>)}
    </div>
  );
}