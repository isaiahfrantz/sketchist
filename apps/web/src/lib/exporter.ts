/**
 * Page/book export (DESIGN.md §5.4): PNG page, CBZ book, PDF book.
 * Rendering goes through the app compositor (`paintPage`), so exports match
 * the screen exactly — paint clipped to cells, cell canvases transformed,
 * lettering topmost. Open live surfaces win over disk (authoritative grid).
 */
import { makeCbz, PagePersistence, cellDocId, pageDocId, type Cell } from "@gutterpen/engine";
import { paintPage } from "./compositor";
import { PAGE_W, PAGE_H, type BookEditor } from "./editor";

/** The working raster is treated as 300 dpi (DESIGN §10 open question #1). */
const BASE_DPI = 300;
const PT_PER_PX = 72 / BASE_DPI;

export type PdfQuality = "high" | "medium" | "low";
const JPEG_QUALITY: Record<PdfQuality, number> = { high: 0.92, medium: 0.75, low: 0.55 };

/** Raster bytes for one doc (open surface wins; else decode from persistence). */
async function rasterForDoc(ed: BookEditor, docId: string): Promise<OffscreenCanvas | null> {
  const surface = ed.surfaces.get(docId);
  const grid = surface?.page.grid ?? (await PagePersistence.load(docId, ed.store, ed.codec))?.grid;
  if (!grid) return null;
  const off = new OffscreenCanvas(PAGE_W, PAGE_H);
  const buf = new Uint8ClampedArray(PAGE_W * PAGE_H * 4);
  grid.copyTilesInto(buf, PAGE_W);
  off.getContext("2d")!.putImageData(new ImageData(buf, PAGE_W, PAGE_H), 0, 0);
  return off;
}

/** Everything paintPage needs for one page (raster + cells + cell canvases). */
async function pageRasterParts(ed: BookEditor, pageId: string) {
  const cells = ed.cellsOf(pageId);
  const cellLayers: { cell: Cell; raster: OffscreenCanvas | null }[] = [];
  for (const c of cells) {
    // BUG-05: keep every cell (null raster when never drawn in) so front
    // cells without canvas ink still clip/gap-line the cells behind them
    const raster = await rasterForDoc(ed, cellDocId(ed.book.meta.id, pageId, c.id));
    cellLayers.push({ cell: c, raster });
  }
  return {
    pageRaster: await rasterForDoc(ed, pageDocId(ed.book.meta.id, pageId)),
    cells, cellLayers,
  };
}

/**
 * Paint one page into `ctx` at `scale`, offset `offsetY` device px down —
 * shared by single-page render and the webtoon strip stack.
 */
async function paintPageToCtx(
  ed: BookEditor, pageId: string,
  ctx: CanvasRenderingContext2D | OffscreenCanvasRenderingContext2D,
  scale: number, offsetY: number,
): Promise<void> {
  const parts = await pageRasterParts(ed, pageId);
  ctx.setTransform(scale, 0, 0, scale, 0, offsetY);
  paintPage(ctx, {
    pageW: PAGE_W, pageH: PAGE_H,
    raster: parts.pageRaster, cells: parts.cells, cellLayers: parts.cellLayers,
    topObjects: ed.objectsOf(pageId),
    clipPaint: true, borders: true,
    cellGap: ed.cellGap,
    hairline: 1 / scale,
  });
}

/**
 * Render one page to image bytes at `scale` (1 = working resolution).
 * `mime` image/png or image/jpeg; jpeg quality 0..1 (ignored for png).
 */
export async function renderPageBytes(
  ed: BookEditor, pageId: string, scale: number, mime: "image/png" | "image/jpeg", quality = 0.92,
): Promise<Uint8Array> {
  const w = Math.round(PAGE_W * scale), h = Math.round(PAGE_H * scale);
  const off = new OffscreenCanvas(w, h);
  await paintPageToCtx(ed, pageId, off.getContext("2d")!, scale, 0);
  const blob = await off.convertToBlob(mime === "image/jpeg" ? { type: mime, quality } : { type: mime });
  return new Uint8Array(await blob.arrayBuffer());
}

export async function exportPagePngBytes(ed: BookEditor, pageId: string): Promise<Uint8Array> {
  return renderPageBytes(ed, pageId, 1, "image/png");
}

