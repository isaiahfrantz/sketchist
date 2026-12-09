/**
 * Storage setup page (#/storage): add as many storage systems as you want.
 * Platform-appropriate kinds (local disk default, WebDAV, Google Drive;
 * iCloud only on iOS). External systems ask for the target directory
 * (default "gutterpen"), test the connection and create it. Full backups
 * go to a chosen system, get emailed as a zip, or download.
 */
import { useCallback, useEffect, useState } from "react";
import {
  StorageConfigStore, defaultStorageConfig,
  type PageStore, type StorageConfig,
} from "@gutterpen/engine";
import {
  availableKinds, listTargets, makeTarget, platformInfo, pickLocalFolder,
  saveDriveToken, openDriveConnect, consumeDriveState, backupBytes, driveClientId, bundledDriveClientId,
  type StorageTarget,
} from "../lib/storages";
import { downloadBytes, safeFileName } from "../lib/exporter";

const KIND_LABEL: Record<StorageConfig["kind"], string> = {
  local: "Local disk", webdav: "WebDAV", gdrive: "Google Drive", icloud: "iCloud Drive",
  sftp: "SFTP (NAS)",
};

export function StoragePage({ store, onBack }: { store: PageStore; onBack(): void }) {
  const [configs, setConfigs] = useState<StorageConfig[]>([]);
  const [targets, setTargets] = useState<StorageTarget[]>([]);
  const [adding, setAdding] = useState<StorageConfig | null>(null);
  const [status, setStatus] = useState("");
  const [backupDest, setBackupDest] = useState("download");
  const { isIOS, supportsFolderPicker } = platformInfo();

  const refresh = useCallback(async () => {
    const cfgs = await new StorageConfigStore(store).list();
    setConfigs(cfgs);
    setTargets(await listTargets(store));
  }, [store]);
  useEffect(() => { void refresh(); }, [refresh]);

  // Google OAuth popup posts the token back here
  useEffect(() => {
    const onMsg = (e: MessageEvent) => {
      if (e.origin !== location.origin) return;
      const d = e.data as { type?: string; cfgId?: string; accessToken?: string; state?: string };
      if (d?.type === "gdrive-token" && d.cfgId && d.accessToken) {
        // SEC-05: CSRF — the popup's state must match the nonce we issued
        if (!consumeDriveState(d.cfgId, d.state)) return;
        saveDriveToken(d.cfgId, d.accessToken);
        setStatus("Google account connected");
        void refresh();
      }
    };
    addEventListener("message", onMsg);
    return () => removeEventListener("message", onMsg);
  }, [refresh]);

  const saveConfig = async (cfg: StorageConfig) => {
    await new StorageConfigStore(store).save(cfg);
    setAdding(null);
    setStatus(`saved "${cfg.name || KIND_LABEL[cfg.kind]}"`);
    await refresh();
  };
  const removeConfig = async (id: string) => {
    if (!confirm("Remove this storage system? Files already exported stay where they are.")) return;
    await new StorageConfigStore(store).remove(id);
    await refresh();
  };
  const testTarget = async (t: StorageTarget) => {
    try {
      const msg = await t.test();
      setStatus(msg);
      await refresh();
    } catch (e) {
      setStatus(`test failed: ${String((e as Error)?.message ?? e)}`);
    }
  };
  const runBackup = async (dest: string) => {
    try {
      setStatus("backing up…");
      const zip = await backupBytes(store);
      const name = `${safeFileName("gutterpen")}-backup-${new Date().toISOString().slice(0, 10)}.zip`;
      if (dest === "download") {
        downloadBytes(zip, name, "application/zip");
      } else {
        const t = targets.find((x) => x.cfg.id === dest);
        if (!t) throw new Error("storage system not found");
        await t.writeFile(name, zip, "application/zip");
      }
      setStatus("backup complete");
    } catch (e) {
      setStatus(`backup failed: ${String((e as Error)?.message ?? e)}`);
    }
  };
  const shareBackup = async () => {
    try {
      setStatus("zipping…");
      const zip = await backupBytes(store);
      const name = "gutterpen-backup.zip";
      const file = new File([zip.slice() as BlobPart], name, { type: "application/zip" });
      const nav = navigator as Navigator & { canShare?: (d: unknown) => boolean };
      if (nav.canShare?.({ files: [file] })) {
        await nav.share({ files: [file], title: "GutterPen backup" });
        setStatus("backup shared");
      } else {
        downloadBytes(zip, name, "application/zip");
        setStatus("share not supported here — backup downloaded (attach it to an email)");
      }
    } catch (e) {
      setStatus(`share failed: ${String((e as Error)?.message ?? e)}`);
    }
  };

  return (
    <div id="shelf">
      <h1>Storage</h1>
      <div className="sub">where books and backups go — local disk is the default</div>
      <div className="row" style={{ marginBottom: 14 }}>
        <button onClick={onBack}>← Library</button>
        <button data-add-storage onClick={() => setAdding(defaultStorageConfig(availableKinds()[0]))}>＋ Add storage…</button>
        <span id="status">{status}</span>
      </div>

      <h3 style={{ color: "#7d8694", textTransform: "uppercase", fontSize: 11 }}>Configured systems</h3>
      {configs.length === 0 && <div className="sub">none yet — the app keeps everything in local browser storage by default</div>}
      {configs.map((cfg) => {
        const t = targets.find((x) => x.cfg.id === cfg.id);
        return (
          <div key={cfg.id} className="book" style={{ minHeight: 0, marginBottom: 8, cursor: "default" }} data-storage-id={cfg.id}>
            <button className="del" onClick={() => void removeConfig(cfg.id)} title="Remove" aria-label={`Remove ${cfg.name || KIND_LABEL[cfg.kind]}`}>✕</button>
            <div style={{ fontWeight: "bold" }}>{cfg.name || KIND_LABEL[cfg.kind]}
              <span style={{ color: "#7d8694", fontWeight: "normal" }}> · {KIND_LABEL[cfg.kind]}
                {cfg.kind !== "local" && cfg.dir ? ` · /${cfg.dir}/` : ""}</span>
            </div>
            <div className="meta" style={{ color: t?.ready === false ? "#c97" : "#7d8694" }}>
              {t ? (t.readyNote ?? (t.ready ? "ready" : "not configured")) : ""}
            </div>
            <div className="row" style={{ marginTop: 6 }}>
              <button data-test-storage={cfg.id} onClick={() => t && void testTarget(t)}>Test connection</button>
              {cfg.kind === "gdrive" && driveClientId(cfg) && (
                <button onClick={() => openDriveConnect(cfg.id, driveClientId(cfg))}>Connect Google account</button>
              )}
            </div>
          </div>
        );
      })}

      <h3 style={{ color: "#7d8694", textTransform: "uppercase", fontSize: 11, marginTop: 18 }}>Full backup</h3>
      <div className="row" style={{ flexWrap: "wrap" }}>
        <label>to
          <select data-backup-dest value={backupDest} onChange={(e) => setBackupDest(e.target.value)}>
            <option value="download">Download (zip)</option>
            {targets.filter((t) => t.ready).map((t) => (
              <option key={t.cfg.id} value={t.cfg.id}>{t.label}</option>
            ))}
          </select>
        </label>
        <button data-backup-now onClick={() => void runBackup(backupDest)}>Back up now</button>
        <button data-backup-share onClick={() => void shareBackup()}>Email / share as zip</button>
        <button onClick={() => { location.hash = "/"; }}>…or add a storage system first ↗</button>
      </div>

      {adding && (
        <AddStorageModal
          kinds={availableKinds()}
          cfg={adding}
          supportsFolderPicker={supportsFolderPicker}
          isIOS={isIOS}
          onCancel={() => setAdding(null)}
          onSave={(cfg) => void saveConfig(cfg)}
          onStatus={setStatus}
        />
      )}
    </div>
  );
}

