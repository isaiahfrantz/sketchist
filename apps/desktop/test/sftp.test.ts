import { describe, expect, it } from "vitest";
import {
  sftpMkdirp, sftpTest, sftpWrite, isExistsError, joinRemote,
  verifyHostKeyPinned, hostKeyFingerprint, makeFileKnownHosts, defaultKnownHosts,
  type KnownHostsStore, type SftpSession, type SftpConfig,
} from "../src/sftp";
import { mkdtempSync, rmSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";

/** in-memory known-hosts store */
function memHosts(): KnownHostsStore {
  const m = new Map<string, string>();
  return { get: (k) => m.get(k), set: (k, v) => { m.set(k, v); } };
}

/** file-backed store in a temp dir (cleaned per test) */
function fileHosts(): { store: KnownHostsStore; file: string; cleanup: () => void } {
  const dir = mkdtempSync(path.join(tmpdir(), "gpen-kh-"));
  const file = path.join(dir, "known_hosts.json");
  return { store: makeFileKnownHosts(file), file, cleanup: () => rmSync(dir, { recursive: true, force: true }) };
}

/** In-memory fake sftp session (self-referential so `ends` is live). */
function fakeSession(): SftpSession & { dirs: Set<string>; files: Map<string, Uint8Array>; ends: number } {
  const dirs = new Set<string>(["/"]);
  const files = new Map<string, Uint8Array>();
  const session = {
    dirs, files, ends: 0,
    async mkdir(p: string) {
      if (dirs.has(p)) throw Object.assign(new Error("failure"), { code: "4" });
      // parent must exist (mirror real sftp)
      const parent = p.includes("/") ? p.slice(0, p.lastIndexOf("/")) : "";
      if (!dirs.has(parent || "/")) throw new Error("no such file");
      dirs.add(p);
    },
    async writeFile(p: string, data: Uint8Array) {
      files.set(p, data);
    },
    end() { session.ends++; },
  };
  return session;
}

const cfg: SftpConfig = { host: "nas.local", username: "artist", remoteDir: "gutterpen" };

describe("sftp logic (fake session)", () => {
  it("mkdirp creates nested dirs and tolerates existing", async () => {
    const s = fakeSession();
    await sftpMkdirp(s, "gutterpen/books");
    expect(s.dirs.has("gutterpen")).toBe(true);
    expect(s.dirs.has("gutterpen/books")).toBe(true);
    await sftpMkdirp(s, "gutterpen/books"); // idempotent
    expect(s.dirs.has("gutterpen/books")).toBe(true);
  });
  it("mkdirp handles absolute dirs", async () => {
    const s = fakeSession();
    s.dirs.add("");
    await sftpMkdirp(s, "/home/artist/gp");
    expect(s.dirs.has("/home/artist")).toBe(true);
    expect(s.dirs.has("/home/artist/gp")).toBe(true);
  });
  it("non-existence errors propagate", async () => {
    // a session whose mkdir fails with a real (non-exists) error
    const broken: SftpSession = {
      mkdir: async () => { throw new Error("permission denied"); },
      writeFile: async () => {},
      end: () => {},
    };
    await expect(sftpMkdirp(broken, "a/b")).rejects.toThrow(/permission denied/);
  });
  it("isExistsError recognizes ssh2 mkdir-on-existing", () => {
    expect(isExistsError(Object.assign(new Error("failure"), { code: "4" }))).toBe(true);
    expect(isExistsError(new Error("directory exists"))).toBe(true);
    expect(isExistsError(new Error("permission denied"))).toBe(false);
  });
  it("joinRemote normalizes trailing slashes", () => {
    expect(joinRemote("gutterpen/", "x.cbz")).toBe("gutterpen/x.cbz");
    expect(joinRemote("/a/b", "x.pdf")).toBe("/a/b/x.pdf");
  });
  it("sftpTest creates the dir, reports, and closes the session", async () => {
    const s = fakeSession();
    const msg = await sftpTest(cfg, async () => s);
    expect(msg).toContain("nas.local");
    expect(msg).toContain("gutterpen");
    expect(s.dirs.has("gutterpen")).toBe(true);
    expect(s.ends).toBe(1);
  });
  it("sftpTest surfaces connector errors", async () => {
    await expect(sftpTest(cfg, async () => { throw new Error("ECONNREFUSED"); }))
      .rejects.toThrow(/ECONNREFUSED/);
  });
  it("sftpWrite writes into the target dir and closes", async () => {
    const s = fakeSession();
    const bytes = new Uint8Array([1, 2, 3]);
    const written = await sftpWrite(cfg, "comic.cbz", bytes, async () => s);
    expect(written).toBe("gutterpen/comic.cbz");
    expect(s.files.get("gutterpen/comic.cbz")).toEqual(bytes);
    expect(s.ends).toBe(1);
  });
});

describe("SEC-02/03 remote names + TOFU host keys", () => {
  it("sftpWrite rejects names that escape the target dir", async () => {
    const s = fakeSession();
    await expect(sftpWrite(cfg, "../escape.cbz", new Uint8Array(1), async () => s))
      .rejects.toThrow(/unsafe remote file name/);
    await expect(sftpWrite(cfg, "a/b.cbz", new Uint8Array(1), async () => s))
      .rejects.toThrow(/unsafe remote file name/);
    await expect(sftpWrite(cfg, "a\\b.cbz", new Uint8Array(1), async () => s))
      .rejects.toThrow(/unsafe remote file name/);
    await expect(sftpWrite(cfg, "ok.cbz", new Uint8Array(1), async () => s)).resolves.toBeDefined();
  });
  it("TOFU records on first connect, matches on reconnect, rejects changes", () => {
    const store = memHosts();
    const keyA = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFAkeyA";
    const keyB = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKeyBdiff";
    const first = verifyHostKeyPinned(store, "nas.local:22", keyA);
    expect(first.ok).toBe(true);
    expect(store.get("nas.local:22")).toBe(hostKeyFingerprint(keyA));
    const again = verifyHostKeyPinned(store, "nas.local:22", keyA);
    expect(again.ok).toBe(true);
    const swap = verifyHostKeyPinned(store, "nas.local:22", keyB);
    expect(swap.ok).toBe(false);
    expect(swap.reason).toMatch(/MITM|changed/);
  });
  it("a configured fingerprint overrides TOFU and must match", () => {
    const store = memHosts();
    const keyA = "keyA";
    const pin = hostKeyFingerprint(keyA);
    expect(verifyHostKeyPinned(store, "h:22", keyA, pin).ok).toBe(true);
    const bad = verifyHostKeyPinned(store, "h:22", "keyB", pin);
    expect(bad.ok).toBe(false);
    expect(bad.reason).toMatch(/does not match/);
  });
});

describe("SEC-03 known-hosts file persistence", () => {
  it("a fresh store over the same file sees the recorded fingerprint", () => {
    const { store, file, cleanup } = fileHosts();
    try {
      verifyHostKeyPinned(store, "nas.local:22", "keyA");
      const store2 = makeFileKnownHosts(file); // simulates an app restart
      expect(store2.get("nas.local:22")).toBe(hostKeyFingerprint("keyA"));
      const swap = verifyHostKeyPinned(store2, "nas.local:22", "keyB");
      expect(swap.ok).toBe(false);
    } finally { cleanup(); }
  });
  it("defaultKnownHosts never touches a predictable /tmp file", () => {
    // no setKnownHostsPath() in this process: the fallback is in-memory
    const store = defaultKnownHosts();
    expect(store.get("h:22")).toBeUndefined();
    store.set("h:22", "SHA256:x");
    expect(existsSync(path.join(tmpdir(), "gpen-known-hosts.json"))).toBe(false);
    expect(defaultKnownHosts()).toBe(store); // process-scoped singleton
  });
});
