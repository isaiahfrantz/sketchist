/**
 * SFTP storage backend (DESIGN §5.1 backend 6 — desktop only): connect, create
 * the target dir, write export/backup files. The ssh2 wiring is isolated in a
 * `SftpConnector`; everything above it is pure logic, unit-tested with a fake
 * session (no network in tests).
 */
import { Client as SshClient } from "ssh2";
import { createHash } from "node:crypto";
import { readFileSync, writeFileSync, mkdirSync } from "node:fs";
import { dirname, join } from "node:path";

export interface SftpConfig {
  host: string;
  port?: number;
  username: string;
  password?: string;
  privateKey?: string;
  passphrase?: string;
  /** directory created/used on the server (default "gutterpen") */
  remoteDir: string;
  /** SEC-03: optional user-pinned host-key fingerprint ("SHA256:...") */
  hostFingerprint?: string;
}

export class SftpError extends Error {}

/** SEC-02: remote file names must not escape the target dir or carry control
 *  chars — no slashes, no "..", no NUL/C0/DEL. */
export function assertSafeRemoteName(name: string): void {
  if (!name || name.includes("..") || /[\\/\0]/.test(name) || /[\x00-\x1f\x7f]/.test(name))
    throw new SftpError(`unsafe remote file name: ${JSON.stringify(name)}`);
}

// ---------- SEC-03: TOFU SSH host-key pinning ----------

/** "SHA256:<base64>" fingerprint of a host key (ssh2 public-key format). */
export function hostKeyFingerprint(key: Uint8Array | string): string {
  const buf = typeof key === "string" ? Buffer.from(key) : Buffer.from(key);
  return "SHA256:" + createHash("sha256").update(buf).digest("base64").replace(/=+$/, "");
}

/** host:port -> fingerprint store (file-backed in the desktop shell). */
export interface KnownHostsStore {
  get(hostPort: string): string | undefined;
  set(hostPort: string, fingerprint: string): void;
}

let knownHostsPath: string | null = null;
/** SEC-03: process-scoped in-memory fallback (no /tmp file — see below). */
let memoryHosts: KnownHostsStore | null = null;
/** Point the TOFU store at a file (Electron userData in the desktop shell). */
export function setKnownHostsPath(p: string): void { knownHostsPath = p; }

export function makeFileKnownHosts(path: string): KnownHostsStore {
  let cache: Record<string, string> | null = null;
  const load = (): Record<string, string> => {
    if (!cache) {
      try { cache = JSON.parse(readFileSync(path, "utf8")) as Record<string, string>; }
      catch { cache = {}; }
    }
    return cache;
  };
  return {
    get: (hostPort) => load()[hostPort],
    set: (hostPort, fp) => {
      const m = load();
      m[hostPort] = fp;
      mkdirSync(dirname(path), { recursive: true });
      writeFileSync(path, JSON.stringify(m, null, 2), "utf8");
    },
  };
}

export function defaultKnownHosts(): KnownHostsStore {
  if (knownHostsPath) return makeFileKnownHosts(knownHostsPath);
  // SEC-03 (round 2): never a predictable /tmp file (symlink/pre-seeding in a
  // world-writable dir) — fall back to a process-scoped in-memory store
  if (!memoryHosts) {
    const m = new Map<string, string>();
    memoryHosts = { get: (k) => m.get(k), set: (k, v) => { m.set(k, v); } };
  }
  return memoryHosts;
}

export interface HostKeyVerdict {
  ok: boolean;
  fingerprint: string;
  /** Actionable reason when the key is unknown-changed or pin-mismatched. */
  reason?: string;
}

/** Trust-on-first-use: record on first sight, pin to a configured fingerprint
 *  when given, reject a changed key (MITM) otherwise. */
export function verifyHostKeyPinned(
  store: KnownHostsStore, hostPort: string, key: Uint8Array | string, pinned?: string,
): HostKeyVerdict {
  const fp = hostKeyFingerprint(key);
  if (pinned) {
    return fp === pinned
      ? { ok: true, fingerprint: fp }
      : {
          ok: false, fingerprint: fp,
          reason: `SSH host key for ${hostPort} does not match the configured fingerprint (got ${fp})`,
        };
  }
  const known = store.get(hostPort);
  if (known === undefined) { store.set(hostPort, fp); return { ok: true, fingerprint: fp }; }
  if (known !== fp) {
    return {
      ok: false, fingerprint: fp,
      reason: `SSH host key changed for ${hostPort} — possible MITM; remove and re-add `
        + `the storage if you reinstalled the server (known ${known}, got ${fp})`,
    };
  }
  return { ok: true, fingerprint: fp };
}

/** Minimal session surface the provider needs (fakeable in tests). */
export interface SftpSession {
  mkdir(path: string): Promise<void>;
  writeFile(path: string, data: Uint8Array): Promise<void>;
  end(): void;
  /** SEC-03: host-key fingerprint of this connection, when verified. */
  hostKeyFingerprint?: string;
}

export type SftpConnector = (cfg: SftpConfig, knownHosts?: KnownHostsStore) => Promise<SftpSession>;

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

/** Real connector: ssh2 client -> sftp session. Host keys are TOFU-pinned
 *  (SEC-03): first connection records the fingerprint, later ones must match. */
export const ssh2Connector: SftpConnector = (cfg, knownHosts = defaultKnownHosts()) => new Promise((resolve, reject) => {
  const conn = new SshClient();
  let keyReason: string | null = null;
  let keyFp: string | undefined;
  conn.on("error", (err) => reject(
    keyReason ? new SftpError(keyReason) : new SftpError(`ssh: ${(err as Error).message}`)));
  conn.on("ready", () => {
    conn.sftp((err, sftp) => {
      if (err) { reject(new SftpError(`sftp: ${(err as Error).message}`)); return; }
      resolve({
        mkdir: (path) => new Promise<void>((res, rej) =>
          sftp.mkdir(path, (e) => (e ? rej(e) : res()))),
        writeFile: (path, data) => new Promise<void>((res, rej) =>
          sftp.writeFile(path, Buffer.from(data), (e) => (e ? rej(e) : res()))),
        end: () => conn.end(),
        hostKeyFingerprint: keyFp,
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
    hostVerifier: (key: Buffer) => {
      const v = verifyHostKeyPinned(
        knownHosts, `${cfg.host}:${cfg.port ?? 22}`, key, cfg.hostFingerprint);
      keyFp = v.fingerprint;
      keyReason = v.reason ?? null;
      return v.ok;
    },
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
    const fp = session.hostKeyFingerprint;
    return `SFTP ${cfg.host} — /${dir}/ ready${fp ? ` (host key ${fp})` : ""}`;
  } finally {
    session.end();
  }
}

/** Write one file into the target dir (creating it if needed). */
export async function sftpWrite(
  cfg: SftpConfig, name: string, bytes: Uint8Array, connect: SftpConnector = ssh2Connector,
): Promise<string> {
  assertSafeRemoteName(name); // SEC-02: never let a name escape the target dir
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