const KIND_LABEL2 = KIND_LABEL;

function AddStorageModal({ kinds, cfg, supportsFolderPicker, isIOS, onCancel, onSave, onStatus }: {
  kinds: StorageConfig["kind"][];
  cfg: StorageConfig;
  supportsFolderPicker: boolean;
  isIOS: boolean;
  onCancel(): void;
  onSave(cfg: StorageConfig): void;
  onStatus(s: string): void;
}) {
  const [draft, setDraft] = useState<StorageConfig>(cfg);
  const [testing, setTesting] = useState(false);
  const [testMsg, setTestMsg] = useState("");
  const kind = draft.kind;
  const set = (patch: Partial<StorageConfig>) => setDraft((d) => ({ ...d, ...patch }));
  const setCfg = (key: string, value: string) =>
    setDraft((d) => ({ ...d, config: { ...d.config, [key]: value } }));

  // Escape closes the modal (consistent with the app's other dialogs)
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => { if (e.key === "Escape") onCancel(); };
    addEventListener("keydown", onKey);
    return () => removeEventListener("keydown", onKey);
  }, [onCancel]);

  const testConnection = async () => {
    setTesting(true);
    setTestMsg("");
    try {
      // local folder mode: pick the folder now (user gesture) — that IS the test
      if (kind === "local" && draft.config.mode === "folder") {
        const h = await pickLocalFolder(draft.id);
        setCfg("folderName", h.name);
        setTestMsg(`folder ready: ${h.name}`);
        onStatus(`local folder: ${h.name}`);
        setTesting(false);
        return;
      }
      const t = makeTarget(draft, undefined as never); // no app store needed for external kinds
      const msg = await t.test();
      setTestMsg(msg);
      onStatus(msg);
    } catch (e) {
      const msg = String((e as Error)?.message ?? e);
      setTestMsg(msg);
      onStatus(`test failed: ${msg}`);
    }
    setTesting(false);
  };

  const canSave = kind === "local"
    ? (draft.config.mode !== "folder" || !!draft.config.folderName)
    : !!draft.name.trim()
      && (kind !== "webdav" || !!draft.config.baseUrl)
      && (kind !== "gdrive" || !!((draft.config.clientId ?? "").trim() || bundledDriveClientId))
      && (kind !== "sftp" || (!!draft.config.host && !!draft.config.username));

  return (
    <div className="modal-back" onClick={onCancel}>
      <div className="modal" role="dialog" aria-modal="true" aria-label="Add storage" onClick={(e) => e.stopPropagation()}>
        <h2>Add storage</h2>
        <div className="row" style={{ marginTop: 0, flexWrap: "wrap" }}>
          {kinds.map((k) => (
            <button key={k} className={kind === k ? "active" : ""} data-kind={k}
              onClick={() => set(defaultStorageConfig(k))}>{KIND_LABEL2[k]}</button>
          ))}
        </div>
        {kind === "icloud" && (
          <div className="sub" style={{ marginTop: 8 }}>
            iCloud Drive connects through the iOS document picker — it ships with the
            mobile build (M6). On this platform you can still save your setup.
          </div>
        )}
        <div className="row">
          <label style={{ flex: 1 }}>name
            <input type="text" value={draft.name} style={{ width: "100%" }}
              onChange={(e) => set({ name: e.target.value })} placeholder={KIND_LABEL2[kind]} />
          </label>
        </div>
        {kind === "webdav" && (
          <>
            <div className="row">
              <label style={{ flex: 1 }}>server URL
                <input type="text" data-dav-url value={draft.config.baseUrl ?? ""} style={{ width: "100%" }}
                  onChange={(e) => setCfg("baseUrl", e.target.value)} placeholder="https://cloud.example.com/remote.php/dav/files/user/" />
              </label>
            </div>
            <div className="row">
              <label>username
                <input type="text" data-dav-user value={draft.config.username ?? ""}
                  onChange={(e) => setCfg("username", e.target.value)} />
              </label>
              <label>password
                <input type="password" data-dav-pass value={draft.config.password ?? ""}
                  onChange={(e) => setCfg("password", e.target.value)} />
              </label>
            </div>
            <details style={{ marginTop: 6 }}>
              <summary style={{ cursor: "pointer", color: "#7d8694" }}>
                Connection fails in the browser? Server CORS help
              </summary>
              <div className="sub" style={{ marginTop: 4 }}>
                A web page may only talk to your WebDAV server if the server answers the
                browser's CORS preflight (PROPFIND/PUT + Authorization are not "simple"
                requests). Native WebDAV clients ignore CORS — that's why the server can
                work everywhere else but here. The desktop app proxies through its main
                process and needs no server changes. For browser use, allow this site's
                origin, e.g. nginx:
                <pre style={{ whiteSpace: "pre-wrap", background: "#14171c", padding: 6, borderRadius: 4 }}>
{`add_header Access-Control-Allow-Origin  "$http_origin" always;
add_header Access-Control-Allow-Methods "GET,PUT,PROPFIND,PROPPATCH,MKCOL,COPY,MOVE,DELETE,OPTIONS" always;
add_header Access-Control-Allow-Headers "Authorization,Depth,Content-Type,Destination,Overwrite" always;
if ($request_method = OPTIONS) { return 204; }`}
                </pre>
                Apache: <code>Header always set Access-Control-Allow-Origin "$1"</code> with
                a SetEnvIf, or <code>mod_headers</code> equivalents. Nextcloud: set
                <code> cors.allowed-domains</code> in config.php to your GutterPen origin.
                Also check: the page is https and the server is https (mixed content is
                blocked), and the server's TLS certificate is trusted (self-signed NAS
                certs must be installed in the OS/browser trust store first).
              </div>
            </details>
          </>
        )}
        {kind === "gdrive" && (bundledDriveClientId ? (
          <div className="sub" style={{ marginTop: 4 }}>
            A Google OAuth client ID is bundled with this build — save, then click
            "Connect Google account". No per-user setup needed.
          </div>
        ) : (
          <div className="row">
            <label style={{ flex: 1 }}>OAuth client ID
              <input type="text" data-gdrive-client value={draft.config.clientId ?? ""} style={{ width: "100%" }}
                onChange={(e) => setCfg("clientId", e.target.value)}
                placeholder="xxxx.apps.googleusercontent.com" />
            </label>
          </div>
        ))}
        {kind === "gdrive" && (
          <div className="sub" style={{ marginTop: 4 }}>
            Create an OAuth client (Web application) in Google Cloud Console, authorize
            this site's origin, then connect after saving. Scope: drive.file — GutterPen
            only sees files it creates.{isIOS ? " On iOS, a configured Google Drive can also be suggested automatically (M6)." : ""}
            {" "}No API key at all? Install Google Drive for Desktop (or rclone/Syncthing) and
            add a <b>Local folder</b> storage pointing at your Drive folder instead —
            Google's own sync client then keeps the app's folder in the cloud.
          </div>
        )}
        {kind === "sftp" && (
          <>
            <div className="row">
              <label style={{ flex: 1 }}>host
                <input type="text" data-sftp-host value={draft.config.host ?? ""} style={{ width: "100%" }}
                  onChange={(e) => setCfg("host", e.target.value)} placeholder="nas.local or 192.168.1.10" />
              </label>
              <label>port
                <input type="number" data-sftp-port value={draft.config.port ?? "22"}
                  onChange={(e) => setCfg("port", e.target.value)} />
              </label>
            </div>
            <div className="row">
              <label>username
                <input type="text" data-sftp-user value={draft.config.username ?? ""}
                  onChange={(e) => setCfg("username", e.target.value)} />
              </label>
              <label>password
                <input type="password" data-sftp-pass value={draft.config.password ?? ""}
                  onChange={(e) => setCfg("password", e.target.value)} />
              </label>
            </div>
            <div className="sub" style={{ marginTop: 4 }}>
              Desktop app only — connects to your NAS/server; the target directory is
              created during Test connection.
            </div>
          </>
        )}

        {kind === "local" && (
          <div className="row" style={{ flexWrap: "wrap" }}>
            <label><input type="radio" checked={draft.config.mode !== "folder"}
              onChange={() => set({ config: { ...draft.config, mode: "opfs" } })} /> browser storage (OPFS)</label>
            <label><input type="radio" checked={draft.config.mode === "folder"}
              onChange={() => set({ config: { ...draft.config, mode: "folder" } })} /> real folder
              {supportsFolderPicker ? " (Documents…)" : " (not supported on this browser)"}</label>
            {draft.config.mode === "folder" && draft.config.folderName && (
              <span className="sub">✓ {draft.config.folderName}</span>
            )}
          </div>
        )}
        {kind === "local" && (
          <div className="sub" style={{ marginTop: 4 }}>
            Cloud sync without any API key: install Google Drive for Desktop (or
            rclone / Syncthing / Dropbox), then choose <b>real folder</b> above and pick
            the provider's folder — the provider's own sync client keeps it in the cloud.
          </div>
        )}
        {kind !== "local" && (
          <div className="row">
            <label>directory to create
              <input type="text" data-storage-dir value={draft.dir}
                onChange={(e) => set({ dir: e.target.value })} />
            </label>
            <span className="sub">created + tested on connect (default: gutterpen)</span>
          </div>
        )}
        <div className="row spread">
          <span className="sub" data-test-msg>{testMsg}</span>
          <span className="row" style={{ marginTop: 0 }}>
            <button onClick={onCancel}>Cancel</button>
            {kind !== "local" && (
              <button data-test-connection disabled={testing || !canSave} onClick={() => void testConnection()}>
                {testing ? "Testing…" : "Test connection"}
              </button>
            )}
            <button className="active" data-save-storage disabled={!canSave} onClick={() => onSave(draft)}>Save</button>
          </span>
        </div>
      </div>
    </div>
  );
}
