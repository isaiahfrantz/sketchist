/**
 * Page/book export (DESIGN.md §5.4): PNG page, CBZ book, PDF book.
 * Rendering goes through the app compositor (`paintPage`), so exports match
 * the screen exactly — paint clipped to cells, cell canvases transformed,
 * lettering topmost. Open live surfaces win over disk (authoritative grid).
 */
import { PDFDocument } from "pdf-lib";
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

/**
 * Render one page to image bytes at `scale` (1 = working resolution).
 * `mime` image/png or image/jpeg; jpeg quality 0..1 (ignored for png).
 */
export async function renderPageBytes(
  ed: BookEditor, pageId: string, scale: number, mime: "image/png" | "image/jpeg", quality = 0.92,
): Promise<Uint8Array> {
  const w = Math.round(PAGE_W * scale), h = Math.round(PAGE_H * scale);
  const off = new OffscreenCanvas(w, h);
  const ctx = off.getContext("2d")!;
  const cells = ed.cellsOf(pageId) as Cell[];
  const cellLayers: { cell: Cell; raster: OffscreenCanvas }[] = [];
  for (const c of cells) {
    const raster = await rasterForDoc(ed, cellDocId(ed.book.meta.id, pageId, c.id));
    if (raster) cellLayers.push({ cell: c, raster });
  }
  ctx.setTransform(scale, 0, 0, scale, 0, 0);
  paintPage(ctx, {
    pageW: PAGE_W, pageH: PAGE_H,
    raster: await rasterForDoc(ed, pageDocId(ed.book.meta.id, pageId)),
    cells, cellLayers,
    topObjects: ed.objectsOf(pageId),
    clipPaint: true, borders: true,
  });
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
}

export async function exportBookPdfBytes(ed: BookEditor, opts: PdfOptions = {}): Promise<Uint8Array> {
  const dpi = opts.dpi ?? 150;
  const scale = dpi / BASE_DPI;
  const pdf = await PDFDocument.create();
  // physical size from the working raster at BASE_DPI (constant across dpi)
  const pageW = PAGE_W * PT_PER_PX, pageH = PAGE_H * PT_PER_PX;
  for (const pageId of ed.book.pageOrder) {
    const jpeg = await renderPageBytes(ed, pageId, scale, "image/jpeg", JPEG_QUALITY[opts.quality ?? "high"]);
    const img = await pdf.embedJpg(jpeg.slice().buffer as ArrayBuffer);
    const page = pdf.addPage([pageW, pageH]);
    page.drawImage(img, { x: 0, y: 0, width: pageW, height: pageH });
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
  URL.revokeObjectURL(a.href);
}

export const safeFileName = (title: string) =>
  (title.trim() || "comic").replace(/[^\w\- ]+/g, "").replace(/\s+/g, "-").slice(0, 60) || "comic";