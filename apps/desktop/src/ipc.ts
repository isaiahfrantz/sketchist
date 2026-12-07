/** IPC handlers: SFTP ops + native save dialog. Registered from main only. */
import { ipcMain, dialog, BrowserWindow } from "electron";
import { writeFile } from "node:fs/promises";
import { sftpTest, sftpWrite, type SftpConfig } from "./sftp";

export function registerDesktopIpc(): void {
  ipcMain.handle("desktop:sftp-test", async (_e, cfg: SftpConfig) => sftpTest(cfg));

  ipcMain.handle("desktop:sftp-write", async (_e, cfg: SftpConfig, name: string, bytes: Uint8Array) => {
    await sftpWrite(cfg, name, new Uint8Array(bytes));
  });

  /** Native "Save as…" dialog + write — the desktop local-disk story. */
  ipcMain.handle("desktop:save-file", async (e, defaultName: string, bytes: Uint8Array, _mime: string) => {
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
}
