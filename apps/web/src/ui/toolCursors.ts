/**
 * Tool-icon mouse cursors (§6.37c, user request 2026-12-08): simplified
 * 24×24 glyphs rendered as SVG data-URI cursors with a white halo so they
 * read on any background. The roomy grid icons live in ToolIcon (Editor.tsx);
 * these are cursor-tuned copies — hotspot = the tool's contact point.
 * Chromium + Firefox render SVG cursors; Safari falls through to `crosshair`.
 */

interface Glyph {
  /** SVG markup for the 24×24 viewBox; strokes/fills use currentColor so the
   *  halo + ink layers below can recolor it via the group's `color`. */
  inner: string;
  /** hotspot (x y) in glyph px — the tool's contact point */
  hot: [number, number];
}

const GLYPHS: Record<string, Glyph> = {
  "core.pen": {
    inner: '<path d="M12 3c3 4 5 6.5 5 9a5 5 0 0 1-10 0c0-2.5 2-5 5-9z" stroke="currentColor"/>'
      + '<path d="M12 12v6" stroke="currentColor"/>'
      + '<circle cx="12" cy="10.5" r="1.3" fill="currentColor" stroke="none"/>',
    hot: [12, 18],
  },
  "core.pencil": {
    inner: '<path d="M5 19l1.2-4.2L15.5 5.5l3 3L9.2 17.8z" stroke="currentColor"/>'
      + '<path d="M13.5 7.5l3 3" stroke="currentColor"/>',
    hot: [5, 19],
  },
  "core.brush": {
    inner: '<path d="M14 4l6 6" stroke="currentColor"/>'
      + '<circle cx="8.5" cy="15.5" r="4" fill="currentColor" stroke="none"/>'
      + '<path d="M11.5 12.5l2.5-2.5" stroke="currentColor"/>',
    hot: [8.5, 15.5],
  },
  "core.eraser": {
    inner: '<rect x="5" y="12" width="13" height="7" rx="1.5" stroke="currentColor" '
      + 'transform="rotate(-32 11.5 15.5)"/><path d="M9.5 18.5l6-9" stroke="currentColor"/>',
    hot: [7, 17],
  },
  "core.fill": {
    inner: '<path d="M7.5 4.5l8.5 8.5-5 5-8.5-8.5z" stroke="currentColor"/>'
      + '<path d="M17.5 14.5c1.4 1.9 2.3 3.1 2.3 4.3a2.3 2.3 0 0 1-4.6 0c0-1.2.9-2.4 2.3-4.3z" stroke="currentColor"/>',
    hot: [17, 18],
  },
  "core.pastel": {
    inner: '<path d="M7 17L15 9" stroke="currentColor" stroke-width="4"/>'
      + '<circle cx="17.5" cy="6.5" r="1.6" fill="currentColor" stroke="none"/>',
    hot: [15, 9],
  },
  "core.chalk": {
    inner: '<path d="M7 17L15 9" stroke="currentColor" stroke-width="4"/>'
      + '<circle cx="19" cy="15" r="1" fill="currentColor" stroke="none"/>'
      + '<circle cx="5" cy="8" r="1" fill="currentColor" stroke="none"/>',
    hot: [15, 9],
  },
  "core.flatbrush": {
    inner: '<path d="M15 3l6 6" stroke="currentColor"/>'
      + '<rect x="5.5" y="12.5" width="10" height="5" rx="1" stroke="currentColor" '
      + 'transform="rotate(-45 10.5 15)"/>',
    hot: [8, 17],
  },
  "core.airbrush": {
    inner: '<path d="M5 17l4.5-4.5 3 3L8 20z" stroke="currentColor"/>'
      + '<circle cx="14" cy="8" r="1" fill="currentColor" stroke="none"/>'
      + '<circle cx="18" cy="6" r="1" fill="currentColor" stroke="none"/>'
      + '<circle cx="17" cy="11" r="1" fill="currentColor" stroke="none"/>',
    hot: [6, 19],
  },
  "core.stamp": {
    inner: '<circle cx="12" cy="7" r="3" stroke="currentColor"/><path d="M12 10v5" stroke="currentColor"/>'
      + '<rect x="6" y="16" width="12" height="4" rx="1" stroke="currentColor"/>',
    hot: [12, 20],
  },
  "core.smudge": {
    inner: '<path d="M7 13a5 5 0 0 1 10 0c0 4-3 5-3 7" stroke="currentColor"/>'
      + '<path d="M10.5 13a1.5 1.5 0 0 1 3 0c0 2-1 2.5-1 4" stroke="currentColor"/>',
    hot: [12, 20],
  },
  // core.magic deliberately has NO glyph: the wand is a selection tool and
  // the normal pointer reads better than the icon (§6.38b user request)
};

const cursorSvg = (inner: string) =>
  '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24">'
  // halo pass: fat white outline so the glyph reads on dark paper too
  + `<g color="#ffffff" fill="none" stroke="#ffffff" stroke-width="4" stroke-linecap="round" stroke-linejoin="round" opacity="0.9">${inner}</g>`
  // ink pass: the glyph itself
  + `<g color="#20242c" fill="none" stroke="#20242c" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">${inner}</g>`
  + "</svg>";

/** CSS `cursor` value for a tool: its icon (with hotspot), `crosshair`
 *  fallback. The wand gets the NORMAL pointer (§6.38b): selection tools read
 *  better with the system arrow than with a custom glyph. */
export function toolCursorCss(toolId: string | null | undefined): string {
  if (toolId === "core.magic") return "default";
  const g = toolId ? GLYPHS[toolId] : undefined;
  if (!g) return "crosshair";
  const url = `data:image/svg+xml,${encodeURIComponent(cursorSvg(g.inner))}`;
  return `url("${url}") ${g.hot[0]} ${g.hot[1]}, crosshair`;
}