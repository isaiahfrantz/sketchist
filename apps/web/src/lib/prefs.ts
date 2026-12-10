/** User batch 2026-12-08: preferences storage — library-wide user defaults
 *  (settings/user.json) plus per-book overrides (settings/book-<id>.json).
 *  The editor primes a module cache on mount so cell creation can read the
 *  effective default synchronously. */
import { readJson, writeJson, resolveBorderWidth, type PageStore } from "@gutterpen/engine";

export const USER_PREFS = "settings/user.json";
export const bookPrefsPath = (bookId: string) => `settings/book-${bookId}.json`;

export interface Prefs {
  cellBorderWidth?: number;
}

let cacheUser: Prefs = {};
let cacheBook: Prefs = {};
let cacheBookId = "";

export async function primePrefs(store: PageStore, bookId: string): Promise<void> {
  cacheBookId = bookId;
  const [u, b] = await Promise.all([
    readJson<Prefs>(store, USER_PREFS).catch(() => null),
    readJson<Prefs>(store, bookPrefsPath(bookId)).catch(() => null),
  ]);
  cacheUser = u ?? {};
  cacheBook = b ?? {};
}

/** Effective default line thickness for NEW cells in the primed book. */
export function cachedBorderWidth(): number {
  return resolveBorderWidth(cacheBook.cellBorderWidth, cacheUser.cellBorderWidth);
}

export async function saveUserPrefs(store: PageStore, p: Prefs): Promise<void> {
  cacheUser = p;
  await writeJson(store, USER_PREFS, p);
}

export async function saveBookPrefs(store: PageStore, bookId: string, p: Prefs): Promise<void> {
  if (bookId === cacheBookId) cacheBook = p;
  await writeJson(store, bookPrefsPath(bookId), p);
}
