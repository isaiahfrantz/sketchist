import { describe, expect, it } from "vitest";
import { zipSync, strToU8 } from "fflate";
import {
  saveBook, loadBook, FormatError, GENERATOR_VERSION,
  MANIFEST_FILE, BOOK_FILE, PAGE_FILE,
  type BookDoc, type PageDoc,
} from "@gutterpen/format";

function page(id: string, over: Partial<PageDoc> = {}): PageDoc {
  return {
    id,
    background: { kind: "blank" },
    layers: [{ id: `${id}-L1`, name: "Line art", visible: true, opacity: 1, kind: "raster" }],
    cells: [],
    objects: [],
    ...over,
  };
}

function sampleBook(): BookDoc {
  return {
    id: "book-1",
    title: "Test Comics",
    rtl: true,
    coverPageId: "p1",
    pageOrder: ["p1", "p2"],
    pages: [page("p1"), page("p2", { background: { kind: "template", templateId: "grid-9" } })],
    createdAt: "2026-12-06T00:00:00.000Z",
    updatedAt: "2026-12-06T00:00:00.000Z",
  };
}

const NOW = new Date("2026-12-06T12:00:00.000Z");

describe("gpen v0 round trip", () => {
  it("save -> load returns an equal book", () => {
    const book = sampleBook();
    const loaded = loadBook(saveBook(book, { now: NOW }));
    expect(loaded.book).toEqual(book);
    expect(loaded.manifest.app).toBe("gutterpen");
    expect(loaded.manifest.schemaVersion).toBe(0);
    expect(loaded.manifest.savedAt).toBe(NOW.toISOString());
    expect(loaded.manifest.generatorVersion).toBe(GENERATOR_VERSION);
  });

  it("is byte-deterministic for the same input", () => {
    const a = saveBook(sampleBook(), { now: NOW });
    const b = saveBook(sampleBook(), { now: NOW });
    expect(Array.from(a)).toEqual(Array.from(b));
  });

  it("preserves page order and per-page content", () => {
    const loaded = loadBook(saveBook(sampleBook(), { now: NOW }));
    expect(loaded.book.pageOrder).toEqual(["p1", "p2"]);
    expect(loaded.book.pages[1].background).toEqual({ kind: "template", templateId: "grid-9" });
  });
});

describe("gpen v0 validation", () => {
  it("rejects non-zip input", () => {
    expect(() => loadBook(strToU8("hello world"))).toThrowError(FormatError);
  });

  it("rejects a missing manifest", () => {
    const z = zipSync({ "book.json": strToU8("{}") });
    expect(() => loadBook(z)).toThrowError(/missing required file/);
  });

  it("rejects unknown schemaVersion", () => {
    const book = sampleBook();
    const base = saveBook(book, { now: NOW });
    const files = {
      [MANIFEST_FILE]: strToU8(JSON.stringify({
        app: "gutterpen", kind: "book", schemaVersion: 99,
        savedAt: NOW.toISOString(), generatorVersion: "9",
      })),
      [BOOK_FILE]: strToU8(JSON.stringify({
        id: book.id, title: book.title, rtl: book.rtl, coverPageId: book.coverPageId,
        pageOrder: book.pageOrder, createdAt: book.createdAt, updatedAt: book.updatedAt,
      })),
      [PAGE_FILE("p1")]: strToU8(JSON.stringify(book.pages[0])),
      [PAGE_FILE("p2")]: strToU8(JSON.stringify(book.pages[1])),
    };
    expect(() => loadBook(zipSync(files))).toThrowError(/unsupported schemaVersion 99/);
  });

  it("rejects pageOrder that does not match pages", () => {
    const book = sampleBook();
    book.pageOrder = ["p1"];
    expect(() => saveBook(book)).toThrowError(/pageOrder/);
  });

  it("rejects a dangling coverPageId", () => {
    const book = sampleBook();
    book.coverPageId = "nope";
    expect(() => saveBook(book)).toThrowError(/coverPageId/);
  });
});

describe("SEC-04 .gpen zip bounds", () => {
  it("rejects books with more than 500 zip entries", () => {
    const pages = Array.from({ length: 501 }, (_, i) => page(`p${i}`));
    const bytes = saveBook({
      id: "bomb", title: "Bomb", rtl: false, coverPageId: "p0",
      pageOrder: pages.map((p) => p.id), pages,
      createdAt: "2026-12-08T00:00:00.000Z", updatedAt: "2026-12-08T00:00:00.000Z",
    });
    expect(() => loadBook(bytes)).toThrow(/more than 500/);
  });
});
