/**
 * Stamp editor (DESIGN §4.3): draw on a small scratch canvas, auto-trim, and
 * save as a user stamp (PNG + meta via StampStore). The saved stamp becomes
 * available to the stamp tool's picker.
 */
import { useEffect, useRef, useState } from "react";
import { canvasLocalPoint } from "../lib/orientation";
import {
  Page, CORE_PACK, getCoreTool, StampStore,
  type StampMask, type StampMeta, type StylusSample, type ToolSpec, type TileCodec, type PageStore,
} from "@gutterpen/engine";

const SIZE = 160;

export function StampEditor({ store, codec, onClose, onSaved }: {
  store: PageStore;
  codec: TileCodec;
  onClose(): void;
  onSaved(meta: StampMeta): void;
}) {
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const pageRef = useRef<Page | null>(null);
  if (!pageRef.current) pageRef.current = new Page({ width: SIZE, height: SIZE, tileSize: 64 });
  const [tool, setTool] = useState("core.pen");
  const [name, setName] = useState("");
  const [busy, setBusy] = useState(false);

  // tool buttons operate on the scratch page
  useEffect(() => { pageRef.current!.useTool(getCoreTool(tool)); }, [tool]);

  // blit loop: 160x160 full-frame blit is trivially cheap
  useEffect(() => {
    const canvas = canvasRef.current!;
    const ctx = canvas.getContext("2d")!;
    let raf = 0;
    let running = true;
    const frame = () => {
      if (!running) return;
      const page = pageRef.current!;
      const buf = new Uint8ClampedArray(SIZE * SIZE * 4);
      page.grid.copyTilesInto(buf, SIZE);
      ctx.clearRect(0, 0, SIZE, SIZE);
      // BUG-19.4: the checkerboard lives in CSS on the <canvas> element — the
      // old ctx.fillRect pass was overwritten by the transparent putImageData
      ctx.putImageData(new ImageData(buf, SIZE, SIZE), 0, 0);
      raf = requestAnimationFrame(frame);
    };
    raf = requestAnimationFrame(frame);
    return () => { running = false; cancelAnimationFrame(raf); };
  }, []);

  // drawing input (identity mapping: canvas px == page px)
  useEffect(() => {
    const canvas = canvasRef.current!;
    let pointer: number | null = null;
    const toSample = (e: PointerEvent): StylusSample => {
      // BUG-01: modals rotate with the app — shared rotated-coord helper
      const l = canvasLocalPoint(canvas, e.clientX, e.clientY);
      return {
        x: l.x, y: l.y, t: e.timeStamp,
        pressure: e.pressure, tiltX: e.tiltX, tiltY: e.tiltY,
        pointerType: (e.pointerType || "") as StylusSample["pointerType"],
        buttons: e.buttons, isPrimary: e.isPrimary,
      };
    };
    const down = (e: PointerEvent) => {
      if (e.pointerType === "touch") return; // scratch canvas: pen/mouse only
      pointer = e.pointerId;
      pageRef.current!.beginStroke(toSample(e));
    };
    const move = (e: PointerEvent) => {
      if (pointer !== e.pointerId) return;
      e.preventDefault();
      const raws: PointerEvent[] = typeof (e as PointerEvent & { getCoalescedEvents?: () => PointerEvent[] }).getCoalescedEvents === "function"
        ? (e as PointerEvent & { getCoalescedEvents: () => PointerEvent[] }).getCoalescedEvents()
        : [e];
      pageRef.current!.appendStroke((raws.length ? raws : [e]).map(toSample));
    };
    const up = (e: PointerEvent) => {
      if (pointer === e.pointerId) { pageRef.current!.endStroke(); pointer = null; }
    };
    canvas.addEventListener("pointerdown", down, { passive: false });
    canvas.addEventListener("pointermove", move, { passive: false });
    for (const u of ["pointerup", "pointercancel"] as const) canvas.addEventListener(u, up);
    return () => {
      canvas.removeEventListener("pointerdown", down);
      canvas.removeEventListener("pointermove", move);
      for (const u of ["pointerup", "pointercancel"] as const) canvas.removeEventListener(u, up);
    };
  }, []);

  const save = async () => {
    const page = pageRef.current!;
    if (!name.trim()) return;
    setBusy(true);
    try {
      // auto-trim to the alpha bounding box
      const buf = new Uint8ClampedArray(SIZE * SIZE * 4);
      page.grid.copyTilesInto(buf, SIZE);
      let x0 = SIZE, y0 = SIZE, x1 = -1, y1 = -1;
      for (let y = 0; y < SIZE; y++) for (let x = 0; x < SIZE; x++) {
        if (buf[(y * SIZE + x) * 4 + 3] > 0) {
          if (x < x0) x0 = x; if (x > x1) x1 = x;
          if (y < y0) y0 = y; if (y > y1) y1 = y;
        }
      }
      if (x1 < 0) { setBusy(false); return; } // empty — nothing to save
      const w = x1 - x0 + 1, h = y1 - y0 + 1;
      const cropped = new Uint8ClampedArray(w * h * 4);
      for (let y = 0; y < h; y++) cropped.set(buf.subarray(((y + y0) * SIZE + x0) * 4, ((y + y0) * SIZE + x0 + w) * 4), y * w * 4);
      // PNG-encode through the app codec
      const off = new OffscreenCanvas(w, h);
      off.getContext("2d")!.putImageData(new ImageData(cropped, w, h), 0, 0);
      const blob = await off.convertToBlob({ type: "image/png" });
      const png = new Uint8Array(await blob.arrayBuffer());
      const meta: StampMeta = {
        id: `stamp-${crypto.randomUUID()}`, name: name.trim(),
        width: w, height: h, tileable: false, createdAt: new Date().toISOString(),
      };
      await new StampStore(store).save(meta, png);
      onSaved(meta);
    } finally {
      setBusy(false);
    }
  };

  const clear = () => {
    // fresh scratch page (handlers read pageRef.current per event)
    pageRef.current = new Page({ width: SIZE, height: SIZE, tileSize: 64 });
    pageRef.current.useTool(getCoreTool(tool));
  };

  // BUG-19.4: the wand and the stamp tool itself are not drawing brushes
  const stampTools: ToolSpec[] = CORE_PACK.filter((t) =>
    t.renderer !== "fill" && t.id !== "core.magic" && t.id !== "core.stamp");
  return (
    <div className="modal-back" onClick={onClose}>
      <div className="modal" role="dialog" aria-modal="true" aria-label="New stamp" onClick={(e) => e.stopPropagation()}>
        <h2>New stamp</h2>
        <div className="row" style={{ flexWrap: "wrap", marginTop: 0 }}>
          {stampTools.map((t) => (
            <button key={t.id} className={tool === t.id ? "active" : ""}
              onClick={() => setTool(t.id)}>{t.name}</button>
          ))}
        </div>
        <canvas ref={canvasRef} width={SIZE} height={SIZE}
          style={{ touchAction: "none", border: "1px solid #39414e", borderRadius: 6, marginTop: 10, cursor: "crosshair",
            background: "repeating-conic-gradient(#2b303a 0% 25%, #22262e 0% 50%) 0 0 / 16px 16px" }} />
        <div className="row">
          <input type="text" value={name} onChange={(e) => setName(e.target.value)}
            aria-label="Stamp name" placeholder="Stamp name" style={{ flex: 1 }} />
          <button onClick={clear}>Clear</button>
        </div>
        <div className="row spread">
          <button onClick={onClose}>Cancel</button>
          <button className="active" data-save-stamp disabled={busy || !name.trim()} onClick={() => void save()}>Save as stamp</button>
        </div>
      </div>
    </div>
  );
}

/** Decode stamp PNG bytes into a StampMask (app-side; needs the TileCodec). */
export async function stampPngToMask(codec: TileCodec, png: Uint8Array): Promise<StampMask | null> {
  try {
    const { width, height, data } = await codec.decode(png);
    return { width, height, data };
  } catch (e) {
    // NEW-01 (round 2): third-party packs ship RGB/grayscale/palette PNGs —
    // the lossless straight-alpha codec only reads colorType 6; fall back to
    // the browser decoder (dimension-capped) so those stamps still work
    if (!(e instanceof Error) || !/unsupported PNG format/.test(e.message)) return null;
    try {
      const bmp = await createImageBitmap(new Blob([png.slice() as BlobPart], { type: "image/png" }));
      try {
        if (bmp.width > 2048 || bmp.height > 2048) return null;
        const c = new OffscreenCanvas(bmp.width, bmp.height);
        const ctx = c.getContext("2d")!;
        ctx.drawImage(bmp, 0, 0);
        const img = ctx.getImageData(0, 0, bmp.width, bmp.height);
        return { width: img.width, height: img.height, data: img.data };
      } finally { bmp.close(); }
    } catch { return null; }
  }
}
