/**
 * Electron main: serve the built web app from a loopback origin (normal
 * browser behavior: OPFS, fetch) and open it. GPEN_DEV_URL points at the
 * vite dev server for development with HMR.
 */
import { app, BrowserWindow } from "electron";
import { join } from "node:path";
import { startStaticServer, type StaticServer } from "./server";
import { registerDesktopIpc } from "./ipc";
import { isSameOrigin } from "./netguard";
import { setKnownHostsPath } from "./sftp";

let server: StaticServer | null = null;

async function createWindow(appOrigin: string): Promise<void> {
  const devUrl = process.env.GPEN_DEV_URL;
  const origin = new URL(appOrigin).origin;
  const win = new BrowserWindow({
    width: 1280,
    height: 900,
    title: "GutterPen",
    webPreferences: {
      preload: join(__dirname, "preload.js"),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true, // SEC-02: renderer gets no Node even if something slips through
    },
  });
  // SEC-02: navigation stays on the app origin (URL-origin equality, not a
  // startsWith prefix); only the Google OAuth popup may open a new window.
  win.webContents.on("will-navigate", (e, url) => {
    if (!isSameOrigin(url, origin)) e.preventDefault();
  });
  win.webContents.setWindowOpenHandler(({ url }) => {
    let allow = false;
    try { allow = new URL(url).origin === "https://accounts.google.com"; } catch { /* deny */ }
    return { action: allow ? "allow" : "deny" };
  });
  await win.loadURL(devUrl ?? server!.url);
  win.on("closed", () => { void server?.close(); server = null; });
}

app.whenReady().then(async () => {
  const devUrl = process.env.GPEN_DEV_URL;
  if (!devUrl) server = await startStaticServer(join(__dirname, "..", "..", "web", "dist"));
  const appOrigin = devUrl ?? server!.url;
  // SEC-03: TOFU known-hosts file lives under the Electron user data dir
  try { setKnownHostsPath(join(app.getPath("userData"), "gpen-known-hosts.json")); } catch { /* headless test env */ }
  registerDesktopIpc(appOrigin);
  await createWindow(appOrigin);
  app.on("activate", () => { if (BrowserWindow.getAllWindows().length === 0) void createWindow(appOrigin); });
});

app.on("window-all-closed", () => {
  void server?.close();
  if (process.platform !== "darwin") app.quit();
});
