/** Desktop (Electron) bridge — implemented by apps/desktop/src/preload.ts. */
export interface GutterpenSftpConfig {
  host: string;
  port?: number;
  username: string;
  password?: string;
  privateKey?: string;
  remoteDir: string;
}

export interface GutterpenDesktopBridge {
  isDesktop: true;
  sftpTest(cfg: GutterpenSftpConfig): Promise<string>;
  sftpWrite(cfg: GutterpenSftpConfig, name: string, bytes: Uint8Array): Promise<string>;
  saveFile(defaultName: string, bytes: Uint8Array, mime: string): Promise<string | null>;
}

declare global {
  interface Window { gutterpenDesktop?: GutterpenDesktopBridge; }
}
