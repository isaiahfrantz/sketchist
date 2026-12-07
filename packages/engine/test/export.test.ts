import { describe, expect, it } from "vitest";
import { unzipSync } from "fflate";
import { makeCbz, CbzError } from "@gutterpen/engine";

describe("CBZ export", () => {
  it("zips pages in order with default names", () => {
    const p1 = new Uint8Array([137, 80, 78, 71, 1]);
    const p2 = new Uint8Array([137, 80, 78, 71, 2]);
    const bytes = makeCbz([{ png: p1 }, { png: p2 }]);
    const files = unzipSync(bytes);
    expect(Object.keys(files).sort()).toEqual(["page-001.png", "page-002.png"]);
    expect(files["page-001.png"]).toEqual(p1);
    expect(files["page-002.png"]).toEqual(p2);
  });
  it("honors explicit entry names and rejects duplicates/empty", () => {
    const bytes = makeCbz([{ name: "cover.png", png: new Uint8Array([9]) }]);
    expect(Object.keys(unzipSync(bytes))).toEqual(["cover.png"]);
    expect(() => makeCbz([])).toThrow(CbzError);
    expect(() => makeCbz([{ png: new Uint8Array(1) }, { name: "x.png", png: new Uint8Array(1) }, { name: "x.png", png: new Uint8Array(1) }])).toThrow(/duplicate/);
  });
});
