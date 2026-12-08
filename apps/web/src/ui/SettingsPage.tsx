/**
 * Config page (#/settings, user request 2026-12-08): the Keyboard shortcuts
 * section lists every tool/user-function action with its current combo;
 * clicking a combo captures the next key press as the new binding (conflicts
 * rejected), per-row and global reset restore defaults. Persists library-wide
 * at shortcuts.json; the editor reloads it on mount.
 */
import { useEffect, useState } from "react";
import { registry, readJson, writeJson, type PageStore } from "@gutterpen/engine";
import {
  DEFAULT_SHORTCUTS, toolShortcutDefs, effectiveMap, normalizeEvent, comboConflicts, formatCombo,
  type ShortcutDef, type ShortcutMap,
} from "../lib/shortcuts";

export function SettingsPage({ store, onBack }: { store: PageStore; onBack(): void }) {
  const [overrides, setOverrides] = useState<ShortcutMap>({});
  const [capturing, setCapturing] = useState<string | null>(null);
  const [conflict, setConflict] = useState("");
  const defs: ShortcutDef[] = [
    ...DEFAULT_SHORTCUTS,
    ...toolShortcutDefs(registry.list().map((t) => t.name)),
  ];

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
      <div className="sub">keyboard shortcuts — click a binding, then press the new key(s) · Esc cancels
        <button style={{ marginLeft: 10 }} onClick={onBack}>← Library</button>
      </div>
      {conflict && <div className="sub" data-sc-conflict style={{ color: "#e08484" }}>{conflict}</div>}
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
    </div>
  );
}