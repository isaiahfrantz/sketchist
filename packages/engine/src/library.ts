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
