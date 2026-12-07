/**
 * SFTP storage backend (DESIGN §5.1 backend 6 — desktop only): connect, create
 * the target dir, write export/backup files. The ssh2 wiring is isolated in a
 * `SftpConnector`; everything above it is pure logic, unit-tested with a fake
 * session (no network in tests).
 */
import { Client as SshClient } from "ssh2";

export interface SftpConfig {
  host: string;
  port?: number;
  username: string;
  password?: string;
  privateKey?: string;
  passphrase?: string;
  /** directory created/used on the server (default "gutterpen") */
  remoteDir: string;
}

export class SftpError extends Error {}

/** Minimal session surface the provider needs (fakeable in tests). */
export interface SftpSession {
  mkdir(path: string): Promise<void>;
  writeFile(path: string, data: Uint8Array): Promise<void>;
  end(): void;
}

export type SftpConnector = (cfg: SftpConfig) => Promise<SftpSession>;

/** True when an error means "directory already exists" (tolerated by mkdirp). */
export function isExistsError(e: unknown): boolean {
  const code = (e as { code?: string | number })?.code;
  if (code === "4" || code === 4) return true; // SSH_FX_FAILURE — ssh2's mkdir-on-existing
  return /exist/i.test(String((e as Error)?.message ?? ""));
}

/** Create dirs level by level; tolerates existing ones. Absolute or relative. */
export async function sftpMkdirp(session: SftpSession, dir: string): Promise<void> {
  const absolute = dir.startsWith("/");
  const parts = dir.split("/").filter(Boolean);
  let cur = absolute ? "/" : "";
  for (const part of parts) {
    cur = cur === "/" ? `/${part}` : cur ? `${cur}/${part}` : part;
    try {
      await session.mkdir(cur);
    } catch (e) {
      if (!isExistsError(e)) throw e;
    }
  }
}

export function joinRemote(dir: string, name: string): string {
  const clean = dir.replace(/\/+$/, "");
  return `${clean}/${name}`;
}

/** Real connector: ssh2 client -> sftp session. */
export const ssh2Connector: SftpConnector = (cfg) => new Promise((resolve, reject) => {
  const conn = new SshClient();
  conn.on("error", (err) => reject(new SftpError(`ssh: ${(err as Error).message}`)));
  conn.on("ready", () => {
    conn.sftp((err, sftp) => {
      if (err) { reject(new SftpError(`sftp: ${(err as Error).message}`)); return; }
      resolve({
        mkdir: (path) => new Promise<void>((res, rej) =>
          sftp.mkdir(path, (e) => (e ? rej(e) : res()))),
        writeFile: (path, data) => new Promise<void>((res, rej) =>
          sftp.writeFile(path, Buffer.from(data), (e) => (e ? rej(e) : res()))),
        end: () => conn.end(),
      });
    });
  });
  conn.connect({
    host: cfg.host,
    port: cfg.port ?? 22,
    username: cfg.username,
    ...(cfg.privateKey
      ? { privateKey: cfg.privateKey, passphrase: cfg.passphrase }
      : { password: cfg.password ?? "" }),
  });
});

/** Test connectivity + create the target dir (the storage-setup contract). */
export async function sftpTest(
  cfg: SftpConfig, connect: SftpConnector = ssh2Connector,
): Promise<string> {
  const dir = cfg.remoteDir || "gutterpen";
  const session = await connect(cfg);
  try {
    await sftpMkdirp(session, dir);
    return `SFTP ${cfg.host} — /${dir}/ ready`;
  } finally {
    session.end();
  }
}

/** Write one file into the target dir (creating it if needed). */
export async function sftpWrite(
  cfg: SftpConfig, name: string, bytes: Uint8Array, connect: SftpConnector = ssh2Connector,
): Promise<string> {
  const dir = cfg.remoteDir || "gutterpen";
  const session = await connect(cfg);
  try {
    await sftpMkdirp(session, dir);
    const path = joinRemote(dir, name);
    await session.writeFile(path, bytes);
    return path;
  } finally {
    session.end();
  }
}
