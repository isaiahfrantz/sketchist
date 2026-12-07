import type { PageStore } from "./storage/persistence.js";

/** Library/book/page metadata persisted through any PageStore. DOM-free + testable. */
export interface BookMeta { id: string; title: string; rtl: boolean; coverPageId: string | null; updatedAt: string; }

export interface BookFile {
  meta: BookMeta;
  pageOrder: string[];
  pages: Record<string, PageVector>;  // vector scene per page (raster lives in PagePersistence tiles)
}

export interface PageVector {
  id: string;
  background: { kind: "blank" } | { kind: "template"; templateId: string };
  cells: unknown[];      // typed as cells/Cell at the app layer; opaque here (M2)
  objects: unknown[];    // balloons/text (M4)
}

export class LibraryStore {
  private static INDEX = "library/index.json";
  private static bookPath = (id: string) => `books/${id}/book.json`;

  constructor(private store: PageStore) {}

  async listBooks(): Promise<BookMeta[]> {
    const raw = await this.store.read(LibraryStore.INDEX);
    return raw ? (JSON.parse(new TextDecoder().decode(raw)) as BookMeta[]) : [];
  }
  private async writeIndex(books: BookMeta[]) {
    await this.store.write(LibraryStore.INDEX, new TextEncoder().encode(JSON.stringify(books)));
  }
  async createBook(title: string, rtl = false): Promise<BookFile> {
    const meta: BookMeta = { id: `book-${Date.now().toString(36)}`, title, rtl, coverPageId: null, updatedAt: new Date().toISOString() };
    const file: BookFile = { meta, pageOrder: [], pages: {} };
    await this.saveBook(file); // saveBook maintains the index entry
    return file;
  }
  async loadBook(id: string): Promise<BookFile | null> {
    const raw = await this.store.read(LibraryStore.bookPath(id));
    return raw ? (JSON.parse(new TextDecoder().decode(raw)) as BookFile) : null;
  }
  async saveBook(file: BookFile) {
    file.meta.updatedAt = new Date().toISOString();
    await this.store.write(LibraryStore.bookPath(file.meta.id), new TextEncoder().encode(JSON.stringify(file)));
    const books = await this.listBooks();
    const i = books.findIndex((b) => b.id === file.meta.id);
    if (i >= 0) books[i] = file.meta; else books.unshift(file.meta);
    await this.writeIndex(books);
  }
  async deleteBook(id: string) {
    await this.store.remove(LibraryStore.bookPath(id));
    await this.writeIndex((await this.listBooks()).filter((b) => b.id !== id));
  }
}

/** Page persistence doc id inside the library namespace. */
export const pageDocId = (bookId: string, pageId: string) => `${bookId}--${pageId}`;

/** Cell-canvas raster doc id (per cell, inside the same book namespace). */
export const cellDocId = (bookId: string, pageId: string, cellId: string) =>
  `${bookId}--${pageId}--${cellId}`;

// ---------- generic JSON documents over any PageStore ----------
const enc = new TextEncoder(), dec = new TextDecoder();

/** Typed JSON file in a store (book scenes, settings, template packs...). */
export async function readJson<T>(store: PageStore, path: string): Promise<T | null> {
  const raw = await store.read(path);
  return raw ? (JSON.parse(dec.decode(raw)) as T) : null;
}
export async function writeJson(store: PageStore, path: string, value: unknown): Promise<void> {
  await store.write(path, enc.encode(JSON.stringify(value)));
}

/** Library-level user templates: a saved page scene reusable across books. */
export interface UserTemplate {
  id: string;
  name: string;
  width: number;
  height: number;
  cells: unknown[];
  createdAt: string;
}

export class TemplateStore {
  private static INDEX = "templates/index.json";
  constructor(private store: PageStore) {}

  async list(): Promise<UserTemplate[]> {
    return (await readJson<UserTemplate[]>(this.store, TemplateStore.INDEX)) ?? [];
  }
  async save(t: UserTemplate): Promise<void> {
    await writeJson(this.store, `templates/${t.id}.json`, t);
    const all = await this.list();
    const i = all.findIndex((x) => x.id === t.id);
    if (i >= 0) all[i] = t; else all.unshift(t);
    await writeJson(this.store, TemplateStore.INDEX, all);
  }
  async remove(id: string): Promise<void> {
    await this.store.remove(`templates/${id}.json`);
    await writeJson(this.store, TemplateStore.INDEX, (await this.list()).filter((x) => x.id !== id));
  }
}
