import { describe, expect, it } from "vitest";
import { isSameOrigin, validateDavFetchRequest } from "../src/netguard";

describe("SEC-02 origin + dav-fetch validation (pure helpers)", () => {
  it("isSameOrigin rejects prefix-lookalike origins", () => {
    expect(isSameOrigin("http://localhost:5174/app", "http://localhost:5174")).toBe(true);
    expect(isSameOrigin("http://localhost:5174.evil.com/", "http://localhost:5174")).toBe(false);
    expect(isSameOrigin("http://127.0.0.1:51749/", "http://127.0.0.1:5174")).toBe(false);
    expect(isSameOrigin("not a url", "http://localhost:5174")).toBe(false);
    expect(isSameOrigin("", "http://localhost:5174")).toBe(false);
  });
  it("validateDavFetchRequest allows http(s)+DAV methods only", () => {
    expect(validateDavFetchRequest({ url: "https://dav.example/a.cbz", method: "PUT" })).toBeNull();
    expect(validateDavFetchRequest({ url: "http://dav.example/x", method: "propfind" })).toBeNull();
    expect(validateDavFetchRequest({ url: "file:///etc/passwd", method: "GET" })).toMatch(/http\(s\)/);
    expect(validateDavFetchRequest({ url: "javascript:alert(1)", method: "GET" })).toMatch(/http\(s\)/);
    expect(validateDavFetchRequest({ url: "https://dav.example/x", method: "POST" })).toMatch(/not allowed/);
    expect(validateDavFetchRequest({ url: "https://dav.example/x", method: "FETCH" })).toMatch(/not allowed/);
  });
});