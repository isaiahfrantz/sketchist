import { describe, expect, it } from "vitest";
import {
  makeBalloon, makeText, balloonPolygon, pointInBalloon, tailPolylines,
  wrapText, fitFontSize, defaultLettering, BALLOON_SEGMENTS,
  type BalloonObject, type TailStyle, type LetteringStyle, type Pt,
} from "@gutterpen/engine";

const balloon = (over: Partial<BalloonObject> = {}): BalloonObject =>
  makeBalloon(100, 100, 200, 120, over);

describe("balloon geometry", () => {
  it("ellipse flattens to BALLOON_SEGMENTS points on the ellipse", () => {
    const b = balloon();
    const poly = balloonPolygon(b);
    expect(poly).toHaveLength(BALLOON_SEGMENTS);
    const cx = 200, cy = 160, rx = 100, ry = 60;
    for (const p of poly) {
      const n = ((p.x - cx) / rx) ** 2 + ((p.y - cy) / ry) ** 2;
      expect(n).toBeCloseTo(1, 6);
    }
  });
  it("rect gives 4 corners", () => {
    const b = balloon({ shape: "rect" });
    expect(balloonPolygon(b)).toEqual([
      { x: 100, y: 100 }, { x: 300, y: 100 }, { x: 300, y: 220 }, { x: 100, y: 220 },
    ]);
  });
  it("rotation rotates the outline about the center", () => {
    const b = balloon({ rotation: Math.PI / 2 });
    const poly = balloonPolygon(b);
    // a 90deg-rotated wide ellipse is tall: extent y > extent x
    let x0 = 1e9, x1 = -1e9, y0 = 1e9, y1 = -1e9;
    for (const p of poly) { x0 = Math.min(x0, p.x); x1 = Math.max(x1, p.x); y0 = Math.min(y0, p.y); y1 = Math.max(y1, p.y); }
    expect(y1 - y0).toBeGreaterThan(x1 - x0);
  });
  it("point-in-balloon respects shape + rotation", () => {
    const b = balloon();
    expect(pointInBalloon({ x: 200, y: 160 }, b)).toBe(true);   // center
    expect(pointInBalloon({ x: 200, y: 95 }, b)).toBe(false);    // above (ellipse)
    expect(pointInBalloon({ x: 299, y: 119 }, balloon({ shape: "rect" }))).toBe(true);  // just inside right edge
    // rotate 90: the ellipse becomes tall (ry' = 100 about cy=160 => y in 60..260)
    const r = balloon({ rotation: Math.PI / 2 });
    expect(pointInBalloon({ x: 200, y: 65 }, r)).toBe(true);    // inside the tall ellipse
    expect(pointInBalloon({ x: 200, y: 50 }, r)).toBe(false);   // beyond the top
    expect(pointInBalloon({ x: 200, y: 160 }, r)).toBe(true);
  });
});

describe("tail geometry", () => {
  const b = balloon();
  it("pointed tail reaches the anchor and is deterministic", () => {
    const tail = { anchor: { x: 200, y: 400 }, style: "pointed" as const, curvature: 0, width: 40 };
    const [line] = tailPolylines(b, tail);
    expect(line.some((p) => Math.abs(p.x - 200) < 1e-6 && Math.abs(p.y - 400) < 1e-6)).toBe(true);
    expect(tailPolylines(b, tail)).toEqual(tailPolylines(b, tail));
  });
  it("curvature bends the middle away from the straight path", () => {
    const straight = tailPolylines(b, { anchor: { x: 400, y: 160 }, style: "pointed", curvature: 0, width: 40 })[0];
    const bent = tailPolylines(b, { anchor: { x: 400, y: 160 }, style: "pointed", curvature: 1, width: 40 })[0];
    const midS = straight[1], midB = bent[1];
    expect(Math.hypot(midB.x - midS.x, midB.y - midS.y)).toBeGreaterThan(1);
  });
  it("rounded tail is denser than pointed; thought adds puffs; shout zigzags", () => {
    const tail = { anchor: { x: 200, y: 400 }, style: "pointed" as const, curvature: 0, width: 40 };
    expect(tailPolylines(b, { ...tail, style: "rounded" })[0].length)
      .toBeGreaterThan(tailPolylines(b, tail)[0].length);
    const thought = tailPolylines(b, { ...tail, style: "thought" });
    expect(thought).toHaveLength(3); // triangle + 2 puffs
    const shout = tailPolylines(b, { ...tail, style: "shout" })[0];
    expect(shout.length).toBeGreaterThan(10);
  });
  it("tails work for rect balloons too", () => {
    const r = balloon({ shape: "rect" });
    const [line] = tailPolylines(r, { anchor: { x: 200, y: 400 }, style: "pointed", curvature: 0, width: 40 });
    expect(line.length).toBe(5);
  });
});

