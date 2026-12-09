import {
  detectStylusCapabilities, expandCoalesced, predictedSamples, toSample,
  diagnosePointer, hasBarrelButton, hasEraserEnd, isPressureSentinel,
  Quantile, RateCounter, type PointerLike, type StylusSample,
} from "@gutterpen/engine";

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;
const caps = detectStylusCapabilities(window);
const env = { platform: navigator.platform, userAgent: navigator.userAgent };

// ---------- canvases ----------
const wrap = $("wrap");
const mainC = $<HTMLCanvasElement>("main");
const overC = $<HTMLCanvasElement>("overlay");
const ctx = mainC.getContext("2d")!;
const octx = overC.getContext("2d")!;
let dpr = 1;
function resize() {
  dpr = window.devicePixelRatio || 1;
  const w = Math.round(wrap.clientWidth * dpr);
  const h = Math.round(wrap.clientHeight * dpr);
  let snap: ImageData | null = null;
  if (mainC.width > 0 && mainC.height > 0) snap = ctx.getImageData(0, 0, mainC.width, mainC.height);
  for (const c of [mainC, overC]) { c.width = w; c.height = h; }
  if (snap) ctx.putImageData(snap, 0, 0);
}
window.addEventListener("resize", resize);
resize();

// ---------- options ----------
const optCoalesced = $<HTMLInputElement>("optCoalesced");
const optPredicted = $<HTMLInputElement>("optPredicted");
const optStylusOnly = $<HTMLInputElement>("optStylusOnly");
const optSmooth = $<HTMLInputElement>("optSmooth");
const optWidth = $<HTMLInputElement>("optWidth");

// ---------- stats ----------
const dispatchLag = new Quantile();   // performance.now() - e.timeStamp at delivery
const frameLag = new Quantile();      // last real sample t -> next rAF t (input->pixel est.)
const batchSize = new Quantile();     // coalesced samples per dispatched move
const rawRate = new RateCounter();
const moveRate = new RateCounter();
let rawEventsSeen = 0;
let strokes = 0;
let lastSampleTs = 0, rafPending = false;
const hintSeen = new Set<string>();

// ---------- per-pointer draw state ----------
interface StrokeRec { pointerId: number; pointerType: string; samples: StylusSample[]; pMin: number; pMax: number; }
const strokesLog: StrokeRec[] = [];
const active = new Map<number, { last: { x: number; y: number }; smooth: { x: number; y: number }; rec: StrokeRec }>();

function toCanvas(e: PointerLike) {
  const r = mainC.getBoundingClientRect();
  return { x: (e.clientX - r.left) * dpr, y: (e.clientY - r.top) * dpr };
}

/** BUG-15: the engine probe's samples carry raw client coords — subtract the
 *  canvas rect here so strokes don't jump by the sidebar width on first move. */
function toSampleLocal(e: PointerLike) {
  const s = toSample(e);
  const r = mainC.getBoundingClientRect();
  return { ...s, x: s.x - r.left, y: s.y - r.top };
}

/** pressure === 0.5 is the spec sentinel (mouse/finger/no-sensor pen): use a fixed width instead. */
function effPressure(pressure: number): number {
  return isPressureSentinel(pressure) || pressure <= 0 ? 0.6 : pressure;
}

function lineSegment(a: { x: number; y: number }, b: { x: number; y: number }, pressure: number, color: string, base: number) {
  ctx.strokeStyle = color;
  ctx.lineCap = "round";
  ctx.lineJoin = "round";
  ctx.lineWidth = Math.max(0.6, base * (0.15 + 0.85 * effPressure(pressure)));
  ctx.beginPath();
  ctx.moveTo(a.x, a.y);
  ctx.lineTo(b.x, b.y);
  ctx.stroke();
}

function strokeColor(t: string) {
  return t === "pen" ? "#e8ecf2" : t === "touch" ? "#7fb3ff" : "#ffd479";
}

function handleMove(e: PointerEvent, isRaw: boolean) {
  const pe = e as unknown as PointerLike;
  const now = performance.now();
  dispatchLag.push(now - e.timeStamp);
  if (isRaw) { rawEventsSeen++; rawRate.tick(now); } else { moveRate.tick(now); }

  if (e.pointerType === "touch" && optStylusOnly.checked) return;
  const st = active.get(e.pointerId);
  if (!st) return;
  if (!isRaw) e.preventDefault(); // raw listener is passive; pointerdown cancels default anyway

  const raws = optCoalesced.checked ? expandCoalesced(pe) : [pe];
  if (raws.length > 1) batchSize.push(raws.length);

  const smoothAmt = 1 - Number(optSmooth.value);
  for (const raw of raws) {
    const s = toSampleLocal(raw);
    st.smooth.x += (s.x - st.smooth.x) * smoothAmt;
    st.smooth.y += (s.y - st.smooth.y) * smoothAmt;
    const p = { x: st.smooth.x * dpr, y: st.smooth.y * dpr };
    lineSegment(st.last, p, s.pressure, strokeColor(s.pointerType), Number(optWidth.value) * dpr);
    st.last = p;
    const rec = st.rec;
    rec.samples.push(s);
    rec.pMin = Math.min(rec.pMin, s.pressure);
    rec.pMax = Math.max(rec.pMax, s.pressure);
    lastSampleTs = e.timeStamp;
    scheduleFrameLagMeasure();
  }

  if (optPredicted.checked && caps.predicted) drawPredictions(pe, st.last);
  updateLive(pe, isRaw);
  collectHints(pe);
}

