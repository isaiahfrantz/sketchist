/** IPC handlers: SFTP ops + native save dialog. Registered from main only.
 *  SEC-02: every handler validates the sender origin and the dav-fetch
 *  surface is restricted to http(s) + WebDAV methods. */
import { ipcMain, dialog, BrowserWindow, type IpcMainInvokeEvent } from "electron";
import { writeFile } from "node:fs/promises";
import { sftpTest, sftpWrite, type SftpConfig } from "./sftp";

const DAV_METHODS = new Set(["PROPFIND", "MKCOL", "PUT", "GET", "DELETE", "OPTIONS", "HEAD"]);

export function registerDesktopIpc(appOrigin: string): void {
  const origin = new URL(appOrigin).origin;
  const guard = (e: IpcMainInvokeEvent) => {
    if ((e.senderFrame?.origin ?? "") !== origin) throw new Error("forbidden IPC sender");
  };

  ipcMain.handle("desktop:sftp-test", async (e, cfg: SftpConfig) => { guard(e); return sftpTest(cfg); });

  ipcMain.handle("desktop:sftp-write", async (e, cfg: SftpConfig, name: string, bytes: Uint8Array) => {
    guard(e);
    await sftpWrite(cfg, name, new Uint8Array(bytes));
  });

  /** Native "Save as…" dialog + write — the desktop local-disk story. */
  ipcMain.handle("desktop:save-file", async (e, defaultName: string, bytes: Uint8Array, _mime: string) => {
    guard(e);
    const win = BrowserWindow.fromWebContents(e.sender);
    const { canceled, filePath } = await dialog.showSaveDialog(win!, {
      defaultPath: defaultName,
      filters: [
        { name: "Comic archive", extensions: ["cbz"] },
        { name: "PDF document", extensions: ["pdf"] },
        { name: "PNG image", extensions: ["png"] },
        { name: "ZIP archive", extensions: ["zip"] },
        { name: "All files", extensions: ["*"] },
      ],
    });
    if (canceled || !filePath) return null;
    await writeFile(filePath, new Uint8Array(bytes));
    return filePath;
  });

  /**
   * WebDAV proxy: renderer fetch is CORS-bound (most WebDAV servers never
   * answer the OPTIONS preflight), main-process Node fetch is not — so on
   * desktop WebDAV works against servers with zero CORS configuration.
   */
  ipcMain.handle("desktop:dav-fetch", async (e, req: {
    url: string; method: string; headers: Record<string, string>; body?: Uint8Array;
  }) => {
    guard(e);
    let u: URL;
    try { u = new URL(req.url); } catch { throw new Error("dav-fetch: invalid url"); }
    // SEC-02: no file:/data: fetch primitive, no arbitrary methods
    if (u.protocol !== "http:" && u.protocol !== "https:") throw new Error("dav-fetch: http(s) urls only");
    const method = req.method.toUpperCase();
    if (!DAV_METHODS.has(method)) throw new Error(`dav-fetch: method ${method} not allowed`);
    const res = await fetch(u.toString(), {
      method,
      headers: req.headers,
      body: req.body ? new Uint8Array(req.body) : undefined,
    });
    return { status: res.status, body: new Uint8Array(await res.arrayBuffer()) };
  });
}