describe("text wrapping + auto-fit", () => {
  const measure = (w: string) => w.length * 10; // 10px per char
  it("wraps to maxWidth", () => {
    const lines = wrapText("hello brave new world", 100, measure);
    expect(lines).toEqual(["hello", "brave new", "world"]); // 10px/char, maxWidth 100
  });
  it("honors explicit newlines and blank lines", () => {
    expect(wrapText("a\n\nb", 1000, measure)).toEqual(["a", "", "b"]);
  });
  it("applies the display transform (all-caps)", () => {
    const lines = wrapText("hi", 100, (w) => measure(w.toUpperCase()), (s) => s.toUpperCase());
    expect(lines).toEqual(["HI"]);
  });
  it("fitFontSize shrinks until the block fits", () => {
    const style = { ...defaultLettering("aaaa bbbb cccc dddd"), fontSize: 40 };
    const measureAt = (w: string, size: number) => w.length * size * 0.5;
    // width 100, height 40 => at size 40: "aaaa bbbb cccc dddd" measures 800 wide -> wraps a lot; must shrink
    const size = fitFontSize(style, 100, 40, measureAt);
    expect(size).toBeLessThan(40);
    const lines = wrapText(style.content, 100, (w) => measureAt(w, size));
    expect(lines.length * size * 1.15).toBeLessThanOrEqual(40 + 1e-9);
  });
  it("fitFontSize never goes below minSize", () => {
    const style = { ...defaultLettering("x".repeat(500)), fontSize: 40 };
    expect(fitFontSize(style, 10, 10, (w, s) => w.length * s * 0.5, undefined, 12)).toBe(12);
  });
});

describe("factories", () => {
  it("balloon/text defaults follow the spec (opaque, contain off, all-caps)", () => {
    const b = makeBalloon(0, 0, 10, 10);
    expect(b.fillMode).toBe("opaque");
    expect(b.containInCell).toBe(false);
    expect(b.text.allCaps).toBe(true);
    expect(b.tail).toBeNull();
    const t = makeText(5, 5);
    expect(t.kind).toBe("text");
    expect(t.x).toBe(5);
    expect(b.id).not.toBe(makeBalloon(0, 0, 10, 10).id);
  });
});

describe("BUG-10 tail polylines + fitFontSize width", () => {
  const b = balloon();
  const tail = (style: TailStyle) => ({ anchor: { x: 100, y: 400 }, style, curvature: 0.3, width: 24 });
  const maxStep = (pts: Pt[]) => {
    let m = 0;
    for (let i = 0; i < pts.length - 1; i++)
      m = Math.max(m, Math.hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y));
    return m;
  };
  it("rounded tail walks p1 -> a -> p2 without a jump edge", () => {
    const [poly] = tailPolylines(b, tail("rounded"));
    // the final edge closes the polygon (p2 -> p1); every other step is small
    expect(maxStep(poly.slice(0, -1))).toBeLessThan(40);
  });
  it("shout tail walks p1 -> a -> p2 without a jump edge", () => {
    const [poly] = tailPolylines(b, tail("shout"));
    expect(maxStep(poly.slice(0, -1))).toBeLessThan(40);
  });
  it("fitFontSize shrinks a single wide word until it fits the width", () => {
    const style = { ...defaultLettering(), content: "CRASH!", fontSize: 40 } as LetteringStyle;
    const size = fitFontSize(style, 100, 1000, (w, s) => w.length * s * 0.6);
    expect(size).toBeLessThanOrEqual(28);
    expect(size).toBeGreaterThanOrEqual(20);
  });
});