function drawPredictions(pe: PointerLike, from: { x: number; y: number }) {
  octx.clearRect(0, 0, overC.width, overC.height);
  const preds = predictedSamples(pe);
  if (!preds.length) return;
  octx.strokeStyle = "rgba(127,179,255,0.45)";
  octx.lineWidth = Number(optWidth.value) * dpr * 0.7;
  octx.lineCap = "round";
  octx.beginPath();
  octx.moveTo(from.x, from.y);
  for (const p of preds) { const q = toCanvas(p); octx.lineTo(q.x, q.y); }
  octx.stroke();
}

function scheduleFrameLagMeasure() {
  if (rafPending) return;
  rafPending = true;
  requestAnimationFrame((rafTs) => {
    rafPending = false;
    const t0 = performance.timeOrigin;
    if (lastSampleTs > 0 && lastSampleTs > t0) frameLag.push(rafTs + t0 - lastSampleTs);
    octx.clearRect(0, 0, overC.width, overC.height); // predictions expire each frame
    lastSampleTs = 0;
  });
}

function collectHints(pe: PointerLike) {
  for (const h of diagnosePointer(pe, env)) {
    if (!hintSeen.has(h)) { hintSeen.add(h); renderHints(); }
  }
}

mainC.addEventListener("pointerdown", (e) => {
  if (e.pointerType === "touch" && optStylusOnly.checked) return;
  e.preventDefault();
  try { mainC.setPointerCapture(e.pointerId); } catch { /* synthetic events or already captured */ }
  const pe = e as unknown as PointerLike;
  const s0 = toSampleLocal(pe);
  const c = toCanvas(pe);
  const rec: StrokeRec = { pointerId: e.pointerId, pointerType: s0.pointerType, samples: [s0], pMin: s0.pressure, pMax: s0.pressure };
  active.set(e.pointerId, { last: c, smooth: { x: c.x / dpr, y: c.y / dpr }, rec });
  // dot at the tip so short taps are visible
  lineSegment(c, { x: c.x + 0.01, y: c.y }, s0.pressure, strokeColor(s0.pointerType), Number(optWidth.value) * dpr);
  strokes++;
  updateLive(pe, false);
  collectHints(pe);
}, { passive: false });

// pointerrawupdate (Chrome/Edge 77+, Firefox 148+, NOT Safari; secure context only).
// Rule: never draw BOTH raw and coalesced-move samples for the same pointer.
// Once raw events are observed for a pointer, its pointermove handler is skipped.
const rawActiveIds = new Set<number>();
let rawTimer = 0;
if (caps.rawUpdate) {
  mainC.addEventListener("pointerrawupdate" as any, (e: PointerEvent) => {
    if (e.buttons === 0) return;
    if (!rawActiveIds.has(e.pointerId)) rawActiveIds.add(e.pointerId);
    window.clearTimeout(rawTimer);
    rawTimer = window.setTimeout(() => rawActiveIds.clear(), 250);
    handleMove(e, true);
  }, { passive: true });
}
mainC.addEventListener("pointermove", (e) => {
  if (rawActiveIds.has(e.pointerId)) return; // raw path already drew these samples
  handleMove(e, false);
}, { passive: false });

for (const up of ["pointerup", "pointercancel", "pointerleave"] as const) {
  mainC.addEventListener(up, (e: PointerEvent) => {
    const st = active.get(e.pointerId);
    if (st) {
      strokesLog.push(st.rec);
      active.delete(e.pointerId);
      rawActiveIds.delete(e.pointerId);
      renderStats();
    }
  });
}

// ---------- side panel rendering ----------
function capRow(name: string, ok: boolean | null, note = "") {
  const cls = ok === null ? "warn" : ok ? "yes" : "no";
  const val = ok === null ? "probe" : ok ? "yes" : "no";
  return `<div class="cap"><span>${name}${note ? ` <span style="color:#59616e">${note}</span>` : ""}</span><span class="${cls}">${val}</span></div>`;
}
function renderCaps() {
  $("caps").innerHTML =
    capRow("PointerEvent", caps.pointerEvents) +
    capRow("getCoalescedEvents", caps.coalesced) +
    capRow("getPredictedEvents", caps.predicted) +
    capRow("altitude/azimuth tilt", caps.altAzTilt) +
    capRow("pointerrawupdate detected", caps.rawUpdate, "(Safari: never)") +
    capRow("raw events OBSERVED", rawEventsSeen > 0 ? true : null, `n=${rawEventsSeen}`) +
    capRow("secure context", caps.secureContext, caps.secureContext ? "" : "raw needs https/localhost") +
    capRow("devicePixelRatio", null, String(dpr));
}

