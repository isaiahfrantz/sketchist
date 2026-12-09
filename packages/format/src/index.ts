import { zipSync, unzipSync } from "fflate";
import { stableStringify } from "./stable.js";
import {
  MANIFEST_FILE, BOOK_FILE, PAGE_FILE,
  SCHEMA_VERSION, SUPPORTED_SCHEMA_VERSIONS,
  type BookDoc, type LoadedBook, type Manifest,
} from "./types.js";

export * from "./types.js";
export { stableStringify } from "./stable.js";

export const GENERATOR_VERSION = "0.0.0";

export class FormatError extends Error {}

export interface SaveOptions {
  /** fixed timestamp for deterministic output (tests); default now() */
  now?: Date;
}

/** Serialize a book to .gpen v0 bytes (zip, deterministic entry order). */
export function saveBook(book: BookDoc, opts: SaveOptions = {}): Uint8Array {
  validateBook(book);
  const manifest: Manifest = {
    app: "gutterpen",
    kind: "book",
    schemaVersion: SCHEMA_VERSION,
    savedAt: (opts.now ?? new Date()).toISOString(),
    generatorVersion: GENERATOR_VERSION,
  };
  const meta = {
    id: book.id, title: book.title, rtl: book.rtl,
    coverPageId: book.coverPageId, pageOrder: book.pageOrder,
    createdAt: book.createdAt, updatedAt: book.updatedAt,
  };
  const entries: Record<string, Uint8Array> = {
    [MANIFEST_FILE]: enc(stableStringify(manifest)),
    [BOOK_FILE]: enc(stableStringify(meta)),
  };
  for (const page of [...book.pages].sort((a, b) => (a.id < b.id ? -1 : 1))) {
    entries[PAGE_FILE(page.id)] = enc(stableStringify(page));
  }
  // deterministic: sort entry names
  const sorted: Record<string, Uint8Array> = {};
  for (const k of Object.keys(entries).sort()) sorted[k] = entries[k];
  return zipSync(sorted, { level: 6 });
}

/** Parse .gpen bytes into a book. Throws FormatError on any structural problem. */
export function loadBook(bytes: Uint8Array): LoadedBook {
  if (bytes.length < 4 || bytes[0] !== 0x50 || bytes[1] !== 0x4b) {
    throw new FormatError("not a .gpen file (bad zip magic)");
  }
  let files: Record<string, Uint8Array>;
  try {
    // SEC-04: bounded unzip (256 MB expanded, 500 entries) before allocating
    let entries = 0;
    let total = 0;
    files = unzipSync(bytes, {
      filter: (f) => {
        if (++entries > 500) throw new FormatError("zip has more than 500 entries");
        total += f.originalSize ?? 0;
        if (total > 256 * 1024 * 1024) throw new FormatError("zip expands beyond 256 MB");
        return true;
      },
    });
  } catch (e) {
    throw new FormatError(`corrupt zip: ${(e as Error).message}`);
  }
  const manifest = decodeJson(files[MANIFEST_FILE], MANIFEST_FILE) as Manifest;
  if (manifest.app !== "gutterpen" || manifest.kind !== "book") {
    throw new FormatError(`bad manifest app/kind: ${manifest.app}/${manifest.kind}`);
  }
  if (!(SUPPORTED_SCHEMA_VERSIONS as readonly number[]).includes(manifest.schemaVersion)) {
    throw new FormatError(
      `unsupported schemaVersion ${manifest.schemaVersion} (supported: ${SUPPORTED_SCHEMA_VERSIONS.join(", ")})`,
    );
  }
  const meta = decodeJson(files[BOOK_FILE], BOOK_FILE) as Omit<BookDoc, "pages">;
  const pages: BookDoc["pages"] = [];
  const seen = new Set<string>();
  for (const id of meta.pageOrder) {
    const raw = files[PAGE_FILE(id)];
    if (!raw) throw new FormatError(`missing page file for "${id}"`);
    const page = decodeJson(raw, PAGE_FILE(id)) as BookDoc["pages"][number];
    if (page.id !== id) throw new FormatError(`page id mismatch: ${page.id} vs ${id}`);
    pages.push(page);
    seen.add(id);
  }
  for (const name of Object.keys(files)) {
    const m = /^pages\/([^/]+)\/page\.json$/.exec(name);
    if (m && !seen.has(m[1])) throw new FormatError(`orphan page file ${name}`);
  }
  return { manifest, book: { ...meta, pages } };
}

function decodeJson(raw: Uint8Array | undefined, file: string): unknown {
  if (!raw) throw new FormatError(`missing required file "${file}"`);
  try {
    return JSON.parse(dec(new TextDecoder().decode(raw)));
  } catch (e) {
    throw new FormatError(`invalid JSON in "${file}": ${(e as Error).message}`);
  }
}
const dec = (s: string) => (s.charCodeAt(0) === 0xfeff ? s.slice(1) : s);
const enc = (s: string) => new TextEncoder().encode(s);

function validateBook(b: BookDoc): void {
  if (!b.id || !b.title) throw new FormatError("book requires id and title");
  const ids = new Set(b.pages.map((p) => p.id));
  if (ids.size !== b.pages.length) throw new FormatError("duplicate page ids");
  if (b.pageOrder.length !== b.pages.length || !b.pageOrder.every((id) => ids.has(id))) {
    throw new FormatError("pageOrder must list exactly the pages");
  }
  if (b.coverPageId !== null && !ids.has(b.coverPageId)) {
    throw new FormatError("coverPageId not found in pages");
  }
}
