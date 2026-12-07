/** .gpen schema v0 — see docs/format-v0.md. v0 is experimental: layout may change before 1.0. */
export const SCHEMA_VERSION = 0;
export const SUPPORTED_SCHEMA_VERSIONS = [0] as const;

export const MANIFEST_FILE = "manifest.json";
export const BOOK_FILE = "book.json";
export const PAGE_FILE = (pageId: string) => `pages/${pageId}/page.json`;

export interface Manifest {
  app: "gutterpen";
  kind: "book";
  schemaVersion: number;
  savedAt: string; // ISO 8601
  generatorVersion: string;
}

export type Background = { kind: "blank" } | { kind: "template"; templateId: string };

export interface Layer {
  id: string;
  name: string;
  visible: boolean;
  opacity: number; // 0..1
  kind: "raster";
}

export interface PageDoc {
  id: string;
  background: Background;
  layers: Layer[];
  cells: unknown[];   // vector cells — designed in M2
  objects: unknown[]; // balloons/text/top objects — M4
}

export interface BookDoc {
  id: string;
  title: string;
  rtl: boolean;
  coverPageId: string | null;
  pageOrder: string[];
  pages: PageDoc[];
  createdAt: string;
  updatedAt: string;
}

export interface LoadedBook {
  manifest: Manifest;
  book: BookDoc;
}