function updateLive(e: PointerLike, isRaw: boolean) {
  const btns: string[] = [];
  if (hasBarrelButton(e.buttons)) btns.push("barrel");
  if (hasEraserEnd(e.buttons)) btns.push("eraser-end");
  $("live").innerHTML = [
    ["pointerType", `<b>${e.pointerType}</b>`],
    ["source", isRaw ? "pointerrawupdate" : "pointermove"],
    ["pressure", `<b>${e.pressure.toFixed(3)}</b>${isPressureSentinel(e.pressure) ? ' <span class="warn">sentinel?</span>' : ""}`],
    ["tilt", `${e.tiltX}° / ${e.tiltY}°`],
    ["alt/az", e.altitudeAngle !== undefined ? `${(e.altitudeAngle * 57.3).toFixed(0)}° / ${((e.azimuthAngle ?? 0) * 57.3).toFixed(0)}°` : "—"],
    ["twist", String(e.twist ?? "—")],
    ["buttons", btns.length ? btns.join(", ") : String(e.buttons)],
    ["sample rate", `${Math.round(moveRate.rate(performance.now()))}/s move${rawEventsSeen ? ` · ${Math.round(rawRate.rate(performance.now()))}/s raw` : ""}`],
  ].map(([k, v]) => `<div class="read"><span>${k}</span>${v}</div>`).join("");
}

function renderStats() {
  const fmt = (q: Quantile, unit: string) =>
    q.count ? `p50 ${q.at(0.5)!.toFixed(1)} · p95 ${q.at(0.95)!.toFixed(1)} ${unit} (n=${q.count})` : "—";
  $("stats").innerHTML = [
    ["strokes", String(strokesLog.length)],
    ["coalesced batch", fmt(batchSize, "samples")],
    ["dispatch lag", fmt(dispatchLag, "ms")],
    ["input→frame est.", fmt(frameLag, "ms")],
  ].map(([k, v]) => `<div class="read"><span>${k}</span><b style="font-weight:400">${v}</b></div>`).join("");
}

function renderHints() {
  $("hints").innerHTML = [...hintSeen].map((h) => `<div>${h}</div>`).join("") ||
    '<span style="color:#7d8694">none yet — draw something</span>';
}

// ---------- export ----------
function probeResult() {
  return {
    app: "gutterpen-stylus-lab",
    generatedAt: new Date().toISOString(),
    userAgent: navigator.userAgent,
    platform: navigator.platform,
    devicePixelRatio: dpr,
    maxTouchPoints: navigator.maxTouchPoints,
    capabilities: caps,
    rawEventsObserved: rawEventsSeen,
    hardware: {
      device: $<HTMLTextAreaElement>("hwDevice").value,
      penDriver: $<HTMLTextAreaElement>("hwDriver").value,
      session: $<HTMLTextAreaElement>("hwSession").value,
    },
    metrics: {
      strokes: strokesLog.length,
      dispatchLagMs: { p50: dispatchLag.at(0.5), p95: dispatchLag.at(0.95) },
      inputToFrameMs: { p50: frameLag.at(0.5), p95: frameLag.at(0.95) },
      coalescedBatch: { p50: batchSize.at(0.5), p95: batchSize.at(0.95) },
    },
    hints: [...hintSeen],
  };
}

function download(name: string, text: string) {
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob([text], { type: "application/json" }));
  a.download = name;
  a.click();
  // BUG-17: defer the revoke — Safari/Firefox start blob navigation async
  setTimeout(() => URL.revokeObjectURL(a.href), 10_000);
}

$("btnExport").addEventListener("click", async () => {
  const json = JSON.stringify(probeResult(), null, 2);
  download(`gpen-stylus-probe-${Date.now()}.json`, json);
  try { await navigator.clipboard.writeText(json); $("copyNote").textContent = "copied to clipboard ✓"; }
  catch { $("copyNote").textContent = "downloaded (clipboard unavailable)"; }
});

$("btnStrokes").addEventListener("click", () => {
  download(`gpen-strokes-${Date.now()}.json`,
    JSON.stringify({ app: "gutterpen-stylus-lab-strokes", userAgent: navigator.userAgent, strokes: strokesLog }, null, 2));
});

$("btnClear").addEventListener("click", () => {
  ctx.clearRect(0, 0, mainC.width, mainC.height);
  octx.clearRect(0, 0, overC.width, overC.height);
});

renderCaps();
renderStats();
setInterval(renderCaps, 1000);
