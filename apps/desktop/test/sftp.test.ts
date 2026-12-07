import { describe, expect, it } from "vitest";
import {
  sftpMkdirp, sftpTest, sftpWrite, isExistsError, joinRemote,
  type SftpSession, type SftpConfig,
} from "../src/sftp";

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
