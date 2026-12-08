/** Preload: expose the desktop bridge (context-isolated, no nodeIntegration). */
import { contextBridge, ipcRenderer } from "electron";

contextBridge.exposeInMainWorld("gutterpenDesktop", {
  isDesktop: true,
  sftpTest: (cfg: unknown) => ipcRenderer.invoke("desktop:sftp-test", cfg),
  sftpWrite: (cfg: unknown, name: string, bytes: Uint8Array) =>
    ipcRenderer.invoke("desktop:sftp-write", cfg, name, bytes),
  saveFile: (defaultName: string, bytes: Uint8Array, mime: string) =>
    ipcRenderer.invoke("desktop:save-file", defaultName, bytes, mime),
  davFetch: (req: unknown) => ipcRenderer.invoke("desktop:dav-fetch", req),
});
