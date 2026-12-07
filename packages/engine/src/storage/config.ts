/**
 * Storage system configurations (DESIGN.md §5.1): users add as many storage
 * systems as they want. Kinds: local disk (default), WebDAV, Google Drive,
 * iCloud (iOS-gated). Configs live in the primary store; secrets (WebDAV
 * password, Drive tokens) stay local and are excluded from backups.
 */
import type { PageStore } from "./persistence.js";

export type StorageKind = "local" | "webdav" | "gdrive" | "icloud" | "sftp";

export interface StorageConfig {
  id: string;
  kind: StorageKind;
  name: string;
  /** target directory created/used on external systems (default "gutterpen") */
  dir: string;
  /**
   * kind-specific settings:
   *  webdav: { baseUrl, username?, password? }
   *  gdrive: { clientId }
   *  local:  { mode: "opfs" | "folder" }  (folder = File System Access API pick)
   */
  config: Record<string, string>;
  createdAt: string;
}

let cfgSeq = 0;
export function newStorageId(): string {
  return `st-${Date.now().toString(36)}-${(cfgSeq++).toString(36)}`;
}

export function defaultStorageConfig(kind: StorageKind): StorageConfig {
  const base: StorageConfig = {
    id: newStorageId(), kind, name: "", dir: "gutterpen",
    config: {}, createdAt: new Date().toISOString(),
  };
  if (kind === "webdav") base.name = "WebDAV";
  if (kind === "gdrive") base.name = "Google Drive";
  if (kind === "local") { base.name = "Local disk"; base.config = { mode: "opfs" }; base.dir = ""; }
  if (kind === "icloud") base.name = "iCloud Drive";
  if (kind === "sftp") base.name = "SFTP (NAS)";
  return base;
}

export class StorageConfigStore {
  private static INDEX = "storage/config.json";
  constructor(private store: PageStore) {}

  async list(): Promise<StorageConfig[]> {
    const raw = await this.store.read(StorageConfigStore.INDEX);
    return raw ? (JSON.parse(new TextDecoder().decode(raw)) as StorageConfig[]) : [];
  }
  async save(cfg: StorageConfig): Promise<void> {
    const all = await this.list();
    const i = all.findIndex((x) => x.id === cfg.id);
    if (i >= 0) all[i] = cfg; else all.push(cfg); // appended: existing order preserved
    await this.store.write(StorageConfigStore.INDEX, new TextEncoder().encode(JSON.stringify(all)));
  }
  async remove(id: string): Promise<void> {
    const all = await this.list();
    await this.store.write(StorageConfigStore.INDEX,
      new TextEncoder().encode(JSON.stringify(all.filter((x) => x.id !== id))));
  }
}