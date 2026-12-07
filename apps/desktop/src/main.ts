/**
 * Electron main: serve the built web app from a loopback origin (normal
 * browser behavior: OPFS, fetch) and open it. GPEN_DEV_URL points at the
 * vite dev server for development with HMR.
 */
import { app, BrowserWindow } from "electron";
import { join } from "node:path";
import { startStaticServer, type StaticServer } from "./server";
import { registerDesktopIpc } from "./ipc";

let server: StaticServer | null = null;

async function createWindow(): Promise<void> {
  const devUrl = process.env.GPEN_DEV_URL;
  if (!devUrl) {
    // dist/main.js -> ../../web/dist (apps/desktop/dist -> apps/web/dist)
    server = await startStaticServer(join(__dirname, "..", "..", "web", "dist"));
  }
  const win = new BrowserWindow({
    width: 1280,
    height: 900,
    title: "GutterPen",
    webPreferences: {
      preload: join(__dirname, "preload.js"),
      contextIsolation: true,
      nodeIntegration: false,
    },
  });
  await win.loadURL(devUrl ?? server!.url);
  win.on("closed", () => { void server?.close(); server = null; });
}

app.whenReady().then(async () => {
  registerDesktopIpc();
  await createWindow();
  app.on("activate", () => { if (BrowserWindow.getAllWindows().length === 0) void createWindow(); });
});

app.on("window-all-closed", () => {
  void server?.close();
  if (process.platform !== "darwin") app.quit();
});
