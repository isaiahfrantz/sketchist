/** Editor route (#/b/<id>): topbar + page thumbnails + drawings menu + tool
 * accordion in the sidebar + slim history/view bar at the bottom (§6.30). */
import { useCallback, useEffect, useRef, useState, type ReactNode } from "react";
import {
  PagePersistence, registry, compilePack, exportGtoolkit, importGtoolkit, manifestFromSpecs,
  StampStore, makeBalloon, makeText, defaultLettering, LETTERING_PRESETS, readJson, writeJson,
  makeCell, newCellId, buildRepeatCell, CellTemplateStore, shapeBounds, fitShapeToBox,
  TEMPLATES, getTemplate, CELL_BORDER_PRESETS, defaultBorder,
  type Cell, type StampMeta, type StampMask, type ToolSpec, type TopObject, type BalloonObject, type LetteringStyle, type TextObject,
  type CellShape, type CellTemplate, type Pt,
} from "@gutterpen/engine";
import { clipboard, copySelection, copyShapeSelection, copyMaskSelection, eraseShapeSelection, pasteRasterAt, pasteObjects } from "../lib/clipboard";
import { syncTextParent, measureTextBlock } from "../lib/compositor";
import { primePrefs, cachedBorderWidth } from "../lib/prefs";
import { growSelection, shrinkSelection, recolorSelection, invertSelection, flipSelection, rotateSelection, stretchSelection, eraseSelection, clearSelection } from "../lib/selectionOps";
import { PAGE_W, PAGE_H, pageLabel, DEFAULT_CELL_GAP, CELLS_CONFIG, type BookEditor } from "../lib/editor";
import {
  exportPagePngBytes, exportBookCbzBytes, exportBookPdfBytes, exportBookWebtoonBytes,
  downloadBytes, safeFileName,
  type PdfQuality,
} from "../lib/exporter";
import { listTargets, isDesktop, type StorageTarget } from "../lib/storages";
import { CanvasView } from "./CanvasView";
import { RotateToggle } from "./RotateToggle";
import {
  DEFAULT_SHORTCUTS, toolShortcutDefs, effectiveMap, normalizeEvent, findActionId, type ShortcutMap,
} from "../lib/shortcuts";
import { fitWidth, fitHeight, zoomBy, setPercent, percent, subscribeView, centerOnPageRect } from "../lib/view";
import { toggleRotation } from "../lib/orientation";
import { TemplatePickerGrid } from "./Bookshelf";
import { StampEditor, stampPngToMask } from "./StampEditor";
import { RepeatCellBuilder } from "./RepeatCellBuilder";

