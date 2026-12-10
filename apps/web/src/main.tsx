/** App root: hash router (#/ bookshelf, #/storage, #/b/<bookId> editor) + shared store. */
import { useCallback, useEffect, useState } from "react";
import { createRoot } from "react-dom/client";
import { parseDriveTokenFromHash, type PageStore } from "@gutterpen/engine";
import { createStore, PngCodec } from "./lib/store";
import { initRotation } from "./lib/orientation";
import { BookEditor } from "./lib/editor";
import { Bookshelf } from "./ui/Bookshelf";
import { Editor } from "./ui/Editor";
import { StoragePage } from "./ui/StoragePage";
import { SettingsPage } from "./ui/SettingsPage";

function routeFromHash(): string {
  const h = location.hash.replace(/^#\/?/, "");
  // strip the query string — e.g. #/settings?book=<id> (user batch 2026-12-08)
  return h.split("?")[0];
}

function App({ store }: { store: PageStore }) {
  const [route, setRoute] = useState(routeFromHash());
  const [editor, setEditor] = useState<BookEditor | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [tick, setTick] = useState(0);
  const codec = new PngCodec();

  useEffect(() => {
    const on = () => setRoute(routeFromHash());
    addEventListener("hashchange", on);
    return () => removeEventListener("hashchange", on);
  }, []);

  // open/close the editor for the current route
  useEffect(() => {
    let dead = false;
    const m = route.match(/^b\/(.+)$/);
    if (!m) { setEditor(null); return; }
    setError(null);
    BookEditor.open(m[1], store, codec, {})
      .then((ed) => { if (!dead) setEditor(ed); })
      .catch((e) => { if (!dead) setError(String(e?.message ?? e)); });
    return () => { dead = true; };
  }, [route, store]);

  const open = useCallback((id: string) => { location.hash = `/b/${id}`; }, []);
  const exit = useCallback(() => { setTick((t) => t + 1); location.hash = "/"; }, []);

  if (error) {
    return <div id="shelf"><h1>Error</h1><div className="sub">{error}</div>
      <button onClick={() => { location.hash = "/"; }}>Back to library</button></div>;
  }
  const m = route.match(/^b\/(.+)$/);
  if (m) {
    return editor ? <Editor editor={editor} onExit={exit} />
      : <div id="shelf"><div className="sub">opening…</div></div>;
  }
  if (route === "storage") {
    return <StoragePage store={store} onBack={() => { location.hash = "/"; }} />;
  }
  if (route === "settings") {
    return <SettingsPage store={store} onBack={() => { location.hash = "/"; }} />;
  }
  return <Bookshelf store={store} tick={tick} onOpen={open} />;
}

// ---------- Google Drive OAuth popup callback ----------
// The popup lands back on this origin with the token in the fragment; hand it
// to the opener (the storage page) and don't mount the app in the popup.
const isGdrivePopup = (() => {
  const params = new URLSearchParams(location.search);
  if (!params.has("gdrive-callback") || !window.opener) return false;
  // SEC-05: the fragment's state must match the nonce we put in the redirect
  const tok = parseDriveTokenFromHash(location.hash, params.get("gdrive-state") ?? undefined);
  if (tok) {
    const state = new URLSearchParams(location.hash.slice(1)).get("state") ?? undefined;
    window.opener.postMessage(
      { type: "gdrive-token", cfgId: params.get("gdrive-callback"), accessToken: tok.accessToken, state },
      location.origin,
    );
  }
  history.replaceState(null, "", location.pathname);
  document.body.innerHTML =
    '<div style="padding:40px;font-family:monospace;color:#d7dce3">Connected to GutterPen — you can close this window.</div>';
  return true;
})();

if (!isGdrivePopup) {
  initRotation();
  const store = await createStore();
  // e2e hook: which persistence backend won (opfs | idb | memory)
  (window as { __gpenStoreInfo?: { id: string } }).__gpenStoreInfo = { id: store.id };
  createRoot(document.getElementById("root")!).render(<App store={store} />);
}
