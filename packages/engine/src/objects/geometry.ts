import type { Pt } from "./types.js";
import type { BalloonObject, BalloonTail, LetteringStyle } from "./types.js";

export const BALLOON_SEGMENTS = 48;

/** Balloon outline as a closed polygon (page space, rotation applied). */
export function balloonPolygon(b: BalloonObject): Pt[] {
  const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
  const rx = b.w / 2, ry = b.h / 2;
  const cos = Math.cos(b.rotation), sin = Math.sin(b.rotation);
  const rot = (px: number, py: number): Pt => ({
    x: cx + (px - cx) * cos - (py - cy) * sin,
    y: cy + (px - cx) * sin + (py - cy) * cos,
  });
  const out: Pt[] = [];
  if (b.shape === "ellipse") {
    for (let i = 0; i < BALLOON_SEGMENTS; i++) {
      const t = (i / BALLOON_SEGMENTS) * Math.PI * 2;
      out.push(rot(cx + Math.cos(t) * rx, cy + Math.sin(t) * ry));
    }
  } else {
    for (const [px, py] of [[b.x, b.y], [b.x + b.w, b.y], [b.x + b.w, b.y + b.h], [b.x, b.y + b.h]])
      out.push(rot(px, py));
  }
  return out;
}

export function pointInBalloon(p: Pt, b: BalloonObject): boolean {
  const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
  const cos = Math.cos(-b.rotation), sin = Math.sin(-b.rotation);
  const dx = p.x - cx, dy = p.y - cy;
  const lx = dx * cos - dy * sin + cx, ly = dx * sin + dy * cos + cy;
  if (b.shape === "ellipse") {
    const rx = b.w / 2, ry = b.h / 2;
    return ((lx - cx) / rx) ** 2 + ((ly - cy) / ry) ** 2 <= 1;
  }
  return lx >= b.x && lx <= b.x + b.w && ly >= b.y && ly <= b.y + b.h;
}

/**
 * Tail geometry: polyline(s) from the balloon edge to the anchor.
 * Deterministic; curvature bends the sides; styles:
 *  - pointed: 2-segment triangle (sharp tip at the anchor)
 *  - rounded: quadratic-sampled triangle (soft tip)
 *  - thought: triangle + two puff circles trailing to the anchor
 *  - shout:   zigzag spike train along the tail path
 */
