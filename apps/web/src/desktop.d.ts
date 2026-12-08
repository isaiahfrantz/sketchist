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
  /** Main-process fetch proxy (no CORS bound) for WebDAV on desktop. */
  davFetch(req: {
    url: string; method: string; headers: Record<string, string>; body?: Uint8Array;
  }): Promise<{ status: number; body: Uint8Array }>;
}

declare global {
  interface Window { gutterpenDesktop?: GutterpenDesktopBridge; }
}
