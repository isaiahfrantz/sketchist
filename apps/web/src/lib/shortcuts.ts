/**
 * Keyboard shortcut registry (user request 2026-12-08): reasonable defaults
 * for every tool and user function; rebindable in the Keyboard shortcuts
 * section of the config page (#/settings), persisted library-wide at
 * shortcuts.json. Combo format: "+"-joined modifiers then the key —
 * "Ctrl+Z", "Ctrl+Shift+Z", "1", "[", "=", "Delete". Ctrl matches either
 * Ctrl or Cmd (mac). Escape is reserved (built-in: close modal / exit cell /
 * deselect) and intentionally not rebindable.
 */
export interface ShortcutDef { id: string; label: string; combo: string; group: string; }

export const DEFAULT_SHORTCUTS: ShortcutDef[] = [
  { id: "edit.undo", label: "Undo", combo: "Ctrl+z", group: "Edit" },
  { id: "edit.redo", label: "Redo", combo: "Ctrl+y", group: "Edit" },
  { id: "edit.save", label: "Save book", combo: "Ctrl+s", group: "Edit" },
  { id: "edit.copy", label: "Copy", combo: "Ctrl+c", group: "Edit" },
  { id: "edit.cut", label: "Cut", combo: "Ctrl+x", group: "Edit" },
  { id: "edit.paste", label: "Paste", combo: "Ctrl+v", group: "Edit" },
  { id: "edit.delete", label: "Delete selection", combo: "Delete", group: "Edit" },
  { id: "mode.cells", label: "Cells mode", combo: "c", group: "Modes" },
  { id: "mode.letter", label: "Letter mode", combo: "l", group: "Modes" },
  { id: "mode.select", label: "Select mode", combo: "s", group: "Modes" },
  { id: "view.fitWidth", label: "Fit sheet to width", combo: "[", group: "View" },
  { id: "view.fitHeight", label: "Fit sheet to height", combo: "]", group: "View" },
  { id: "view.zoomIn", label: "Zoom in", combo: "=", group: "View" },
  { id: "view.zoomOut", label: "Zoom out", combo: "-", group: "View" },
  { id: "view.rotate", label: "Rotate app 90°", combo: "r", group: "View" },
  { id: "view.panels", label: "Toggle side panel", combo: "p", group: "View" },
];

/** Tool actions are dynamic (first ten registry tools take 1…0). */
export function toolShortcutDefs(toolNames: string[]): ShortcutDef[] {
  return toolNames.slice(0, 10).map((name, i) => ({
    id: `tool.${i}`, label: `Tool: ${name}`, combo: String((i + 1) % 10), group: "Tools",
  }));
}

export type ShortcutMap = Record<string, string>; // id -> combo (override wins)

export function effectiveMap(defs: ShortcutDef[], overrides: ShortcutMap): ShortcutMap {
  const m: ShortcutMap = {};
  for (const d of defs) m[d.id] = overrides[d.id] ?? d.combo;
  return m;
}

/** Normalize a key event to combo format (single chars lowercased; Ctrl==Cmd).
 *  Shift is dropped for Ctrl+single-letter so Ctrl+Shift+Z matches "Ctrl+z"
 *  (the undo action treats shift as redo); named keys keep Shift. */
export function normalizeEvent(e: KeyboardEvent): string {
  const parts: string[] = [];
  const ctrl = e.ctrlKey || e.metaKey;
  if (ctrl) parts.push("Ctrl");
  const single = e.key.length === 1;
  if (e.shiftKey && !(ctrl && single && /[a-z]/i.test(e.key))) parts.push("Shift");
  if (e.altKey) parts.push("Alt");
  let key = e.key;
  if (single) key = key.toLowerCase();
  else if (key === "Esc") key = "Escape";
  parts.push(key);
  return parts.join("+");
}

/** Display form: capitalise the key token of modifier combos ("Ctrl+z" → "Ctrl+Z"). */
export function formatCombo(combo: string): string {
  const parts = combo.split("+");
  if (parts.length === 1) return combo;
  return parts.map((tok, i) => (i > 0 && tok.length === 1 ? tok.toUpperCase() : tok)).join("+");
}

export function findActionId(combos: ShortcutMap, norm: string): string | null {
  for (const [id, combo] of Object.entries(combos)) if (combo === norm) return id;
  return null;
}

/** Labels of other actions already using `combo` (for the rebinding UI). */
export function comboConflicts(
  defs: ShortcutDef[], combos: ShortcutMap, combo: string, exceptId: string,
): string[] {
  return defs.filter((d) => d.id !== exceptId && combos[d.id] === combo).map((d) => d.label);
}