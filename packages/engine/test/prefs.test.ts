import { describe, expect, it } from "vitest";
import { CELL_BORDER_PRESETS, DEFAULT_CELL_BORDER_WIDTH, resolveBorderWidth } from "../src/index.js";

describe("cell border preferences (user batch 2026-12-08)", () => {
  it("product default for new cells is medium", () => {
    expect(DEFAULT_CELL_BORDER_WIDTH).toBe(15);
  });
  it("presets are small/medium/thick at 5/15/20", () => {
    expect(CELL_BORDER_PRESETS.map((p) => [p.id, p.width]))
      .toEqual([["small", 5], ["medium", 15], ["thick", 20]]);
  });
  it("book override beats user default beats product default", () => {
    expect(resolveBorderWidth(5, 20)).toBe(5);
    expect(resolveBorderWidth(undefined, 20)).toBe(20);
    expect(resolveBorderWidth(undefined, undefined)).toBe(15);
  });
});