export function Editor({ editor, onExit }: { editor: BookEditor; onExit(): void }) {
  const [version, setVersion] = useState(0);
  const [status, setStatus] = useState("idle");
  const [msg, setMsg] = useState(""); // action feedback (copied/cut/pasted/exported…) — kept apart from the autosave status
  const [tool, setTool] = useState("core.pen");
  const [showTemplates, setShowTemplates] = useState(false);
  const [showStampEditor, setShowStampEditor] = useState(false);
  const [showPacks, setShowPacks] = useState(false);
  const [showExport, setShowExport] = useState(false);
  // §6.35: export feedback — label of the in-flight export (null = idle) and
  // per-page progress; buttons disable while exporting so repeated clicks
  // cannot queue duplicate downloads
  const [exporting, setExporting] = useState<string | null>(null);
  const [exportProg, setExportProg] = useState<{ done: number; total: number } | null>(null);
  // §6.36: tool id whose settings popup is open (long-press on a tool button)
  const [toolSettingsFor, setToolSettingsFor] = useState<string | null>(null);
  // synchronous mirror of `exporting`: React state flushes after the tick, so
  // an impatient double-click (same task) is only blocked by the ref
  const exportingRef = useRef(false);
  const [showRepeatBuilder, setShowRepeatBuilder] = useState(false);
  // BUG-17: "Save as template" gets a real modal — window.prompt() does not
  // exist in Electron (apps/desktop), and an accessible dialog beats a prompt
  const [saveTplFor, setSaveTplFor] = useState(false);
  // user batch: long-press a selected bubble/text opens the lettering props
  const [textPropsFor, setTextPropsFor] = useState<string | null>(null);
  // user batch: the bubble-edit view (blank page, outline + handles + fit)
  const [bubbleEditId, setBubbleEditId] = useState<string | null>(null);
  // user batch: fit-to-bubble — size the caption to the bubble's inner box,
  // re-centre it and shrink the font until the wrapped block fits
  const fitBubble = () => {
    const s = editor.surface;
    if (s.kind !== "page" || !bubbleEditId) return;
    const objs = editor.objectsOf(s.pageId);
    const b = objs.find((o) => o.id === bubbleEditId);
    if (b?.kind !== "balloon") return;
    const before = editor.snapshotScene(s.pageId);
    const iw = b.w * 0.84 - 8, ih = b.h * 0.78 - 8;
    const out = objs.map((o) => {
      if (o.kind !== "text" || !o.parent || o.parent.id !== b.id) return o;
      let fs = o.text.fontSize;
      let m = measureTextBlock({ ...o.text, fontSize: fs }, iw);
      while (m.h > ih && fs > 6) {
        fs = Math.max(6, fs * 0.9);
        m = measureTextBlock({ ...o.text, fontSize: fs }, iw);
      }
      return {
        ...o, w: iw, h: ih,
        text: { ...o.text, fontSize: fs, autoFit: true },
        parent: { ...o.parent, dx: 0, dy: 0 },
      };
    });
    editor.setObjects(s.pageId, out);
    editor.commitVector(s.pageId, "objects", before,
      { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
    void editor.saveBook();
    bump();
  };

  const tplNameRef = useRef<HTMLInputElement>(null);
  // §6.38f: cell-outline popup (long-press the knob) + builder replace mode
  const [showCellOutline, setShowCellOutline] = useState(false);
  const [repeatReplaceId, setRepeatReplaceId] = useState<string | null>(null);
  const [exportDpi, setExportDpi] = useState(150);
  const [exportQuality, setExportQuality] = useState<PdfQuality>("high");
  const [exportDest, setExportDest] = useState("download");
  const [targets, setTargets] = useState<StorageTarget[]>([]);
  const [userStamps, setUserStamps] = useState<StampMeta[]>([]);
  const [userStampId, setUserStampId] = useState<string | null>(null);
  const [packsVersion, setPacksVersion] = useState(0);
  const [scOverrides, setScOverrides] = useState<ShortcutMap>({});
  const [sideOpen, setSideOpen] = useState(true);
  const [addCellPage, setAddCellPage] = useState<string | null>(null); // §6.31 add-cell popup
  const assetMasks = useRef(new Map<string, StampMask>()); // imported pack stamp assets
  const bump = useCallback(() => setVersion((v) => v + 1), []);

  // ---------- cell management ops (drawings menu, §6.31) ----------
  const deleteCellAt = async (pageId: string, cellId: string) => {
    const before = editor.snapshotScene(pageId);
    editor.setCells(pageId, editor.cellsOf(pageId).filter((c) => c.id !== cellId));
    if (editor.selectedCellId === cellId) editor.selectedCellId = null;
    editor.commitVector(pageId, "cells", before,
      { cells: editor.cellsOf(pageId), objects: editor.objectsOf(pageId) });
    await editor.saveBook(); bump();
  };
  const duplicateCellAt = async (pageId: string, cellId: string) => {
    const src = editor.cellsOf(pageId).find((c) => c.id === cellId);
    if (!src) return;
    const before = editor.snapshotScene(pageId);
    const copy = makeCell(newCellId(), JSON.parse(JSON.stringify(src.shape)) as CellShape, {
      transform: { ...src.transform, x: src.transform.x + 24, y: src.transform.y + 24 },
      // BUG-19: duplicates keep their border + clip semantics
      border: JSON.parse(JSON.stringify(src.border)),
      clipOverlying: src.clipOverlying,
    });
    editor.setCells(pageId, [...editor.cellsOf(pageId), copy]);
    editor.selectedCellId = copy.id;
    editor.commitVector(pageId, "cells", before,
      { cells: editor.cellsOf(pageId), objects: editor.objectsOf(pageId) });
    await editor.saveBook(); bump();
  };
  /** z-order lives in module-scope reorderCell() below (shared with ToolPalette). */

  // tools come from the registry (core + imported packs); recompute on import
  const tools = registry.list();
  void packsVersion;

  // keyboard shortcuts: defaults + user rebinds (config page → shortcuts.json)
  const combosRef = useRef<ShortcutMap>({});
  combosRef.current = effectiveMap(
    [...DEFAULT_SHORTCUTS, ...toolShortcutDefs(tools.map((t) => t.name))], scOverrides);
  useEffect(() => {
    let dead = false;
    void readJson<ShortcutMap>(editor.store, "shortcuts.json")
      .then((m) => { if (!dead && m) setScOverrides(m); })
      .catch(() => { /* no overrides saved yet */ });
    return () => { dead = true; };
  }, [editor]);

  // engine → chrome status
  useEffect(() => {
    (editor.hooks as { onStatus?(s: string): void }).onStatus = (s: string) => setStatus(s);
  }, [editor]);

  const s = editor.surface;
  const cells = editor.cellsOf(s.pageId);

  // BUG-12: Escape closes every open modal/popup. The closers live in a ref so
  // the key listener never runs a stale closure (the old effect deps missed
  // toolSettingsFor/showCellOutline), and the export modal now respects
  // `exporting` exactly like the backdrop click does.
  const escRef = useRef<() => void>(() => {});
  escRef.current = () => {
    // NEW-04: SidePanel's own Escape listener closes the page-template popup
    // on the same event; bail before the fall-through can clear a selection
    // or exit a cell canvas.
    if (document.querySelector("[data-page-template-popup]")) return;
    if (showPacks) setShowPacks(false);
    else if (showStampEditor) setShowStampEditor(false);
    else if (toolSettingsFor) setToolSettingsFor(null);
    else if (showTemplates) setShowTemplates(false);
    else if (showRepeatBuilder) setShowRepeatBuilder(false);
    else if (saveTplFor) setSaveTplFor(false);
    else if (textPropsFor) setTextPropsFor(null);
    else if (bubbleEditId) setBubbleEditId(null);
    else if (addCellPage) setAddCellPage(null);
    else if (showExport && exporting === null) setShowExport(false);
    else if (showCellOutline) setShowCellOutline(false);
    else if (editor.selectionMask) { editor.selectionMask = null; bump(); }
    else if (editor.selectionShape) { editor.selectionShape = null; bump(); }
    else if (s.kind === "cell") { void editor.openPage(s.pageId).then(bump); }
    else { editor.selectedCellId = null; bump(); }
  };
  // BUG-16: flush unsaved edits when the tab hides/closes AND when the
  // router unmounts the editor (hash navigation fires neither pagehide nor
  // visibilitychange, so the unmount itself must flush)
  useEffect(() => () => { void editor.saveAll(); }, [editor]);
  useEffect(() => {
    const flush = () => { void editor.saveAll(); };
    const onVisHidden = () => { if (document.hidden) flush(); };
    addEventListener("pagehide", flush);
    document.addEventListener("visibilitychange", onVisHidden);
    return () => {
      removeEventListener("pagehide", flush);
      document.removeEventListener("visibilitychange", onVisHidden);
    };
  }, [editor]);

  // keyboard: tools (1..9, 0), undo/redo, Delete in cells mode
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      // BUG-12: Escape must close modals even while their input is focused —
      // but fields OUTSIDE a dialog (inline lettering, stamp picker) keep
      // handling Escape themselves
      if (e.key === "Escape") {
        const ae = document.activeElement as HTMLElement | null;
        const field = ae && /^(INPUT|TEXTAREA|SELECT)$/.test(ae.tagName);
        if (field && !ae!.closest('[role="dialog"]')) return;
        escRef.current();
        return;
      }
      const tag = (e.target as HTMLElement)?.tagName;
      if (tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT") return;
      // registry-driven dispatch (defaults + user rebinds from shortcuts.json)
      // user batch: Ctrl+= / Ctrl+- scale the selected bubble/text font size
      if (editor.mode === "letter" && editor.selectedObjectId && e.ctrlKey &&
          (e.key === "=" || e.key === "+" || e.key === "-")) {
        e.preventDefault();
        const f = e.key === "-" ? 0.9 : 1.1;
        const cur = editor.surface;
        if (cur.kind === "page") {
          const before = editor.snapshotScene(cur.pageId);
          editor.setObjects(cur.pageId, editor.objectsOf(cur.pageId).map((o) =>
            o.id === editor.selectedObjectId
              ? { ...o, text: { ...o.text, fontSize: Math.max(6, Math.min(200, o.text.fontSize * f)) } }
              : o));
          editor.commitVector(cur.pageId, "objects", before,
            { cells: editor.cellsOf(cur.pageId), objects: editor.objectsOf(cur.pageId) });
          void editor.saveBook();
          bump();
        }
        return;
      }
      const norm = normalizeEvent(e);
      let id = findActionId(combosRef.current, norm);
      if (!id && e.key === "Backspace") id = findActionId(combosRef.current, "Delete");
      if (!id) return;
      e.preventDefault();
      if (id === "edit.undo") { if (e.shiftKey) doRedo(); else doUndo(); }
      else if (id === "edit.redo") doRedo();
      else if (id === "edit.save") void editor.saveAll().then(() => setStatus("saved"));
      else if (id === "edit.copy") copyCurrent(false);
      else if (id === "edit.cut") copyCurrent(true);
      else if (id === "edit.paste") pasteCurrent();
      else if (id === "edit.delete") {
        if (editor.selectionMask) {
          if (eraseSelection(editor)) { setMsg("erased selection"); bump(); }
        }
        else if (editor.selectionShape) {
          eraseShapeSelection(editor, editor.selectionShape);
          setMsg("erased selection"); bump();
        }
        else if (editor.mode === "cells" && editor.selectedCellId) removeSelected();
        else if (editor.mode === "letter" && editor.selectedObjectId) removeSelectedObject();
      } else if (id === "mode.cells") { editor.mode = editor.mode === "cells" ? "draw" : "cells"; bump(); }
      else if (id === "mode.letter") { editor.mode = editor.mode === "letter" ? "draw" : "letter"; bump(); }
      else if (id === "mode.select") { editor.mode = editor.mode === "select" ? "draw" : "select"; bump(); }
      else if (id === "view.fitWidth") fitWidth();
      else if (id === "view.fitHeight") fitHeight();
      else if (id === "view.zoomIn") zoomBy(1.25);
      else if (id === "view.zoomOut") zoomBy(0.8);
      else if (id === "view.rotate") toggleRotation();
      else if (id === "view.panels") setSideOpen((o) => !o);
      else if (id.startsWith("tool.")) {
        if (editor.mode === "draw") {
          const spec = tools[Number(id.slice(5))];
          if (spec) pickTool(spec.id);
        }
      }
    };
    addEventListener("keydown", onKey);
    return () => removeEventListener("keydown", onKey);
  }, [editor]);

  const runExport = async (label: string, fn: () => Promise<void>) => {
    // re-entry guard: a second click while exporting is ignored, so repeated
    // clicks can never queue duplicate downloads (user report 2026-12-08)
    if (exportingRef.current) return;
    exportingRef.current = true;
    setExporting(label);
    setExportProg(null);
    setMsg("exporting…");
    try {
      await fn();
      setMsg("exported");
    } catch (e) {
      setMsg(`export failed: ${String((e as Error)?.message ?? e)}`);
    } finally {
      exportingRef.current = false;
      setExporting(null);
      setExportProg(null);
    }
  };
  const bookName = () => safeFileName(editor.book.meta.title);
  // Page ops: inline on desktop, inside the ⋯ overflow menu below 64rem (DESIGN §6.26).
  // Native <details> = keyboard-accessible dropdown with zero state machinery.
  const overflowRef = useRef<HTMLDetailsElement>(null);
  useEffect(() => {
    const onDocClick = (e: MouseEvent) => {
      const d = overflowRef.current;
      if (d?.open && !d.contains(e.target as Node)) d.open = false;
    };
    document.addEventListener("click", onDocClick);
    return () => document.removeEventListener("click", onDocClick);
  }, []);
  const pageOps: { label: string; disabled?: boolean; fn: () => void | Promise<void> }[] = [
    { label: "− Remove page", disabled: editor.book.pageOrder.length <= 1,
      fn: async () => { await editor.removePage(s.pageId); bump(); } },
    { label: "Duplicate",
      fn: async () => { const id = await editor.duplicatePage(s.pageId); await editor.openPage(id); bump(); } },
    { label: "Template…", fn: () => { setShowTemplates(true); } },
    { label: "Save as template",
      fn: async () => { setSaveTplFor(true); } },
  ];
  /** send bytes to the chosen destination (download or a configured storage system) */
  const deliver = async (name: string, bytes: Uint8Array, mime: string) => {
    if (exportDest === "download") { downloadBytes(bytes, name, mime); return; }
    const t = targets.find((x) => x.cfg.id === exportDest);
    if (!t) throw new Error("storage system not found");
    await t.writeFile(name, bytes, mime);
  };
  const exportPng = () => runExport("PNG", async () => {
    await deliver(`${bookName()}-page.png`, await exportPagePngBytes(editor, editor.activePageId), "image/png");
  });
  const exportCbz = () => runExport("CBZ", async () => {
    await deliver(`${bookName()}.cbz`, await exportBookCbzBytes(editor), "application/vnd.comicbook+zip");
  });
  const exportPdf = () => runExport("PDF", async () => {
    await deliver(`${bookName()}.pdf`,
      await exportBookPdfBytes(editor, {
        dpi: exportDpi, quality: exportQuality,
        onProgress: (done, total) => setExportProg({ done, total }),
      }),
      "application/pdf");
  });
  const exportWebtoon = () => runExport("webtoon PNG", async () => {
    await deliver(`${bookName()}-webtoon.png`, await exportBookWebtoonBytes(editor), "image/png");
  });
  /** desktop only: native Save-as… dialog for the book CBZ */
  const saveToDisk = () => runExport("save to disk", async () => {
    const d = window.gutterpenDesktop;
    if (!d) throw new Error("desktop only");
    const bytes = await exportBookCbzBytes(editor);
    const path = await d.saveFile(`${bookName()}.cbz`, bytes, "application/vnd.comicbook+zip");
    setMsg(path ? `saved to ${path}` : "save cancelled");
  });
  /** email/share the book as a zip (CBZ); falls back to download */
  const shareBook = () => runExport("share", async () => {
    const bytes = await exportBookCbzBytes(editor);
    const name = `${bookName()}.cbz`;
    const file = new File([bytes.slice() as BlobPart], name, { type: "application/vnd.comicbook+zip" });
    const nav = navigator as Navigator & { canShare?: (d: unknown) => boolean };
    if (nav.canShare?.({ files: [file] })) {
      await nav.share({ files: [file], title: editor.book.meta.title });
    } else {
      downloadBytes(bytes, name, "application/vnd.comicbook+zip");
      setMsg("share not supported here — CBZ downloaded (attach it to an email)");
    }
  });
  useEffect(() => {
    if (showExport) void listTargets(editor.store).then(setTargets);
  }, [showExport, editor]);

  /** Resolve the mask for a stamp tool: user pick > pack asset > null (dot fallback). */
  const resolveStampMask = (spec: ToolSpec): StampMask | null => {
    if (userStampId) {
      const picked = userStamps.find((x) => x.id === userStampId);
      if (picked) return stampMasks.current.get(picked.id) ?? null;
    }
    const assetId = spec.stamp?.assetId;
    return assetId ? assetMasks.current.get(assetId) ?? null : null;
  };
  const stampMasks = useRef(new Map<string, StampMask>()); // user stamp id -> decoded mask

  // ---------- per-tool appearance overrides (size/color/spacing/smoothing) ----------
  // Persisted library-wide under tools/overrides.json; applied as a spec clone
  // so the registry/pack originals stay untouched.
  const [toolOverrides, setToolOverrides] = useState<Record<string, Partial<ToolSpec>>>({});
  const [showToolOptions, setShowToolOptions] = useState(false);
  useEffect(() => {
    void readJson<Record<string, Partial<ToolSpec>>>(editor.store, "tools/overrides.json")
      .then((o) => setToolOverrides(o ?? {}));
  }, [editor]);
  // library-wide cell gap (§6.33): remembered in settings/cells.json
  useEffect(() => {
    // user batch: prime the prefs cache so new cells pick up the preferred
    // default line thickness (book override > user default > product default)
    void primePrefs(editor.store, editor.book.meta.id);
    void readJson<{ gap?: number }>(editor.store, CELLS_CONFIG)
      .then((c) => { editor.cellGap = c?.gap ?? DEFAULT_CELL_GAP; bump(); });
  }, [editor, bump]);
  const saveOverrides = (next: Record<string, Partial<ToolSpec>>) => {
    setToolOverrides(next);
    void writeJson(editor.store, "tools/overrides.json", next);
  };
  const applyOverrides = (spec: ToolSpec): ToolSpec => {
    const o = toolOverrides[spec.id];
    return o ? { ...spec, ...o } : spec;
  };

  // effective colour of the active tool — the selection bar's recolor target
  // (§6.38)
  const selColorBase = registry.get(tool);
  const selectionColor = selColorBase ? applyOverrides(selColorBase).color : null;

  // Keep the ACTIVE page in sync with tool state: which tool, its overrides,
  // and the stamp mask. Saving a stamp sets userStampId without a picker
  // `change` event, and opening another surface creates a fresh Page — both
  // previously left the stamp tool stamping fallback dots (fixed 2026-12-08).
  useEffect(() => {
    const spec = registry.get(tool);
    if (!spec) return;
    editor.surface.page.useTool(applyOverrides(spec));
    // BUG-08: resolve through the pack assets too — the old userStampId-only
    // lookup wiped imported pack masks back to the dot fallback
    editor.surface.page.setStampMask(
      spec.renderer === "stamp" ? resolveStampMask(spec) : null);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [editor, tool, userStampId, userStamps, version, toolOverrides, packsVersion]);

  function pickTool(id: string) {
    const spec = applyOverrides(registry.require(id));
    editor.surface.page.useTool(spec);
    editor.surface.page.setStampMask(spec.renderer === "stamp" ? resolveStampMask(spec) : null);
    setTool(id);
  }

  const loadUserStamps = useCallback(async () => {
    const list = await new StampStore(editor.store).list();
    setUserStamps(list);
    // decode masks lazily-but-eagerly-enough: small PNGs
    for (const m of list) {
      if (stampMasks.current.has(m.id)) continue;
      const png = await new StampStore(editor.store).readPng(m.id);
      if (png) {
        const mask = await stampPngToMask(editor.codec, png);
        if (mask) stampMasks.current.set(m.id, mask);
      }
    }
  }, [editor]);
  useEffect(() => { void loadUserStamps(); }, [loadUserStamps, version]);

  const pickUserStamp = async (id: string | null) => {
    setUserStampId(id);
    const spec = registry.get(tool);
    if (spec?.renderer === "stamp") {
      editor.surface.page.setStampMask(id ? stampMasks.current.get(id) ?? null : null);
    }
    bump();
  };

  const importPack = async (file: File) => {
    try {
      const bytes = new Uint8Array(await file.arrayBuffer());
      const { manifest, assets } = importGtoolkit(bytes);
      for (const [assetId, png] of Object.entries(assets)) {
        const mask = await stampPngToMask(editor.codec, png);
        if (mask) assetMasks.current.set(`${manifest.id}:${assetId}`, mask);
      }
      const specs = compilePack(manifest);
      // stamp tools referencing pack assets get their masks under "<pack>:<asset>"
      for (const spec of specs) {
        const assetId = spec.stamp?.assetId;
        if (assetId) spec.stamp = { assetId: `${manifest.id}:${assetId}` };
      }
      registry.register(specs);
      setPacksVersion((v) => v + 1);
      setMsg(`imported pack: ${manifest.name}`);
    } catch (e) {
      setMsg(`import failed: ${String((e as Error)?.message ?? e)}`);
    }
  };

  const saveTemplate = async () => {
    const name = tplNameRef.current?.value.trim();
    if (!name) return;
    await editor.saveAsUserTemplate(name);
    setSaveTplFor(false);
    setMsg("template saved");
  };

  const exportCorePack = () => {
    const bytes = exportGtoolkit(manifestFromSpecs(registry.listPack("core")));
    // BUG-17: shared download helper (deferred revoke — sync revoke races the
    // blob navigation on Safari/Firefox)
    downloadBytes(bytes, "core.gtoolkit", "application/zip");
  };

  async function removeSelected() {
    const before = editor.snapshotScene(s.pageId);
    const next = editor.cellsOf(s.pageId).filter((c) => c.id !== editor.selectedCellId);
    editor.selectedCellId = null;
    editor.setCells(s.pageId, next);
    editor.commitVector(s.pageId, "cells", before,
      { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
    await editor.saveBook();
    bump();
  }

  async function removeSelectedObject() {
    // read the surface fresh: the key handler's closure can hold a stale one
    // after a page switch, which would delete from the wrong page
    const cur = editor.surface;
    if (cur.kind !== "page" || !editor.selectedObjectId) return;
    const selId = editor.selectedObjectId;
    const before = editor.snapshotScene(cur.pageId);
    // BUG-14 / §6.38i: child text dies with its bubble (text is a child of
    // the bubble — deleting the parent deletes the children)
    editor.setObjects(cur.pageId, editor.objectsOf(cur.pageId)
      .filter((o) => o.id !== selId && !(o.kind === "text" && o.parent?.id === selId)));
    editor.commitVector(cur.pageId, "objects", before,
      { cells: editor.cellsOf(cur.pageId), objects: editor.objectsOf(cur.pageId) });
    editor.selectedObjectId = null;
    await editor.saveBook();
    bump();
  }

  // ---------- mode-aware undo (DESIGN §3.4) ----------
  // Raster strokes keep their tile-diff History; cell/letter edits use the
  // editor's vector snapshot stack. Cell-canvas surfaces always undo strokes.
  function doUndo() {
    const sNow = editor.surface;
    if (sNow.kind === "cell" || editor.mode === "draw") editor.surface.page.undo();
    else if (editor.undoVector()) setMsg("undone");
    bump();
  }
  function doRedo() {
    const sNow = editor.surface;
    if (sNow.kind === "cell" || editor.mode === "draw") editor.surface.page.redo();
    else if (editor.redoVector()) setMsg("redone");
    bump();
  }

  // ---------- clipboard (DESIGN §3.3): raster selection + vector objects ----------
  function copyCurrent(cut: boolean) {
    // content-aware ink selection wins (§6.38), then the shape perimeter
    // (§6.37), then the rect selection
    if (editor.selectionMask) {
      if (copyMaskSelection(editor, editor.selectionMask, cut)) setMsg(cut ? "cut" : "copied");
      else setMsg("no ink inside the selection");
      return;
    }
    if (editor.selectionShape) {
      if (copyShapeSelection(editor, editor.selectionShape, cut)) setMsg(cut ? "cut" : "copied");
      else setMsg("no ink inside the selection");
      return;
    }
    if (editor.mode === "select" && editor.selectionRect) {
      if (copySelection(editor, editor.selectionRect, cut)) setMsg(cut ? "cut" : "copied");
      return;
    }
    if (editor.mode === "letter" && editor.selectedObjectId) {
      const o = editor.objectsOf(editor.activePageId).find((x) => x.id === editor.selectedObjectId);
      if (!o) return;
      const kids = editor.objectsOf(editor.activePageId)
        .filter((x) => x.kind === "text" && x.parent?.id === o.id);
      clipboard.set({
        kind: "objects",
        objects: [JSON.parse(JSON.stringify(o)), ...kids.map((k) => JSON.parse(JSON.stringify(k)))],
      });
      if (cut) {
        const beforeCut = editor.snapshotScene(editor.activePageId);
        editor.setObjects(editor.activePageId, editor.objectsOf(editor.activePageId)
          .filter((x) => x.id !== o.id && !(x.kind === "text" && x.parent?.id === o.id)));
        editor.commitVector(editor.activePageId, "cut", beforeCut,
          { cells: editor.cellsOf(editor.activePageId), objects: editor.objectsOf(editor.activePageId) });
        editor.selectedObjectId = null;
        void editor.saveBook();
        bump();
      }
      setMsg(cut ? "cut" : "copied");
    }
  }
  function pasteCurrent() {
    const clip = clipboard.get();
    if (!clip) return;
    if (clip.kind === "raster") {
      if (pasteRasterAt(editor, clipboard.getCursorHint())) setMsg("pasted");
      return;
    }
    const n = pasteObjects(editor, editor.activePageId);
    if (n) { setMsg(`pasted ${n} object${n > 1 ? "s" : ""}`); bump(); }
  }

  async function applyTemplate(templateId: string) {
    const before = editor.snapshotScene(s.pageId);
    await editor.applyTemplate(s.pageId, templateId);
    editor.commitVector(s.pageId, "template", before,
      { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
    setShowTemplates(false);
    bump();
  }

  return (
    <div id="editor" className={sideOpen ? "" : "side-closed"}>
      <div id="topbar">
        <button onClick={async () => { await editor.saveAll(); onExit(); }} title="Back to bookshelf">← Library</button>
        <span className="title">{editor.book.meta.title}</span>
        <span className="sep" />
        <span className="pageops-inline">
          {pageOps.map((op) => (
            <button key={op.label} disabled={op.disabled} onClick={() => void op.fn()}>{op.label}</button>
          ))}
        </span>
        <details className="pageops-overflow" ref={overflowRef} data-overflow-menu>
          <summary data-overflow-toggle title="Page actions" aria-label="Page actions">⋯</summary>
          <div className="overflow-panel">
            {pageOps.map((op) => (
              <button key={op.label} disabled={op.disabled}
                onClick={() => { if (overflowRef.current) overflowRef.current.open = false; void op.fn(); }}>
                {op.label}
              </button>
            ))}
          </div>
        </details>
        <button data-side-toggle title="Toggle side panel (p)" aria-pressed={sideOpen}
          onClick={() => setSideOpen((o) => !o)}>▤</button>
        <RotateToggle />
        <button data-export onClick={() => setShowExport(true)}>Export…</button>
        <span id="msg" data-msg>{msg}</span>
        <span id="status">{s.kind === "cell" ? "CELL CANVAS · " : ""}{status}</span>
      </div>
      <SidePanel editor={editor} version={version} bump={bump}
        onDeleteCell={(pid, cid) => void deleteCellAt(pid, cid)}
        onDuplicateCell={(pid, cid) => void duplicateCellAt(pid, cid)}
        onAddCell={(pid) => setAddCellPage(pid)}
        palette={
          <ToolPalette editor={editor} tool={tool} pickTool={pickTool} bump={bump} cells={cells}
            tools={tools} userStamps={userStamps} userStampId={userStampId}
            onPickUserStamp={(id) => void pickUserStamp(id)}
            onNewStamp={() => setShowStampEditor(true)}
            onOpenPacks={() => setShowPacks(true)}
            onOpenRepeat={() => setShowRepeatBuilder(true)}
            onToggleToolOptions={() => setShowToolOptions((o) => !o)}
            toolOptionsOpen={showToolOptions}
            onLongPressTool={(id) => setToolSettingsFor(id)} />
        } />
      <div id="main">
        <CanvasView editor={editor} version={version} requestRerender={bump} notify={(m) => setMsg(m)}
          onCellOutline={() => setShowCellOutline(true)}
          onTextProps={() => {
            if (editor.selectedObjectId) setTextPropsFor(editor.selectedObjectId);
          }}
          bubbleEditId={bubbleEditId}
          onBubbleEdit={(id) => { setBubbleEditId(id); bump(); }} />
        {editor.selectionMask && (
          <SelectionBar editor={editor} color={selectionColor} bump={bump} setMsg={setMsg} />
        )}
        {bubbleEditId && (
          <div className="row" data-bubble-bar
            style={{ position: "absolute", top: 8, left: "50%", transform: "translateX(-50%)", zIndex: 5 }}>
            <button data-fit-bubble onClick={fitBubble}>Fit to bubble</button>
            <button data-text-props-open onClick={() => {
              const sP = editor.surface;
              if (sP.kind !== "page") return;
              const objsP = editor.objectsOf(sP.pageId);
              const chP = objsP.find((o) =>
                o.kind === "text" && o.parent && o.parent.id === bubbleEditId);
              const bP = objsP.find((o) => o.id === bubbleEditId);
              setTextPropsFor(chP ? chP.id : bP ? bP.id : null);
            }}>Text…</button>
            <button data-bubble-done onClick={() => { setBubbleEditId(null); bump(); }}>Done</button>
          </div>
        )}
        <ToolOptionsPanel tool={tool} toolOverrides={toolOverrides}
          open={showToolOptions} onToggle={() => setShowToolOptions((o) => !o)}
          saveOverrides={saveOverrides} />
      </div>
      <Toolbar doUndo={doUndo} doRedo={doRedo} />
      {textPropsFor && (
        <TextPropsPopup editor={editor} id={textPropsFor} bump={bump}
          onClose={() => setTextPropsFor(null)} />
      )}
      {saveTplFor && (
        <div className="modal-back" onClick={() => setSaveTplFor(false)}>
          <div className="modal" role="dialog" aria-modal="true" aria-label="Save as template"
            onClick={(e) => e.stopPropagation()}>
            <h2>Save as template</h2>
            <input ref={tplNameRef} data-template-name type="text" aria-label="Template name" style={{ width: "100%" }} autoFocus
              defaultValue={`${editor.book.meta.title} layout`}
              onKeyDown={(e) => { if (e.key === "Enter") void saveTemplate(); }} />
            <div className="row spread">
              <button onClick={() => setSaveTplFor(false)}>Cancel</button>
              <button data-save-template onClick={() => void saveTemplate()}>Save</button>
            </div>
          </div>
        </div>
      )}
      {showRepeatBuilder && (
        <RepeatCellBuilder editor={editor} replaceCellId={repeatReplaceId}
          onClose={() => { setShowRepeatBuilder(false); setRepeatReplaceId(null); }}
          onCreated={bump} />
      )}
      {showCellOutline && (
        <CellOutlinePopup editor={editor} bump={bump}
          onClose={() => setShowCellOutline(false)}
          onDrawNew={() => {
            setRepeatReplaceId(editor.selectedCellId);
            setShowCellOutline(false);
            setShowRepeatBuilder(true);
          }} />
      )}
      {addCellPage && (
        <AddCellModal editor={editor} pageId={addCellPage}
          onClose={() => setAddCellPage(null)}
          onCreated={bump}
          onOpenBuilder={() => { setAddCellPage(null); setShowRepeatBuilder(true); }} />
      )}
      {toolSettingsFor && (() => {
        const spec = registry.get(toolSettingsFor);
        if (!spec) return null;
        return (
          <ToolSettingsPopup spec={spec} toolOverrides={toolOverrides}
            saveOverrides={saveOverrides} onClose={() => setToolSettingsFor(null)} />
        );
      })()}
      {showTemplates && (
        <div className="modal-back" onClick={() => setShowTemplates(false)}>
          <div className="modal" role="dialog" aria-modal="true" aria-label="Apply template to this page" onClick={(e) => e.stopPropagation()}>
            <h2>Apply template to this page</h2>
            <TemplatePickerGrid selected="" onSelect={(id) => void applyTemplate(id)} />
            <UserTemplateList editor={editor} onPick={(tpl) => {
              const beforeTpl = editor.snapshotScene(s.pageId);
              editor.setCells(s.pageId, JSON.parse(JSON.stringify(tpl.cells)) as Cell[]);
              editor.commitVector(s.pageId, "template", beforeTpl,
                { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
              editor.selectedCellId = null;
              void editor.saveBook();
              setShowTemplates(false);
              bump();
            }} />
          </div>
        </div>
      )}
      {showStampEditor && (
        <StampEditor store={editor.store} codec={editor.codec}
          onClose={() => setShowStampEditor(false)}
          onSaved={async (meta) => {
            await loadUserStamps();
            setUserStampId(meta.id);
            setShowStampEditor(false);
            setStatus(`stamp saved: ${meta.name}`);
          }} />
      )}
      {showPacks && (
        <div className="modal-back" onClick={() => setShowPacks(false)}>
          <div className="modal" role="dialog" aria-modal="true" aria-label="Tool packs" onClick={(e) => e.stopPropagation()}>
            <h2>Tool packs</h2>
            <div className="row" style={{ flexWrap: "wrap", marginTop: 0 }}>
              {registry.packIds().map((p) => (
                <span key={p} className="sub" style={{ marginRight: 12 }}>{p} · {registry.listPack(p).length} tools</span>
              ))}
            </div>
            <div className="row spread" style={{ marginTop: 14 }}>
              <button onClick={exportCorePack} data-export-pack>Export core pack (.gtoolkit)</button>
              <label style={{ cursor: "pointer" }}>
                Import .gtoolkit
                <input type="file" accept=".gtoolkit,.zip" style={{ display: "none" }} data-import-pack
                  onChange={(e) => {
                    const f = e.target.files?.[0];
                    if (f) void importPack(f);
                    e.target.value = "";
                  }} />
              </label>
            </div>
          </div>
        </div>
      )}
      {showExport && (
        <div className="modal-back" onClick={() => { if (!exporting) setShowExport(false); }}>
          <div className="modal" role="dialog" aria-modal="true" aria-label="Export"
            data-exporting={exporting ? "1" : undefined}
            onClick={(e) => e.stopPropagation()}>
            <h2>Export</h2>
            {exporting && (
              <div className="sub" data-export-progress style={{ marginTop: 0 }}>
                Exporting {exporting}{exportProg ? ` — page ${exportProg.done}/${exportProg.total}…` : "…"}
                {" "}buttons are disabled until it finishes.
              </div>
            )}
            <div className="row" style={{ marginTop: 0 }}>
              <label>to
                <select data-export-dest value={exportDest} onChange={(e) => setExportDest(e.target.value)}>
                  <option value="download">Download to device</option>
                  {targets.map((t) => (
                    <option key={t.cfg.id} value={t.cfg.id} disabled={!t.ready}>
                      {t.label}{t.readyNote ? ` (${t.readyNote})` : ""}
                    </option>
                  ))}
                </select>
              </label>
              <button data-add-storage-link onClick={() => { location.hash = "/storage"; }}>Add storage…</button>
            </div>
            <div className="row spread">
              <span>Current page — PNG (working resolution)</span>
              <button data-export-png disabled={!!exporting} onClick={() => void exportPng()}>PNG</button>
            </div>
            <div className="row spread">
              <span>Whole book — CBZ (comic archive)</span>
              <span className="row" style={{ marginTop: 0 }}>
                <button data-export-share disabled={!!exporting} onClick={() => void shareBook()}>Email / share…</button>
                <button data-export-cbz disabled={!!exporting} onClick={() => void exportCbz()}>CBZ</button>
              </span>
            </div>
            {isDesktop() && (
              <div className="row spread">
                <span>Save the book to this computer… (native dialog)</span>
                <button data-save-disk disabled={!!exporting} onClick={() => void saveToDisk()}>Save to disk…</button>
              </div>
            )}
            <div className="row spread">
              <span>Whole book — webtoon vertical strip (scroll-ready)</span>
              <button data-export-webtoon disabled={!!exporting} onClick={() => void exportWebtoon()}>PNG</button>
            </div>
            <div className="row spread">
              <span>Whole book — PDF</span>
              <span className="row" style={{ marginTop: 0 }}>
                <select data-export-dpi value={exportDpi} onChange={(e) => setExportDpi(Number(e.target.value))}>
                  {[72, 150, 300].map((d) => <option key={d} value={d}>{d} dpi</option>)}
                </select>
                <select data-export-quality value={exportQuality} onChange={(e) => setExportQuality(e.target.value as PdfQuality)}>
                  <option value="high">high</option>
                  <option value="medium">medium</option>
                  <option value="low">low</option>
                </select>
                <button data-export-pdf disabled={!!exporting} onClick={() => void exportPdf()}>PDF</button>
              </span>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

/** View controls (user request 2026-12-08): fit width/height, zoom ±, percent dropdown. */
function ViewControls() {
  const [pct, setPct] = useState(percent());
  useEffect(() => subscribeView(() => setPct(percent())), []);
  const options = [10, 25, 50, 75, 100, 150, 200, 400, 800];
  const listed = options.includes(pct);
  return (
    <span className="viewctl" data-view-controls>
      <button data-fit-width title="Fit sheet to width ( [ )" onClick={() => fitWidth()}>Fit W</button>
      <button data-fit-height title="Fit sheet to height ( ] )" onClick={() => fitHeight()}>Fit H</button>
      <button data-zoom-out title="Zoom out ( - )" onClick={() => zoomBy(0.8)}>−</button>
      <select data-zoom-percent value={listed ? String(pct) : "custom"} title="Zoom level"
        onChange={(e) => { if (e.target.value !== "custom") setPercent(Number(e.target.value)); }}>
        {!listed && <option value="custom">{pct}%</option>}
        {options.map((o) => <option key={o} value={String(o)}>{o}%</option>)}
      </select>
      <button data-zoom-in title="Zoom in ( = )" onClick={() => zoomBy(1.25)}>+</button>
    </span>
  );
}

/** Tool palette: modes, tools, stamp/packs/options and the contextual
 * controls — rendered inside the sidebar's collapsible accordion (§6.30). */
/** GIMP-style square glyph for a tool button (§6.32): stylised silhouettes in
 *  currentColor; pack tools fall back to a droplet. */
/** Selection effects toolbar (§6.38, user request 2026-12-08): floats over
 *  the canvas while a content-aware ink selection exists — grow/shrink,
 *  recolor (current tool colour), invert, flip, rotate, stretch, clear.
 *  Every button reports through the status line. */
function SelectionBar({ editor, color, bump, setMsg }: {
  editor: BookEditor; color: { r: number; g: number; b: number } | null;
  bump(): void; setMsg(m: string): void;
}) {
  const run = (label: string, fn: () => boolean) => {
    if (fn()) { setMsg(label); bump(); } else setMsg("nothing to transform");
  };
  return (
    <div id="selection-bar" data-selection-bar>
      <button title="Grow the selection" onClick={() => run("grew selection", () => growSelection(editor))}>⤢</button>
      <button title="Shrink the selection" onClick={() => run("shrank selection", () => shrinkSelection(editor))}>⤡</button>
      {/* colour chooser (§6.38b): opens the native picker; recolors on confirm */}
      <input id="selection-color" type="color"
        title="Choose the colour to recolor the selection with"
        value={color ? rgbHex(color) : "#000000"}
        onChange={(e) => run("recolored", () => recolorSelection(editor, hexRgb(e.target.value)))} />
      <button title="Invert colours" onClick={() => run("inverted", () => invertSelection(editor))}>◐</button>
      <button title="Flip horizontal" onClick={() => run("flipped horizontally", () => flipSelection(editor, "h"))}>⇄</button>
      <button title="Flip vertical" onClick={() => run("flipped vertically", () => flipSelection(editor, "v"))}>⇅</button>
      <button title="Rotate 90°" onClick={() => run("rotated", () => rotateSelection(editor, 90))}>⟳</button>
      <button title="Stretch wider" onClick={() => run("stretched wider", () => stretchSelection(editor, 1.25, 1))}>↔</button>
      <button title="Stretch taller" onClick={() => run("stretched taller", () => stretchSelection(editor, 1, 1.25))}>↕</button>
      <button title="Clear selection" onClick={() => { clearSelection(editor); setMsg("selection cleared"); bump(); }}>✕</button>
    </div>
  );
}

/** Cell-outline popup (§6.38f): opened by long-pressing the selected cell's
 *  knob — thickness, colour, pattern, texture, switching to a saved segment
 *  template, or drawing a new segment (replace mode). Every border edit is
 *  one undo step, like the palette's border controls. */
function CellOutlinePopup({ editor, bump, onClose, onDrawNew }: {
  editor: BookEditor; bump(): void; onClose(): void; onDrawNew(): void;
}) {
  const [templates, setTemplates] = useState<CellTemplate[]>([]);
  const [tplId, setTplId] = useState("");
  const cell = editor.cellsOf(editor.activePageId)
    .find((x) => x.id === editor.selectedCellId) ?? null;
  useEffect(() => {
    void new CellTemplateStore(editor.store).list().then(setTemplates);
  }, [editor]);
  useEffect(() => { if (!cell) onClose(); }, [cell]);
  if (!cell) return null;
  const pageId = editor.activePageId;
  const patch = (p: Partial<Cell["border"]>) => {
    const before = editor.snapshotScene(pageId);
    editor.setCells(pageId, editor.cellsOf(pageId).map((c) =>
      c.id === cell.id ? { ...c, border: { ...c.border, ...p } } : c));
    editor.commitVector(pageId, "style", before,
      { cells: editor.cellsOf(pageId), objects: editor.objectsOf(pageId) });
    void editor.saveBook();
    bump();
  };
  const applyTemplate = () => {
    const t = templates.find((x) => x.id === tplId);
    if (!t) return;
    const before = editor.snapshotScene(pageId);
    const cells = editor.cellsOf(pageId);
    const i = cells.findIndex((c) => c.id === cell.id);
    if (i >= 0) {
      // the saved segment's built shape replaces this cell's outline,
      // fitted to the box it already occupies
      cells[i] = { ...cells[i], shape: fitShapeToBox(buildRepeatCell(t.spec), shapeBounds(cells[i].shape)) };
      editor.setCells(pageId, cells);
      editor.commitVector(pageId, "cells", before,
        { cells: editor.cellsOf(pageId), objects: editor.objectsOf(pageId) });
      void editor.saveBook();
    }
    bump();
    onClose();
  };
  return (
    <div className="modal-back" onClick={onClose}>
      <div className="modal" role="dialog" aria-modal="true" aria-label="Cell outline"
        data-cell-outline-popup onClick={(e) => e.stopPropagation()}>
        <h2>Cell outline</h2>
        <div className="row" role="radiogroup" aria-label="Line thickness preset" data-outline-presets>
          {CELL_BORDER_PRESETS.map((pr) => (
            <label key={pr.id}>
              <input type="radio" name="outline-width-preset" data-outline-preset={pr.id}
                checked={cell.border.width === pr.width} onChange={() => patch({ width: pr.width })} />
              {pr.id} ({pr.width})
            </label>
          ))}
        </div>
        <div className="row" style={{ flexWrap: "wrap", marginTop: 0 }}>
          <label>thickness
            <input type="number" data-outline-width min={1} max={48} value={cell.border.width}
              onChange={(e) => patch({ width: Math.max(1, Math.min(48, Number(e.target.value) || 1)) })} />
          </label>
          <label>color
            <input type="color" data-outline-color value={rgbHex(cell.border.color)}
              onChange={(e) => patch({ color: hexRgb(e.target.value) })} />
          </label>
          <label>pattern
            <select data-outline-style value={cell.border.style}
              onChange={(e) => patch({ style: e.target.value as Cell["border"]["style"] })}>
              <option value="solid">solid</option>
              <option value="dashed">dashed</option>
              <option value="calligraphy">calligraphy</option>
              <option value="jagged">jagged</option>
              <option value="none">none</option>
            </select>
          </label>
          <label>texture
            <select data-outline-texture value={cell.border.texture ? "textured" : "smooth"}
              onChange={(e) => patch({ texture: e.target.value === "textured" })}>
              <option value="smooth">smooth</option>
              <option value="textured">textured</option>
            </select>
          </label>
        </div>
        <div className="row">
          <label style={{ flex: 1 }}>segment template
            <select data-outline-template value={tplId} onChange={(e) => setTplId(e.target.value)} style={{ width: "100%" }}>
              <option value="">(select a saved segment…)</option>
              {templates.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
            </select>
          </label>
          <button data-outline-apply disabled={!tplId} onClick={applyTemplate}>Apply</button>
        </div>
        <div className="row spread">
          <span className="sub">Or sketch a new segment border for this cell.</span>
          <button data-outline-draw onClick={onDrawNew}>Draw new…</button>
        </div>
        <div className="row spread">
          <span />
          <button onClick={onClose}>Done</button>
        </div>
      </div>
    </div>
  );
}

function ToolIcon({ spec }: { spec: ToolSpec }) {
  const st = {
    stroke: "currentColor", strokeWidth: 1.7, fill: "none",
    strokeLinecap: "round" as const, strokeLinejoin: "round" as const,
  };
  const svg = (children: ReactNode) => (
    <svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true">{children}</svg>
  );
  switch (spec.id) {
    case "core.pen":
      return svg(<><path {...st} d="M12 3c3 4 5 6.5 5 9a5 5 0 0 1-10 0c0-2.5 2-5 5-9z" />
        <path {...st} d="M12 12v6" /><circle cx="12" cy="10.5" r="1.2" fill="currentColor" /></>);
    case "core.pencil":
      return svg(<><path {...st} d="M5 19l1.2-4.2L15.5 5.5l3 3L9.2 17.8z" />
        <path {...st} d="M13.5 7.5l3 3" /></>);
    case "core.brush":
      return svg(<><path {...st} d="M14 4l6 6" />
        <circle cx="8.5" cy="15.5" r="4.2" fill="currentColor" stroke="none" />
        <path {...st} d="M11.5 12.5l2.5-2.5" /></>);
    case "core.eraser":
      return svg(<><rect {...st} x="5" y="12" width="13" height="7" rx="1.5"
        transform="rotate(-32 11.5 15.5)" /><path {...st} d="M9.5 18.5l6-9" /></>);
    case "core.fill":
      return svg(<><path {...st} d="M7.5 4.5l8.5 8.5-5 5-8.5-8.5z" />
        <path {...st} d="M17.5 14.5c1.4 1.9 2.3 3.1 2.3 4.3a2.3 2.3 0 0 1-4.6 0c0-1.2.9-2.4 2.3-4.3z" /></>);
    case "core.pastel":
      return svg(<><path {...st} d="M7 17L15 9" strokeWidth={5} />
        <circle cx="17.5" cy="6.5" r="1.6" fill="currentColor" stroke="none" /></>);
    case "core.chalk":
      return svg(<><path {...st} d="M7 17L15 9" strokeWidth={5} />
        <circle cx="19" cy="15" r="1" fill="currentColor" stroke="none" />
        <circle cx="5" cy="8" r="1" fill="currentColor" stroke="none" /></>);
    case "core.flatbrush":
      return svg(<><path {...st} d="M15 3l6 6" />
        <rect {...st} x="5.5" y="12.5" width="10" height="5" rx="1" transform="rotate(-45 10.5 15)" /></>);
    case "core.airbrush":
      return svg(<><path {...st} d="M5 17l4.5-4.5 3 3L8 20z" />
        <circle cx="14" cy="8" r="1" fill="currentColor" stroke="none" />
        <circle cx="18" cy="6" r="1" fill="currentColor" stroke="none" />
        <circle cx="17" cy="11" r="1" fill="currentColor" stroke="none" /></>);
    case "core.stamp":
      return svg(<><circle {...st} cx="12" cy="7" r="3" />
        <path {...st} d="M12 10v5" /><rect {...st} x="6" y="16" width="12" height="4" rx="1" /></>);
    case "core.smudge":
      // fingertip swirl — pixels pushed along the stroke (§6.37)
      return svg(<><path {...st} d="M7 13a5 5 0 0 1 10 0c0 4-3 5-3 7" />
        <path {...st} d="M10.5 13a1.5 1.5 0 0 1 3 0c0 2-1 2.5-1 4" />
        <path {...st} d="M12 13v0.01" /></>);
    case "core.magic":
      // wand + sparkle: click a shape to select its perimeter (§6.37)
      return svg(<><path {...st} d="M5 19L14 10" />
        <path fill="currentColor" stroke="none"
          d="M17 3l1.2 2.8L21 7l-2.8 1.2L17 11l-1.2-2.8L13 7l2.8-1.2z" /></>);
    default:
      return svg(<path {...st} d="M12 3c3 4.5 6 7.5 6 11a6 6 0 0 1-12 0c0-3.5 3-6.5 6-11z" />);
  }
}

/** Slide-out vertical tool-options panel on the right of the drawing area
 *  (§6.32): the current tool's colour/size/spacing/smoothing plus its
 *  renderer-specific controls. Same persisted per-tool override mechanism as
 *  the old modal; slides via transform so the canvas never reflows. */
function ToolOptionsPanel({ tool, toolOverrides, open, onToggle, saveOverrides }: {
  tool: string; toolOverrides: Record<string, Partial<ToolSpec>>;
  open: boolean; onToggle(): void;
  saveOverrides(next: Record<string, Partial<ToolSpec>>): void;
}) {
  const base = registry.get(tool);
  if (!base) return null;
  const o = toolOverrides[base.id];
  const eff: ToolSpec = o ? { ...base, ...o } : base;
  const patch = (p: Partial<ToolSpec>) =>
    saveOverrides({ ...toolOverrides, [base.id]: { ...toolOverrides[base.id], ...p } });
  return (
    <>
      <button className="tool-tab" data-tool-tab title="Tool options" aria-label="Toggle tool options panel"
        aria-expanded={open} hidden={open} onClick={onToggle}>⚙</button>
      <div className="tool-panel" data-tool-options-panel data-open={open ? "true" : "false"}
        role="group" aria-label={`Tool options for ${base.name}`}
        inert={!open ? true : undefined}>
        <div className="row spread" style={{ marginTop: 0 }}>
          <span className="row" style={{ marginTop: 0, gap: 6, color: "#d7dce3" }}>
            <ToolIcon spec={base} /> <b>{base.name}</b>
          </span>
          <button data-tool-options-close title="Close panel" aria-label="Close tool options panel"
            onClick={onToggle}>✕</button>
        </div>
        <label>size · {eff.baseSize}px
          <input type="range" data-tool-size min={1} max={80} value={eff.baseSize}
            onChange={(e) => patch({ baseSize: Number(e.target.value) })} />
        </label>
        <label>color
          <input type="color" data-tool-color value={rgbHex(eff.color)}
            onChange={(e) => patch({ color: hexRgb(e.target.value) })} />
        </label>
        <label>spacing · {eff.spacing.toFixed(2)}
          <input type="range" data-tool-spacing min={1} max={100} value={Math.round(eff.spacing * 100)}
            onChange={(e) => patch({ spacing: Number(e.target.value) / 100 })} />
        </label>
        <label>smoothing · {(eff.smoothing ?? 0).toFixed(2)}
          <input type="range" data-tool-smoothing min={0} max={90} value={Math.round((eff.smoothing ?? 0) * 100)}
            onChange={(e) => patch({ smoothing: Number(e.target.value) / 100 })} />
        </label>
        {base.renderer === "textured" && (
          <label>grain · {(eff.textureJitter ?? 0).toFixed(2)}
            <input type="range" data-tool-grain min={0} max={100} value={Math.round((eff.textureJitter ?? 0) * 100)}
              onChange={(e) => patch({ textureJitter: Number(e.target.value) / 100 })} />
          </label>
        )}
        {base.renderer === "ribbon" && (
          <label>flatness · {(eff.ribbon?.ratio ?? 2.5).toFixed(1)}×
            <input type="range" data-tool-flatness min={10} max={50} value={Math.round((eff.ribbon?.ratio ?? 2.5) * 10)}
              onChange={(e) => patch({ ribbon: { ratio: Number(e.target.value) / 10 } })} />
          </label>
        )}
        {base.renderer === "spray" && (
          <label>density · {eff.spray?.density ?? 24}
            <input type="range" data-tool-density min={4} max={60} value={eff.spray?.density ?? 24}
              onChange={(e) => patch({ spray: { flow: eff.spray?.flow ?? 0.3, density: Number(e.target.value) } })} />
          </label>
        )}
        {base.renderer === "fill" && (
          <label>tolerance · {eff.fillTolerance ?? 32}
            <input type="range" data-tool-tolerance min={0} max={128} value={eff.fillTolerance ?? 32}
              onChange={(e) => patch({ fillTolerance: Number(e.target.value) })} />
          </label>
        )}
        <button data-tool-reset onClick={() => {
          const next = { ...toolOverrides };
          delete next[base.id];
          saveOverrides(next);
        }}>Reset to defaults</button>
      </div>
    </>
  );
}

/** Long-press tool settings popup (§6.36): roomy dialog with the tool's
 *  size/colour/spacing/smoothing + renderer-specific controls and reset.
 *  Clicking off it (backdrop), Escape, ✕ or Done closes; controls inside
 *  stay usable. Same persisted per-tool overrides as the slide-out panel. */
function ToolSettingsPopup({ spec, toolOverrides, saveOverrides, onClose }: {
  spec: ToolSpec; toolOverrides: Record<string, Partial<ToolSpec>>;
  saveOverrides(next: Record<string, Partial<ToolSpec>>): void;
  onClose(): void;
}) {
  const o = toolOverrides[spec.id];
  const eff: ToolSpec = o ? { ...spec, ...o } : spec;
  const patch = (p: Partial<ToolSpec>) =>
    saveOverrides({ ...toolOverrides, [spec.id]: { ...toolOverrides[spec.id], ...p } });
  return (
    <div className="modal-back" onClick={onClose}>
      <div className="modal tool-settings" data-tool-settings-popup role="dialog" aria-modal="true"
        aria-label={`Settings for ${spec.name}`} onClick={(e) => e.stopPropagation()}>
        <div className="row spread" style={{ marginTop: 0 }}>
          <span className="row" style={{ marginTop: 0, gap: 8, color: "#d7dce3" }}>
            <ToolIcon spec={spec} /> <b>{spec.name} settings</b>
          </span>
          <button aria-label="Close settings" title="Close" onClick={onClose}>✕</button>
        </div>
        <div className="ts-grid">
          <label>size · {eff.baseSize}px
            <input type="range" min={1} max={80} value={eff.baseSize}
              onChange={(e) => patch({ baseSize: Number(e.target.value) })} />
          </label>
          <label>color
            <input type="color" value={rgbHex(eff.color)}
              onChange={(e) => patch({ color: hexRgb(e.target.value) })} />
          </label>
          <label>spacing · {eff.spacing.toFixed(2)}
            <input type="range" min={1} max={100} value={Math.round(eff.spacing * 100)}
              onChange={(e) => patch({ spacing: Number(e.target.value) / 100 })} />
          </label>
          <label>smoothing · {(eff.smoothing ?? 0).toFixed(2)}
            <input type="range" min={0} max={90} value={Math.round((eff.smoothing ?? 0) * 100)}
              onChange={(e) => patch({ smoothing: Number(e.target.value) / 100 })} />
          </label>
          {spec.renderer === "textured" && (
            <label>grain · {(eff.textureJitter ?? 0).toFixed(2)}
              <input type="range" min={0} max={100} value={Math.round((eff.textureJitter ?? 0) * 100)}
                onChange={(e) => patch({ textureJitter: Number(e.target.value) / 100 })} />
            </label>
          )}
          {spec.renderer === "ribbon" && (
            <label>flatness · {(eff.ribbon?.ratio ?? 2.5).toFixed(1)}×
              <input type="range" min={10} max={50} value={Math.round((eff.ribbon?.ratio ?? 2.5) * 10)}
                onChange={(e) => patch({ ribbon: { ratio: Number(e.target.value) / 10 } })} />
            </label>
          )}
          {spec.renderer === "spray" && (
            <label>density · {eff.spray?.density ?? 24}
              <input type="range" min={4} max={60} value={eff.spray?.density ?? 24}
                onChange={(e) => patch({ spray: { flow: eff.spray?.flow ?? 0.3, density: Number(e.target.value) } })} />
            </label>
          )}
          {spec.renderer === "fill" && (
            <label>tolerance · {eff.fillTolerance ?? 32}
              <input type="range" min={0} max={128} value={eff.fillTolerance ?? 32}
                onChange={(e) => patch({ fillTolerance: Number(e.target.value) })} />
            </label>
          )}
        </div>
        <div className="row spread" style={{ marginTop: 12 }}>
          <button data-ts-reset onClick={() => {
            const next = { ...toolOverrides };
            delete next[spec.id];
            saveOverrides(next);
          }}>Reset to defaults</button>
          <button className="active" onClick={onClose}>Done</button>
        </div>
      </div>
    </div>
  );
}

function ToolPalette({ editor, tool, pickTool, bump, cells, tools, userStamps, userStampId, onPickUserStamp, onNewStamp, onOpenPacks, onOpenRepeat, onToggleToolOptions, toolOptionsOpen, onLongPressTool }: {
  editor: BookEditor; tool: string; pickTool(id: string): void; bump(): void; cells: Cell[];
  tools: ToolSpec[]; userStamps: StampMeta[]; userStampId: string | null;
  onPickUserStamp(id: string | null): void; onNewStamp(): void; onOpenPacks(): void;
  onOpenRepeat(): void; onToggleToolOptions(): void; toolOptionsOpen: boolean;
  onLongPressTool(id: string): void;
}) {
  const s = editor.surface;
  const selected = cells.find((c) => c.id === editor.selectedCellId);
  const activeSpec = tools.find((t) => t.id === tool);
  // §6.36: long-press a tool button (450ms, no movement) opens its settings
  // popup; a quick tap still selects the tool
  const pressTimer = useRef<number | null>(null);
  const pressStart = useRef<{ x: number; y: number } | null>(null);
  const pressFired = useRef(false);
  const endPress = () => {
    if (pressTimer.current !== null) { clearTimeout(pressTimer.current); pressTimer.current = null; }
    pressStart.current = null;
  };
  useEffect(() => () => { if (pressTimer.current !== null) clearTimeout(pressTimer.current); }, []);
  const startPress = (e: React.PointerEvent, id: string) => {
    if (e.pointerType === "mouse" && e.button !== 0) return;
    pressFired.current = false;
    pressStart.current = { x: e.clientX, y: e.clientY };
    if (pressTimer.current !== null) clearTimeout(pressTimer.current);
    pressTimer.current = window.setTimeout(() => {
      pressFired.current = true;
      pressStart.current = null;
      onLongPressTool(id);
    }, 450);
  };
  const movePress = (e: React.PointerEvent) => {
    if (!pressStart.current) return;
    if (Math.hypot(e.clientX - pressStart.current.x, e.clientY - pressStart.current.y) > 10) endPress();
  };
  /** Patch the selected cell's border (width/color/nib) — one undo step per gesture. */
  const updateBorder = (patch: Partial<Cell["border"]>) => {
    if (!selected) return;
    const before = editor.snapshotScene(s.pageId);
    const next = cells.map((c) => c.id === selected.id
      ? { ...c, border: { ...c.border, ...patch } } : c);
    editor.setCells(s.pageId, next);
    editor.commitVector(s.pageId, "cells", before,
      { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
    void editor.saveBook(); bump();
  };
  return (
    <div id="tool-palette">
      {s.kind === "page" && (
        <>
          <button className={editor.mode === "draw" ? "active" : ""} onClick={() => { editor.mode = "draw"; bump(); }}>✏️ Draw</button>
          <button className={editor.mode === "cells" ? "active" : ""} onClick={() => { editor.mode = "cells"; bump(); }}>▦ Cells</button>
          <button data-repeat-cell onClick={() => { editor.mode = "cells"; bump(); onOpenRepeat(); }}>◫ Custom cell…</button>
          <button className={editor.mode === "letter" ? "active" : ""} data-letter-mode onClick={() => { editor.mode = "letter"; bump(); }}>💬 Letter</button>
          <button className={editor.mode === "select" ? "active" : ""} data-select-mode onClick={() => { editor.mode = "select"; bump(); }}>▭ Select</button>
          <span className="sep" />
        </>
      )}
      {s.kind === "page" && (
        <span className="zrow">
          <button data-gear title="Preferences" aria-label="Preferences"
            onClick={() => { location.hash = `/settings?book=${editor.book.meta.id}`; }}>⚙</button>
          <button data-cell-front title="Bring to front" aria-label="Bring selected cell to front"
            disabled={!selected} onClick={() => { reorderCell(editor, 1); bump(); }}>⤒ Front</button>
          <button data-cell-back title="Send to back" aria-label="Send selected cell to back"
            disabled={!selected} onClick={() => { reorderCell(editor, -1); bump(); }}>⤓ Back</button>
          <label>gap
            <input type="number" data-cell-gap min={0} max={32}
              value={editor.cellGap}
              onChange={(e) => {
                const v = Math.max(0, Math.min(32, Number(e.target.value) || 0));
                editor.cellGap = v;
                void writeJson(editor.store, CELLS_CONFIG, { gap: v });
                bump();
              }} />
          </label>
        </span>
      )}
      {s.kind === "cell" && (
        <>
          <button className="active" onClick={async () => { await editor.openPage(s.pageId); bump(); }}>← Back to page</button>
          <span className="sep" />
        </>
      )}
      {(s.kind === "page" && editor.mode === "draw") || s.kind === "cell" ? (
        <>
          <div className="tool-grid">
            {tools.map((spec) => (
              <button key={spec.id} className={tool === spec.id ? "active" : ""} data-tool={spec.id}
                title={spec.name} aria-label={spec.name} aria-pressed={tool === spec.id}
                onPointerDown={(e) => startPress(e, spec.id)}
                onPointerUp={endPress}
                onPointerLeave={endPress}
                onPointerMove={movePress}
                onContextMenu={(e) => e.preventDefault()}
                onClick={() => {
                  // a fired long-press suppresses the select click that follows
                  if (pressFired.current) { pressFired.current = false; return; }
                  pickTool(spec.id);
                }}>
                <ToolIcon spec={spec} />
              </button>
            ))}
          </div>
          {activeSpec?.renderer === "stamp" && (
            <>
              <span className="sep" />
              <label>stamp
                <select value={userStampId ?? ""} data-stamp-picker
                  onChange={(e) => onPickUserStamp(e.target.value || null)}>
                  <option value="">(dot)</option>
                  {userStamps.map((st) => <option key={st.id} value={st.id}>{st.name}</option>)}
                </select>
              </label>
              <button onClick={onNewStamp} data-new-stamp>＋ Stamp…</button>
            </>
          )}
          <span className="sep" />
          <button onClick={onOpenPacks} data-packs>Packs…</button>
          <button onClick={onToggleToolOptions} data-tool-options aria-pressed={toolOptionsOpen}
            title="Tool options panel (color, size, spacing…)">⚙ Options…</button>
        </>
      ) : editor.mode === "letter" ? (
        <LetterControls editor={editor} bump={bump} />
      ) : editor.mode === "select" ? (
        <span style={{ color: "#7d8694" }}>
          drag = select region · Ctrl+C copy · Ctrl+X cut · Ctrl+V paste into any drawing (page or cell canvas)
        </span>
      ) : (
        <>
          <span style={{ color: "#7d8694" }}>
            {selected ? "drag body=move · edge=resize · handles=vertices · rotate handle=turn view · alt-drag/wheel=cell view · dbl-click=open · Del=remove"
              : "click a cell · drag empty space = new freehand cell"}
          </span>
          {selected && (
            <>
              <span className="sep" />
              <label>border
                <select data-cell-border-style value={selected.border.style} onChange={(e) => {
                  const before = editor.snapshotScene(s.pageId);
                  const next = cells.map((c) => c.id === selected.id
                    ? { ...c, border: { ...c.border, style: e.target.value as Cell["border"]["style"] } } : c);
                  editor.setCells(s.pageId, next);
                  editor.commitVector(s.pageId, "cells", before,
                    { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
                  void editor.saveBook(); bump();
                }}>
                  {["solid", "calligraphy", "jagged", "dashed", "none"].map((x) => <option key={x}>{x}</option>)}
                </select>
              </label>
              <label>width
                <input type="number" data-cell-border-width min={1} max={48} value={selected.border.width}
                  onChange={(e) => updateBorder({ width: Math.max(1, Math.min(48, Number(e.target.value) || 1)) })} />
              </label>
              <label>color
                <input type="color" data-cell-border-color value={rgbHex(selected.border.color)}
                  onChange={(e) => updateBorder({ color: hexRgb(e.target.value) })} />
              </label>
              {selected.border.style === "calligraphy" && (
                <label>nib
                  <input type="range" data-cell-nib-angle min={0} max={180}
                    value={Math.round(((selected.border.nibAngle ?? Math.PI / 4) * 180) / Math.PI)}
                    onChange={(e) => updateBorder({ nibAngle: (Number(e.target.value) * Math.PI) / 180 })} />
                </label>
              )}
              <label>clip
                <input type="checkbox" checked={selected.clipOverlying} onChange={(e) => {
                  const before = editor.snapshotScene(s.pageId);
                  const next = cells.map((c) => c.id === selected.id ? { ...c, clipOverlying: e.target.checked } : c);
                  editor.setCells(s.pageId, next);
                  editor.commitVector(s.pageId, "cells", before,
                    { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
                  void editor.saveBook(); bump();
                }} />
              </label>
            </>
          )}
        </>
      )}
    </div>
  );
}

/** Slim bottom bar: history + view controls only — the tool palette lives in
 * the sidebar accordion (user request 2026-12-08, §6.30). */
function Toolbar({ doUndo, doRedo }: { doUndo(): void; doRedo(): void }) {
  return (
    <div id="toolbar">
      <button onClick={doUndo} title="Ctrl+Z">Undo</button>
      <button onClick={doRedo} title="Ctrl+Shift+Z / Ctrl+Y">Redo</button>
      <span className="sep" />
      <ViewControls />
    </div>
  );
}

const rgbHex = (c: { r: number; g: number; b: number }) =>
  "#" + [c.r, c.g, c.b].map((v) => Math.max(0, Math.min(255, Math.round(v))).toString(16).padStart(2, "0")).join("");

/** z-order op (§6.31): move the selected cell to front/back of the paint
 *  order (array order = back-to-front). Vector-undoable. */
function reorderCell(editor: BookEditor, dir: 1 | -1): void {
  const pageId = editor.activePageId;
  const id = editor.selectedCellId;
  if (!id) return;
  const cells = [...editor.cellsOf(pageId)];
  const i = cells.findIndex((c) => c.id === id);
  if (i < 0) return;
  const before = editor.snapshotScene(pageId);
  const [c] = cells.splice(i, 1);
  cells.splice(dir === 1 ? cells.length : 0, 0, c);
  editor.setCells(pageId, cells);
  editor.commitVector(pageId, "cells", before,
    { cells: editor.cellsOf(pageId), objects: editor.objectsOf(pageId) });
  void editor.saveBook();
}

/** Stock cell shapes for the add-cell popup (§6.31), centred on (cx, cy). */
function stockShape(
  kind: "rect" | "ellipse" | "polygon" | "triangle" | "trapezoid",
  cx: number, cy: number,
): CellShape {
  if (kind === "rect" || kind === "ellipse") {
    return { kind, points: [{ x: cx - 240, y: cy - 180 }, { x: cx + 240, y: cy + 180 }] };
  }
  // §6.38d: triangle + trapezoid presets (vertex-editable polygons)
  if (kind === "triangle") {
    return {
      kind: "polygon",
      points: [{ x: cx, y: cy - 210 }, { x: cx + 200, y: cy + 130 }, { x: cx - 200, y: cy + 130 }],
    };
  }
  if (kind === "trapezoid") {
    return {
      kind: "polygon",
      points: [
        { x: cx - 130, y: cy - 170 }, { x: cx + 130, y: cy - 170 },
        { x: cx + 230, y: cy + 170 }, { x: cx - 230, y: cy + 170 },
      ],
    };
  }
  const points: Pt[] = [];
  for (let i = 0; i < 6; i++) {
    const a = (Math.PI / 3) * i - Math.PI / 2;
    points.push({ x: cx + Math.cos(a) * 200, y: cy + Math.sin(a) * 200 });
  }
  return { kind: "polygon", points };
}

/** Translate a shape so its bounding-box centre lands on (cx, cy). */
function centerShape(shape: CellShape, cx: number, cy: number): CellShape {
  const b = shapeBounds(shape);
  const dx = cx - (b.x + b.w / 2), dy = cy - (b.y + b.h / 2);
  return { ...shape, points: shape.points.map((p) => ({ x: p.x + dx, y: p.y + dy })) };
}

/** Add-cell popup (§6.31): stock shapes, saved custom templates, and a link
 *  into the repeat-cell builder for new customs. */
function AddCellModal({ editor, pageId, onClose, onCreated, onOpenBuilder }: {
  editor: BookEditor; pageId: string;
  onClose(): void; onCreated(): void; onOpenBuilder(): void;
}) {
  const [templates, setTemplates] = useState<CellTemplate[]>([]);
  const [tplId, setTplId] = useState("");
  useEffect(() => {
    void new CellTemplateStore(editor.store).list().then(setTemplates);
  }, [editor]);

  const add = (shape: CellShape) => {
    const before = editor.snapshotScene(pageId);
    const n = editor.cellsOf(pageId).length;
    const cell = makeCell(newCellId(), centerShape(shape, PAGE_W / 2 + (n % 5) * 24, PAGE_H / 2 + (n % 5) * 24),
      { border: { ...defaultBorder(), width: cachedBorderWidth() } });
    editor.setCells(pageId, [...editor.cellsOf(pageId), cell]);
    editor.selectedCellId = cell.id;
    // land in the cells designer so the new cell is visibly selected and
    // draggable right away (§6.38c — user report: "created a cell but I
    // can't select and move it"; in draw mode a drag only paints)
    editor.mode = "cells";
    editor.commitVector(pageId, "cells", before,
      { cells: editor.cellsOf(pageId), objects: editor.objectsOf(pageId) });
    void editor.saveBook();
    onCreated();
    onClose();
  };

  return (
    <div className="modal-back" onClick={onClose}>
      <div className="modal" role="dialog" aria-modal="true" aria-label="Add cell" onClick={(e) => e.stopPropagation()}>
        <h2>Add cell</h2>
        <div className="row" style={{ flexWrap: "wrap", marginTop: 0 }}>
          <button data-add-shape="rect" onClick={() => add(stockShape("rect", PAGE_W / 2, PAGE_H / 2))}>▭ Rect</button>
          <button data-add-shape="ellipse" onClick={() => add(stockShape("ellipse", PAGE_W / 2, PAGE_H / 2))}>◯ Ellipse</button>
          <button data-add-shape="polygon" onClick={() => add(stockShape("polygon", PAGE_W / 2, PAGE_H / 2))}>⬡ Polygon</button>
          <button data-add-shape="triangle" onClick={() => add(stockShape("triangle", PAGE_W / 2, PAGE_H / 2))}>△ Triangle</button>
          <button data-add-shape="trapezoid" onClick={() => add(stockShape("trapezoid", PAGE_W / 2, PAGE_H / 2))}>▱ Trapezoid</button>
        </div>
        <div className="row">
          <label style={{ flex: 1 }}>custom cell
            <select data-add-custom value={tplId} onChange={(e) => setTplId(e.target.value)} style={{ width: "100%" }}>
              <option value="">(select a saved custom…)</option>
              {templates.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
            </select>
          </label>
          <button data-add-custom-go disabled={!tplId}
            onClick={() => {
              const t = templates.find((x) => x.id === tplId);
              if (t) add(buildRepeatCell(t.spec));
            }}>Add</button>
        </div>
        <div className="row spread">
          <span className="sub">New custom shape? Open the Custom cell builder.</span>
          <button data-add-custom-new onClick={onOpenBuilder}>Create custom…</button>
        </div>
      </div>
    </div>
  );
}
const hexRgb = (h: string) => ({
  r: parseInt(h.slice(1, 3), 16), g: parseInt(h.slice(3, 5), 16), b: parseInt(h.slice(5, 7), 16),
});

/** Letter-mode toolbar: add balloons/text; style the selection (DESIGN §3.2). */
function LetterControls({ editor, bump }: { editor: BookEditor; bump(): void }) {
  const s = editor.surface;
  const objects = s.kind === "page" ? editor.objectsOf(s.pageId) : [];
  const sel = objects.find((o) => o.id === editor.selectedObjectId) ?? null;
  const tailStyles = ["pointed", "rounded", "thought", "shout"] as const;

  const update = (patch: (o: TopObject) => TopObject) => {
    if (s.kind !== "page" || !sel) return;
    const before = editor.snapshotScene(s.pageId);
    editor.setObjects(s.pageId, objects.map((o) => (o.id === sel.id ? patch(o) : o)));
    editor.commitVector(s.pageId, "style", before,
      { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
    void editor.saveBook();
    bump();
  };
  const addBalloon = () => {
    if (s.kind !== "page") return;
    const before = editor.snapshotScene(s.pageId);
    const b = makeBalloon(PAGE_W / 2 - 200, PAGE_H / 2 - 140, 400, 240, {
      tail: { anchor: { x: PAGE_W / 2, y: PAGE_H / 2 + 260 }, style: "pointed", curvature: 0, width: 40 },
    });
    editor.setObjects(s.pageId, [...objects, b]);
    editor.commitVector(s.pageId, "objects", before,
      { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
    editor.selectedObjectId = b.id;
    void editor.saveBook();
    bump();
  };
  const addText = () => {
    if (s.kind !== "page") return;
    const before = editor.snapshotScene(s.pageId);
    // user batch: drop the caption onto the SELECTED bubble (or page centre)
    // sized to the text, so the box never starts oversized or unattached
    const selO = objects.find((o) => o.id === editor.selectedObjectId);
    const parB = selO?.kind === "balloon" ? selO : undefined;
    const base = makeText(0, 0, { text: defaultLettering("CAPTION") });
    const mb = measureTextBlock(base.text, parB ? parB.w * 0.84 : 320);
    const t: TextObject = {
      ...base, w: mb.w, h: mb.h,
      x: parB ? parB.x + parB.w / 2 - mb.w / 2 : PAGE_W / 2 - mb.w / 2,
      y: parB ? parB.y + parB.h / 2 - mb.h / 2 : PAGE_H / 2 - mb.h / 2,
    };
    // §6.38i: a caption dropped onto a bubble becomes its child (locked inside)
    editor.setObjects(s.pageId, syncTextParent([...objects, t], t.id));
    editor.commitVector(s.pageId, "objects", before,
      { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
    editor.selectedObjectId = t.id;
    void editor.saveBook();
    bump();
  };

  return (
    <>
      <button data-add-balloon onClick={addBalloon}>＋ Balloon</button>
      <button data-add-text onClick={addText}>＋ Text</button>
      <span className="sep" />
      {sel ? (
        <>
          <span style={{ color: "#7d8694" }}>drag=move · dbl-click=edit text · Del=remove</span>
          <span className="sep" />
          <label>size
            <input type="number" data-font-size min={8} max={300} value={sel.text.fontSize}
              onChange={(e) => update((o) => ({ ...o, text: { ...o.text, fontSize: Number(e.target.value) || o.text.fontSize } }))} />
          </label>
          <label>color
            <input type="color" data-text-color value={rgbHex(sel.text.color)}
              onChange={(e) => update((o) => ({ ...o, text: { ...o.text, color: hexRgb(e.target.value) } }))} />
          </label>
          <label><input type="checkbox" data-bold checked={sel.text.bold}
            onChange={(e) => update((o) => ({ ...o, text: { ...o.text, bold: e.target.checked } }))} /> bold</label>
          <label><input type="checkbox" data-allcaps checked={sel.text.allCaps}
            onChange={(e) => update((o) => ({ ...o, text: { ...o.text, allCaps: e.target.checked } }))} /> caps</label>
          <span className="sep" />
          <span style={{ color: "#7d8694" }}>style</span>
          {LETTERING_PRESETS.map((p) => (
            <button key={p.id} data-preset={p.id} title={`Apply the ${p.name} lettering preset`}
              onClick={() => update((o) => ({ ...o, text: p.apply(o.text) }))}>{p.name}</button>
          ))}
          {sel.kind === "balloon" && (
            <>
              <span className="sep" />
              <label>fill
                <input type="color" data-fill-color value={rgbHex(sel.fillColor)}
                  onChange={(e) => update((o) => ({ ...o, fillColor: hexRgb(e.target.value) }))} />
              </label>
              <label>border
                <input type="color" data-border-color value={rgbHex(sel.borderColor)}
                  onChange={(e) => update((o) => ({ ...o, borderColor: hexRgb(e.target.value) }))} />
              </label>
              <label>fill mode
                <select data-fill-mode value={sel.fillMode}
                  onChange={(e) => update((o) => ({ ...o, fillMode: e.target.value as "opaque" | "transparent" }))}>
                  <option value="opaque">opaque</option>
                  <option value="transparent">transparent</option>
                </select>
              </label>
              <label>tail
                <select data-tail-style value={sel.tail?.style ?? "none"}
                  onChange={(e) => {
                    const v = e.target.value;
                    update((o) => {
                      if (o.kind !== "balloon") return o;
                      if (v === "none") return { ...o, tail: null };
                      const tail = o.tail ?? {
                        anchor: { x: o.x + o.w / 2, y: o.y + o.h + 160 },
                        style: "pointed" as const, curvature: 0, width: 40,
                      };
                      return { ...o, tail: { ...tail, style: v as (typeof tailStyles)[number] } };
                    });
                  }}>
                <option value="none">none</option>
                {tailStyles.map((t) => <option key={t} value={t}>{t}</option>)}
              </select>
              </label>
              <label><input type="checkbox" data-contain checked={sel.containInCell}
                onChange={(e) => update((o) => ({ ...o, containInCell: e.target.checked }))} /> in cell</label>
            </>
          )}
        </>
      ) : (
        <span style={{ color: "#7d8694" }}>click an object · drag to move · handles resize/rotate/tail · dbl-click edits text</span>
      )}
    </>
  );
}

function SidePanel({ editor, version, bump, palette, onDeleteCell, onDuplicateCell, onAddCell }: {
  editor: BookEditor; version: number; bump(): void; palette?: ReactNode;
  onDeleteCell(pageId: string, cellId: string): void;
  onDuplicateCell(pageId: string, cellId: string): void;
  onAddCell(pageId: string): void;
}) {
  const activePageId = editor.activePageId;
  // §6.38h: long-press (450ms, <10px) a page thumb or the add-page button →
  // the page-template popup; a quick tap/click keeps its normal action
  const [tplFor, setTplFor] = useState<{ pageId: string | null } | null>(null);
  // BUG-12: Escape closes this popup (the global handler can't see local state)
  useEffect(() => {
    if (!tplFor) return;
    const onKey = (e: KeyboardEvent) => { if (e.key === "Escape") setTplFor(null); };
    addEventListener("keydown", onKey);
    return () => removeEventListener("keydown", onKey);
  }, [tplFor]);
  const press = useRef({ x: 0, y: 0, fired: false, timer: null as number | null });
  const endPress = () => {
    if (press.current.timer !== null) { clearTimeout(press.current.timer); press.current.timer = null; }
  };
  const startPress = (e: React.PointerEvent, pageId: string | null) => {
    press.current.fired = false;
    press.current.x = e.clientX;
    press.current.y = e.clientY;
    endPress();
    press.current.timer = window.setTimeout(() => {
      press.current.fired = true;
      press.current.timer = null;
      setTplFor({ pageId });
    }, 450);
  };
  const movePress = (e: React.PointerEvent) => {
    if (press.current.timer !== null
      && Math.hypot(e.clientX - press.current.x, e.clientY - press.current.y) > 10) endPress();
  };
  /** true when the click that follows was a long-press (swallow it) */
  const wasLongPress = () => {
    if (press.current.fired) { press.current.fired = false; return true; }
    return false;
  };
  return (
    <div id="side">
      <div id="side-list">
        <div>
          <h3>Pages</h3>
          <div id="thumbs">
            {editor.book.pageOrder.map((pid, i) => (
              <div key={pid} className={"thumb" + (pid === activePageId ? " active" : "")} data-page-id={pid}
                onPointerDown={(e) => startPress(e, pid)} onPointerMove={movePress}
                onPointerUp={endPress} onPointerCancel={endPress}
                onClick={async () => {
                  if (wasLongPress()) return;
                  await editor.openPage(pid); bump();
                }}>
                <PageThumb editor={editor} pageId={pid} version={version} />
                <span className="n">{i + 1}</span>
              </div>
            ))}
            <button
              onPointerDown={(e) => startPress(e, null)} onPointerMove={movePress}
              onPointerUp={endPress} onPointerCancel={endPress}
              onClick={async () => {
                if (wasLongPress()) return;
                const id = await editor.addPage("blank"); await editor.openPage(id); bump();
              }}>＋ Add page</button>
          </div>
        </div>
        <DrawingsMenu editor={editor} version={version} bump={bump}
          onDeleteCell={onDeleteCell} onDuplicateCell={onDuplicateCell} onAddCell={onAddCell} />
      </div>
      {palette && (
        <details id="tools-accordion" open>
          <summary>Tools</summary>
          {palette}
        </details>
      )}
      {tplFor && (
        <PageTemplatePopup editor={editor} pageId={tplFor.pageId} bump={bump}
          onClose={() => setTplFor(null)} />
      )}
    </div>
  );
}

/** Page-template popup (§6.38h): long-press a page thumb or the add-page
 *  button. From the button it creates a new page from the stock template
 *  (Blank is one of the options); from an existing thumb it replaces that
 *  page's cells with the template's — one undo step. */
function PageTemplatePopup({ editor, pageId, bump, onClose }: {
  editor: BookEditor; pageId: string | null; bump(): void; onClose(): void;
}) {
  const apply = async (tplId: string) => {
    if (pageId) {
      const before = editor.snapshotScene(pageId);
      editor.setCells(pageId, getTemplate(tplId).make(PAGE_W, PAGE_H));
      editor.commitVector(pageId, "cells", before,
        { cells: editor.cellsOf(pageId), objects: editor.objectsOf(pageId) });
      void editor.saveBook();
    } else {
      const id = await editor.addPage(tplId);
      await editor.openPage(id);
    }
    bump();
    onClose();
  };
  return (
    <div className="modal-back" onClick={onClose}>
      <div className="modal" role="dialog" aria-modal="true" aria-label="Page template"
        data-page-template-popup onClick={(e) => e.stopPropagation()}>
        <h2>{pageId ? "Page template" : "New page from template"}</h2>
        <div className="row" style={{ flexWrap: "wrap", marginTop: 0 }}>
          {TEMPLATES.map((t) => (
            <button key={t.id} data-page-template={t.id} onClick={() => void apply(t.id)}>{t.name}</button>
          ))}
        </div>
        <div className="row spread">
          <span className="sub">Blank is just one of the options.</span>
          <button onClick={onClose}>Done</button>
        </div>
      </div>
    </div>
  );
}

/** "Drawings menu" (DESIGN §3.3): every page + cell drawing, open any one.
 *  §6.31 management: cell rows carry delete/duplicate, page rows carry
 *  add-cell (opens the shape picker popup). */
function DrawingsMenu({ editor, version, bump, onDeleteCell, onDuplicateCell, onAddCell }: {
  editor: BookEditor; version: number; bump(): void;
  onDeleteCell(pageId: string, cellId: string): void;
  onDuplicateCell(pageId: string, cellId: string): void;
  onAddCell(pageId: string): void;
}) {
  const items: {
    docId: string; label: string; open(): Promise<void>;
    kind: "page" | "cell"; pageId: string; cellId?: string;
  }[] = [];
  for (const pid of editor.book.pageOrder) {
    const label = pageLabel(editor.book, pid);
    items.push({ docId: `${editor.book.meta.id}--${pid}`, label,
      // §6.38e: a row click always brings the page into view (deterministic
      // full-width landing) instead of keeping whatever pan the last page had
      open: async () => { if (await editor.openPage(pid)) fitWidth(); },
      kind: "page", pageId: pid });
    editor.cellsOf(pid).forEach((c, ci) => {
      items.push({
        docId: `${editor.book.meta.id}--${pid}--${c.id}`,
        // child rows show just the cell number (§6.38d user request)
        label: `cell ${ci + 1}`,
        // §6.38d: open the page, select the cell and centre it — ready to
        // move/resize/edit vertices and borders; double-click on the canvas
        // still opens the cell's own drawing canvas. §6.38e: fit the view
        // first so the landing is deterministic, and bail out when a newer
        // row click took over while the page was loading.
        open: async () => {
          if (!(await editor.openPage(pid))) return;
          editor.mode = "cells";
          editor.selectedCellId = c.id;
          fitWidth();
          const b = shapeBounds(c.shape);
          centerOnPageRect(b.x, b.y, b.w, b.h);
        },
        kind: "cell", pageId: pid, cellId: c.id,
      });
    });
  }
  void version;
  return (
    <div>
      <h3>Drawings</h3>
      <div id="drawings">
        {items.map((it) => (
          <div key={it.docId} className="drawing-row">
            <button data-drawing={it.docId}
              className={"open" + (editor.activeDocId === it.docId ? " active" : "")}
              onClick={async () => { await it.open(); bump(); }}>{it.label}</button>
            {it.kind === "cell" && (
              <>
                <button className="mini" data-cell-del={it.cellId} title="Delete cell"
                  aria-label={`Delete cell "${it.label}"`}
                  onClick={() => onDeleteCell(it.pageId, it.cellId!)}>−</button>
                <button className="mini" data-cell-dup={it.cellId} title="Duplicate cell"
                  aria-label={`Duplicate cell "${it.label}"`}
                  onClick={() => onDuplicateCell(it.pageId, it.cellId!)}>⧉</button>
              </>
            )}
            {it.kind === "page" && (
              <button className="mini" data-add-cell={it.pageId} title="Add cell…"
                aria-label={`Add cell to "${it.label}"`}
                onClick={() => onAddCell(it.pageId)}>＋</button>
            )}
          </div>
        ))}
      </div>
    </div>
  );
}

/** User batch: long-press lettering properties — font family, colour and
 *  justification for the selected bubble / text object. */
const FONT_FAMILIES: { id: string; label: string }[] = [
  { id: "ui-monospace, Menlo, monospace", label: "Mono" },
  { id: "system-ui, sans-serif", label: "Sans" },
  { id: "Georgia, serif", label: "Serif" },
  { id: "Impact, Haettenschweiler, sans-serif", label: "Impact" },
];

function TextPropsPopup({ editor, id, bump, onClose }: {
  editor: BookEditor; id: string; bump(): void; onClose(): void;
}) {
  const s = editor.surface;
  if (s.kind !== "page") return null;
  const o = editor.objectsOf(s.pageId).find((x) => x.id === id);
  if (!o) return null;
  const apply = (patch: Partial<LetteringStyle>) => {
    const before = editor.snapshotScene(s.pageId);
    editor.setObjects(s.pageId, editor.objectsOf(s.pageId).map((x) =>
      x.id === id ? { ...x, text: { ...x.text, ...patch } } : x));
    editor.commitVector(s.pageId, "objects", before,
      { cells: editor.cellsOf(s.pageId), objects: editor.objectsOf(s.pageId) });
    void editor.saveBook();
    bump();
  };
  return (
    <div className="modal-back" onClick={onClose}>
      <div className="modal" role="dialog" aria-modal="true" aria-label="Text properties"
        data-text-props-popup onClick={(e) => e.stopPropagation()}>
        <h2>Text properties</h2>
        <div className="row">
          <label>Font
            <select data-text-font value={o.text.fontFamily}
              onChange={(e) => apply({ fontFamily: e.target.value })}>
              {FONT_FAMILIES.map((f) => (
                <option key={f.id} value={f.id}>{f.label}</option>
              ))}
            </select>
          </label>
          <label>Colour
            <input type="color" data-text-color value={rgbHex(o.text.color)}
              onChange={(e) => apply({ color: hexRgb(e.target.value) })} />
          </label>
        </div>
        <div className="row" role="radiogroup" aria-label="Justification">
          {(["left", "center", "right"] as const).map((a) => (
            <label key={a}>
              <input type="radio" name="text-align" data-text-align={a}
                checked={o.text.align === a} onChange={() => apply({ align: a })} />
              {a}
            </label>
          ))}
        </div>
        <div className="row spread">
          <span className="sub">Ctrl+= / Ctrl+- resize the font</span>
          <button onClick={onClose}>Done</button>
        </div>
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
  return <canvas ref={ref} width={120} height={165} aria-hidden="true" />;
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
