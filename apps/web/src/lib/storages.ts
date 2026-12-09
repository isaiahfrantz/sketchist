/**
 * Storage targets (DESIGN.md §5.1): configured systems the app exports and
 * backs up to. The primary database stays in the app store (OPFS or the
 * picked local folder); targets are destinations, per the storage setup:
 * local disk (default), WebDAV, Google Drive, iCloud (iOS-gated, M6).
 */
import {
  WebDavClient, GoogleDriveClient, buildDriveAuthUrl, constantTimeEqual, DRIVE_SCOPE,
  StorageConfigStore, zipEntries,
  type PageStore, type StorageConfig,
} from "@gutterpen/engine";
import type { GutterpenDesktopBridge } from "../desktop";

export interface StorageTarget {
  cfg: StorageConfig;
  label: string;
  /** selectable for export right now? */
  ready: boolean;
  readyNote?: string;
  /** test connectivity (+ create the target dir for external systems) */
  test(): Promise<string>;
  /** write an export file into the target */
  writeFile(name: string, bytes: Uint8Array, mime: string): Promise<void>;
}

// ---------- platform detection ----------
export function platformInfo(): { isIOS: boolean; supportsFolderPicker: boolean } {
  const nav = navigator as Navigator & { maxTouchPoints?: number };
  const isIOS = /iPad|iPhone|iPod/.test(navigator.userAgent) ||
    (nav.platform === "MacIntel" && (nav.maxTouchPoints ?? 0) > 1); // iPadOS masquerading as Mac
  const supportsFolderPicker = typeof (window as unknown as { showDirectoryPicker?: unknown }).showDirectoryPicker === "function";
  return { isIOS, supportsFolderPicker };
}

/** True inside the Electron shell (preload bridge present). */
export function isDesktop(): boolean {
  return !!(window as { gutterpenDesktop?: unknown }).gutterpenDesktop;
}

/**
 * Optional build-time bundled Google OAuth client ID (`VITE_GDRIVE_CLIENT_ID`).
 * The app author creates the OAuth client once; end users then only click
 * Connect — no per-user client-ID setup. Client IDs are not secrets for
 * web/installed apps (they are identified by authorized origin / app id).
 */
export const bundledDriveClientId: string =
  (((import.meta as { env?: Record<string, string | undefined> }).env?.VITE_GDRIVE_CLIENT_ID) ?? "").trim();

/** Effective Drive client ID for a config: user-provided wins, else bundled. */
export function driveClientId(cfg: { config?: { clientId?: string } } | StorageConfig): string {
  return ((cfg.config?.clientId ?? "").trim()) || bundledDriveClientId;
}

/** Platform-appropriate storage kinds for the setup page (local always first). */
export function availableKinds(): StorageConfig["kind"][] {
  const { isIOS } = platformInfo();
  const kinds: StorageConfig["kind"][] = ["local", "webdav", "gdrive"];
  if (isIOS) kinds.push("icloud");
  if (isDesktop()) kinds.push("sftp");
  return kinds;
}

// ---------- local real folder (File System Access API; handle in IndexedDB) ----------
const IDB_NAME = "gutterpen-storage";
const IDB_STORE = "handles";

function idb(): Promise<IDBDatabase> {
  return new Promise((resolve, reject) => {
    const rq = indexedDB.open(IDB_NAME, 1);
    rq.onupgradeneeded = () => rq.result.createObjectStore(IDB_STORE);
    rq.onsuccess = () => resolve(rq.result);
    rq.onerror = () => reject(rq.error);
  });
}
async function idbPut(key: string, value: unknown): Promise<void> {
  const db = await idb();
  await new Promise<void>((resolve, reject) => {
    const tx = db.transaction(IDB_STORE, "readwrite");
    tx.objectStore(IDB_STORE).put(value, key);
    tx.oncomplete = () => resolve();
    tx.onerror = () => reject(tx.error);
  });
}
async function idbGet<T>(key: string): Promise<T | null> {
  const db = await idb();
  return new Promise((resolve, reject) => {
    const tx = db.transaction(IDB_STORE, "readonly");
    const rq = tx.objectStore(IDB_STORE).get(key);
    rq.onsuccess = () => resolve((rq.result as T) ?? null);
    rq.onerror = () => reject(rq.error);
  });
}