export async function exportBookCbzBytes(ed: BookEditor): Promise<Uint8Array> {
  const pages = [];
  for (const pageId of ed.book.pageOrder) {
    pages.push({ png: await renderPageBytes(ed, pageId, 1, "image/png") });
  }
  return makeCbz(pages);
}

export interface PdfOptions {
  /** output resolution; physical page size stays constant (DESIGN §5.4 presets) */
  dpi?: number;
  quality?: PdfQuality;
  /** per-finished-page progress for UI feedback during long exports (§6.35) */
  onProgress?: (done: number, total: number) => void;
}

export async function exportBookPdfBytes(ed: BookEditor, opts: PdfOptions = {}): Promise<Uint8Array> {
  const dpi = opts.dpi ?? 150;
  const scale = dpi / BASE_DPI;
  // PERF-05: code-split pdf-lib (~550 kB) so the initial web bundle stays
  // under Vite's 500 kB warning threshold
  const { PDFDocument } = await import("pdf-lib");
  const pdf = await PDFDocument.create();
  // physical size from the working raster at BASE_DPI (constant across dpi)
  const pageW = PAGE_W * PT_PER_PX, pageH = PAGE_H * PT_PER_PX;
  const total = ed.book.pageOrder.length;
  let done = 0;
  for (const pageId of ed.book.pageOrder) {
    const jpeg = await renderPageBytes(ed, pageId, scale, "image/jpeg", JPEG_QUALITY[opts.quality ?? "high"]);
    const img = await pdf.embedJpg(jpeg.slice().buffer as ArrayBuffer);
    const page = pdf.addPage([pageW, pageH]);
    page.drawImage(img, { x: 0, y: 0, width: pageW, height: pageH });
    done++;
    opts.onProgress?.(done, total);
  }
  pdf.setTitle(ed.book.meta.title);
  return pdf.save();
}

/** Trigger a browser download for exported bytes. */
export function downloadBytes(bytes: Uint8Array, name: string, mime: string): void {
  const blob = new Blob([bytes.slice() as BlobPart], { type: mime });
  const a = document.createElement("a");
  a.href = URL.createObjectURL(blob);
  a.download = name;
  a.click();
  // BUG-17: Safari/Firefox start the blob navigation asynchronously — an
  // immediate revoke races it and can abort or zero the download
  setTimeout(() => URL.revokeObjectURL(a.href), 10_000);
}

/** Webtoon vertical-strip export (DESIGN §6.15): pages stacked, scroll-ready. */
export const WEBTOON_WIDTH = 1080;
/** Practical canvas cap; longer books get scaled down (CBZ/PDF suit those). */
const WEBTOON_MAX_HEIGHT = 30000;

export async function exportBookWebtoonBytes(
  ed: BookEditor, opts: { width?: number; format?: "png" | "jpeg"; quality?: number } = {},
): Promise<Uint8Array> {
  const pages = ed.book.pageOrder;
  if (!pages.length) throw new Error("webtoon: book has no pages");
  const width = Math.max(200, Math.min(4096, opts.width ?? WEBTOON_WIDTH));
  let scale = width / PAGE_W;
  const maxScale = WEBTOON_MAX_HEIGHT / (pages.length * PAGE_H);
  if (scale > maxScale) scale = maxScale; // very long books: shrink to fit the cap
  const w = Math.round(PAGE_W * scale);
  const pageH = Math.round(PAGE_H * scale);
  const strip = new OffscreenCanvas(w, pageH * pages.length);
  const ctx = strip.getContext("2d")!;
  for (let i = 0; i < pages.length; i++) {
    await paintPageToCtx(ed, pages[i], ctx, scale, i * pageH);
  }
  const format = opts.format ?? "png";
  const blob = await strip.convertToBlob(
    format === "jpeg" ? { type: "image/jpeg", quality: opts.quality ?? 0.85 } : { type: "image/png" },
  );
  return new Uint8Array(await blob.arrayBuffer());
}

export const safeFileName = (title: string) =>
  (title.trim() || "comic").replace(/[^\w\- ]+/g, "").replace(/\s+/g, "-").slice(0, 60) || "comic";