export function tailPolylines(b: BalloonObject, tail: BalloonTail): Pt[][] {
  const cx = b.x + b.w / 2, cy = b.y + b.h / 2;
  const a = tail.anchor;
  // direction center -> anchor, in the balloon's unrotated frame
  const cos = Math.cos(-b.rotation), sin = Math.sin(-b.rotation);
  const dx = a.x - cx, dy = a.y - cy;
  const lx = dx * cos - dy * sin + cx, ly = dx * sin + dy * cos + cy;
  const ang = Math.atan2(ly - cy, lx - cx);
  const rx = b.w / 2, ry = b.h / 2;
  // base points on the edge around `ang`
  const spread = Math.min(0.5, (tail.width / 2) / Math.max(20, Math.hypot(rx, ry)));
  const edge = (t: number): Pt => {
    const ca = Math.cos(ang + t), sa = Math.sin(ang + t);
    const px = b.shape === "ellipse"
      ? cx + ca * rx
      : cx + ca * Math.min(rx / Math.max(0.2, Math.abs(ca)), ry / Math.max(0.2, Math.abs(sa)));
    const py = b.shape === "ellipse"
      ? cy + sa * ry
      : cy + sa * Math.min(rx / Math.max(0.2, Math.abs(ca)), ry / Math.max(0.2, Math.abs(sa)));
    // rotate back to page space
    const c2 = Math.cos(b.rotation), s2 = Math.sin(b.rotation);
    const ox = px - cx, oy = py - cy;
    return { x: cx + ox * c2 - oy * s2, y: cy + ox * s2 + oy * c2 };
  };
  const p1 = edge(-spread), p2 = edge(spread);
  const bend = tail.curvature * Math.min(60, Math.hypot(a.x - cx, a.y - cy) * 0.35);
  // perpendicular offset for the bend
  const mx = (a.x - cx), my = (a.y - cy);
  const ml = Math.hypot(mx, my) || 1;
  const nx = -my / ml, ny = mx / ml;
  const ctrl = { x: (p1.x + p2.x) / 2 + nx * bend, y: (p1.y + p2.y) / 2 + ny * bend };

  if (tail.style === "pointed") {
    return [[p1, ctrl, a, p2, p1]];
  }
  if (tail.style === "rounded") {
    // BUG-10: walk p1 -> ctrl1 -> a -> ctrl2 -> p2 monotonically (the old
    // second loop ran backwards, emitting a bowtie), with a per-side control
    // point so the tail keeps thickness near the tip instead of collapsing.
    const pts: Pt[] = [p1];
    const N = 12;
    const quad = (from: Pt, c: Pt, to: Pt, t: number): Pt => {
      const q1 = { x: from.x + (c.x - from.x) * t, y: from.y + (c.y - from.y) * t };
      const q2 = { x: c.x + (to.x - c.x) * t, y: c.y + (to.y - c.y) * t };
      return { x: q1.x + (q2.x - q1.x) * t, y: q1.y + (q2.y - q1.y) * t };
    };
    const ctrl1 = { x: (p1.x + a.x) / 2 + nx * bend, y: (p1.y + a.y) / 2 + ny * bend };
    const ctrl2 = { x: (a.x + p2.x) / 2 + nx * bend, y: (a.y + p2.y) / 2 + ny * bend };
    for (let i = 1; i < N; i++) pts.push(quad(p1, ctrl1, a, i / N));
    pts.push(a);
    for (let i = 1; i < N; i++) pts.push(quad(a, ctrl2, p2, i / N));
    pts.push(p2, p1);
    return [pts];
  }
  if (tail.style === "thought") {
    // straight-ish triangle + two puff circles between balloon and anchor
    const tri: Pt[] = [p1, a, p2, p1];
    const puffs: Pt[][] = [];
    for (const [t, r] of [[0.45, 7], [0.72, 11]] as const) {
      const px = p1.x + (a.x - p1.x) * t, py = p1.y + (a.y - p1.y) * t;
      const circle: Pt[] = [];
      for (let i = 0; i < 20; i++) {
        const th = (i / 20) * Math.PI * 2;
        circle.push({ x: px + Math.cos(th) * r, y: py + Math.sin(th) * r });
      }
      circle.push(circle[0]);
      puffs.push(circle);
    }
    return [tri, ...puffs];
  }
  // shout: zigzag spike train from p1 to a to p2
  const zig = (from: Pt, to: Pt, spikes: number, amp: number): Pt[] => {
    const pts: Pt[] = [];
    const vx = to.x - from.x, vy = to.y - from.y;
    const l = Math.hypot(vx, vy) || 1;
    const ux = vx / l, uy = vy / l;
    const px = -uy, py = ux;
    for (let i = 0; i <= spikes; i++) {
      const t = i / spikes;
      const side = i % 2 === 0 ? 1 : -1;
      const off = i === 0 || i === spikes ? 0 : side * amp;
      pts.push({ x: from.x + vx * t + px * off, y: from.y + vy * t + py * off });
    }
    return pts;
  };
  // BUG-10: zig already walks a -> p2; reversing it jumped p2 -> a -> p2.
  return [[...zig(p1, a, 6, 9), ...zig(a, p2, 6, 9).slice(1), p1]];
}
/**
 * Word-wrap `content` to maxWidth using an injected measure function
 * (app supplies canvas measureText; tests supply a stub). Honors display
 * transformation (all-caps etc.) via `transform`. Returns lines.
 */
export function wrapText(
  content: string, maxWidth: number,
  measure: (word: string) => number,
  transform: (s: string) => string = (s) => s,
): string[] {
  const lines: string[] = [];
  for (const para of content.split("\n")) {
    const words = para.split(/\s+/).filter(Boolean);
    if (!words.length) { lines.push(""); continue; }
    let cur = "";
    for (const w0 of words) {
      const w = transform(w0);
      const cand = cur ? cur + " " + w : w;
      if (cur && measure(cand) > maxWidth) { lines.push(cur); cur = w; }
      else cur = cand;
    }
    if (cur) lines.push(cur);
  }
  return lines.length ? lines : [""];
}

/**
 * Auto-fit: shrink fontSize until every wrapped line fits `maxWidth` and the
 * block height fits `maxHeight` (or until minSize). Returns the chosen size.
 */
export function fitFontSize(
  style: LetteringStyle, maxWidth: number, maxHeight: number,
  measure: (word: string, size: number) => number,
  transform: (s: string) => string = (s) => s,
  minSize = 10,
): number {
  let size = style.fontSize;
  const lineHeight = () => size * 1.15;
  for (; size > minSize; size -= 1) {
    const lines = wrapText(style.content, maxWidth, (w) => measure(w, size), transform);
    if (lines.length * lineHeight() > maxHeight) continue;
    // BUG-10: a single long word overflows horizontally — shrink until every
    // line (not just the block height) fits the width
    if (!lines.every((l) => measure(l, size) <= maxWidth)) continue;
    return size;
  }
  return minSize;
}