/** User gesture required: opens the folder picker (desktop Chromium). */
export async function pickLocalFolder(cfgId: string): Promise<FileSystemDirectoryHandle> {
  const picker = (window as unknown as {
    showDirectoryPicker(opts?: { mode?: string }): Promise<FileSystemDirectoryHandle>;
  }).showDirectoryPicker;
  const handle = await picker.call(window, { mode: "readwrite" });
  await idbPut(cfgId, handle);
  return handle;
}

/** Re-acquire the persisted folder handle (permission may have lapsed). */
export async function getLocalFolder(cfgId: string): Promise<FileSystemDirectoryHandle | null> {
  const handle = await idbGet<FileSystemDirectoryHandle>(cfgId);
  if (!handle) return null;
  // permission methods are experimental File System Access API — not in TS DOM lib
  const h = handle as FileSystemDirectoryHandle & {
    queryPermission?(d: { mode: string }): Promise<PermissionState>;
    requestPermission?(d: { mode: string }): Promise<PermissionState>;
  };
  const perm = await h.queryPermission?.({ mode: "readwrite" });
  if (perm === "granted") return handle;
  const req = await h.requestPermission?.({ mode: "readwrite" });
  return req === "granted" ? handle : null;
}

async function writeFolderFile(handle: FileSystemDirectoryHandle, name: string, bytes: Uint8Array): Promise<void> {
  const fh = await handle.getFileHandle(name, { create: true });
  const w = await fh.createWritable();
  await w.write(new Blob([bytes.slice() as BlobPart]));
  await w.close();
}

// ---------- Google Drive tokens (session-scoped; secrets never persisted) ----------
const tokenKey = (cfgId: string) => `gdrive-token-${cfgId}`;
// SEC-05: the OAuth CSRF nonce per config id (session-scoped like the token)
const oauthStateKey = (cfgId: string) => `gdrive-oauth-state-${cfgId}`;

export function saveDriveToken(cfgId: string, accessToken: string): void {
  sessionStorage.setItem(tokenKey(cfgId), JSON.stringify({ accessToken, at: Date.now() }));
}
export function getDriveToken(cfgId: string): string | null {
  try {
    const raw = sessionStorage.getItem(tokenKey(cfgId));
    if (!raw) return null;
    const { accessToken, at } = JSON.parse(raw) as { accessToken: string; at: number };
    if (Date.now() - at > 55 * 60 * 1000) return null; // implicit tokens live ~1 h
    return accessToken;
  } catch { return null; }
}

/** Open the Google OAuth popup for a configured client ID. */
export function openDriveConnect(cfgId: string, clientId: string): void {
  // SEC-05: CSRF nonce — generated here, kept per session, verified when the
  // popup posts the token back (consumeDriveState)
  const state = crypto.randomUUID();
  sessionStorage.setItem(oauthStateKey(cfgId), state);
  const redirect = `${location.origin}${location.pathname}?gdrive-callback=${encodeURIComponent(cfgId)}&gdrive-state=${encodeURIComponent(state)}`;
  window.open(buildDriveAuthUrl(clientId, redirect, DRIVE_SCOPE, state), "gdrive-connect", "width=480,height=640");
}

/** SEC-05: consume + constant-time-verify the OAuth state nonce. */
export function consumeDriveState(cfgId: string, state: string | undefined): boolean {
  const key = oauthStateKey(cfgId);
  const expected = sessionStorage.getItem(key);
  sessionStorage.removeItem(key);
  if (!expected || typeof state !== "string") return false;
  return constantTimeEqual(expected, state);
}

// ---------- target factory ----------
export function makeTarget(cfg: StorageConfig, appStore: PageStore): StorageTarget {
  switch (cfg.kind) {
    case "local": {
      if (cfg.config.mode === "folder" && cfg.config.folderName) {
        return {
          cfg, label: cfg.name || "Local folder", ready: true,
          async test() {
            const h = await getLocalFolder(cfg.id);
            if (!h) throw new Error("folder permission not granted — choose the folder again");
            return `Local folder: ${h.name}`;
          },
          async writeFile(name, bytes) {
            const h = await getLocalFolder(cfg.id);
            if (!h) throw new Error("folder permission not granted — choose the folder again");
            await writeFolderFile(h, name, bytes);
          },
        };
      }
      return {
        cfg, label: cfg.name || "Local disk (browser)", ready: true,
        async test() { return "Local browser storage (OPFS)"; },
        async writeFile(name, bytes) { await appStore.write(`exports/${name}`, bytes); },
      };
    }
    case "webdav": {
      const davBridge = () => (window as { gutterpenDesktop?: GutterpenDesktopBridge }).gutterpenDesktop;
      const b = davBridge();
      const client = new WebDavClient({
        baseUrl: cfg.config.baseUrl ?? "",
        username: cfg.config.username || undefined,
        password: cfg.config.password || undefined,
        // Desktop: main-process fetch — bypasses the renderer's CORS bound so
        // WebDAV works against servers with no CORS configuration at all.
        transport: isDesktop() && b ? async (url, req) => {
          const r = await b.davFetch({ url, method: req.method, headers: req.headers, body: req.body });
          return { status: r.status, bytes: r.body };
        } : undefined,
      });
      const dir = cfg.dir || "gutterpen";
      return {
        cfg, label: cfg.name || "WebDAV",
        ready: !!cfg.config.baseUrl,
        readyNote: cfg.config.baseUrl ? undefined : "missing server URL",
        async test() {
          const name = await client.test();
          await client.mkdirp(dir); // create the target dir on connect (spec)
          return `${name} — /${dir}/ ready`;
        },
        async writeFile(name, bytes) { await client.write(`${dir}/${name}`, bytes); },
      };
    }
    case "gdrive": {
      const token = getDriveToken(cfg.id);
      const cid = driveClientId(cfg);
      return {
        cfg, label: cfg.name || "Google Drive",
        ready: !!cid && !!token,
        readyNote: !cid ? "needs a Google OAuth client ID"
          : !token ? "not connected — use Connect" : undefined,
        async test() {
          if (!cid) throw new Error("configure a Google OAuth client ID first");
          const t = getDriveToken(cfg.id);
          if (!t) throw new Error("not connected — click Connect Google account");
          const client = new GoogleDriveClient(t);
          const who = await client.test();
          await client.ensureFolder(cfg.dir || "gutterpen");
          return `${who} — /${cfg.dir || "gutterpen"}/ ready`;
        },
        async writeFile(name, bytes, mime) {
          const t = getDriveToken(cfg.id);
          if (!t) throw new Error("not connected — click Connect Google account");
          const client = new GoogleDriveClient(t);
          const folder = await client.ensureFolder(cfg.dir || "gutterpen");
          await client.uploadFile(name, bytes, mime || "application/octet-stream", folder);
        },
      };
    }
    case "sftp": {
      const dir = cfg.dir || "gutterpen";
      const bridge = () => (window as { gutterpenDesktop?: GutterpenDesktopBridge }).gutterpenDesktop;
      const toCfg = () => ({
        host: cfg.config.host ?? "",
        port: cfg.config.port ? Number(cfg.config.port) : undefined,
        username: cfg.config.username ?? "",
        password: cfg.config.password || undefined,
        remoteDir: dir,
      });
      return {
        cfg, label: cfg.name || "SFTP",
        ready: isDesktop() && !!cfg.config.host && !!cfg.config.username,
        readyNote: !isDesktop() ? "desktop app only"
          : !cfg.config.host ? "missing host" : undefined,
        async test() {
          const b = bridge();
          if (!b) throw new Error("SFTP is only available in the desktop app");
          return b.sftpTest(toCfg());
        },
        async writeFile(name, bytes) {
          const b = bridge();
          if (!b) throw new Error("SFTP is only available in the desktop app");
          await b.sftpWrite(toCfg(), name, bytes);
        },
      };
    }
    case "icloud":
      return {
        cfg, label: cfg.name || "iCloud Drive", ready: false,
        readyNote: "ships with the iOS build (M6)",
        async test() { throw new Error("iCloud Drive support ships with the iOS build (M6)"); },
        async writeFile() { throw new Error("iCloud Drive support ships with the iOS build (M6)"); },
      };
  }
}

export async function listTargets(appStore: PageStore): Promise<StorageTarget[]> {
  const cfgs = await new StorageConfigStore(appStore).list();
  return cfgs.map((cfg) => makeTarget(cfg, appStore));
}

// ---------- full backup ----------
/**
 * Zip everything the app owns (library, books, rasters, stamps, templates).
 * Excludes storage configs (secrets) and generated exports.
 */
export async function backupBytes(appStore: PageStore): Promise<Uint8Array> {
  const files = await appStore.list("");
  const entries: Record<string, Uint8Array> = {};
  for (const path of files) {
    if (path.startsWith("storage/") || path.startsWith("exports/")) continue;
    const bytes = await appStore.read(path);
    if (bytes) entries[path] = bytes;
  }
  return zipEntries(entries);
}
