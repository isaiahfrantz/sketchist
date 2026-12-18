# Storage setup & troubleshooting

How Sketchist's storage systems connect, and what to do when one fails.
(`DESIGN.md` §5.1 is the design source of truth. This guide covers the current
Flutter + Rust app — the browser-era version of this doc died with the TS app.)

## Where things live

- **Library** (local): under `~/.local/share/sketchist/` — `library/index.json`
  (book metadata), `books/<id>/book.json`, `docs/<docId>/tiles/<tx>,<ty>.png`
  (raster tiles), `docs/<docId>/history.json` (persisted undo/redo tile diffs).
  Layout details: `docs/format-v0.md`.
- **Config & credentials**: `~/.config/sketchist/` (XDG) — `config.json` (library
  pointer), `providers.json` (endpoint credentials, **0600**, atomic tmp+rename
  writes), `settings.json` (shortcuts etc.). A legacy `~/.config/gutterpen/`
  directory is migrated automatically on first run (credentials and 0600 perms
  preserved; the old dir is left intact as a backup).
- **Remote sync root**: `.books/<bookId>/` on the provider — SHA-256 manifest per
  copy; conflict backups go to `copies/<copyId>/`.
- Provider credentials are **never synced**: an `is_sync_excluded` denylist keeps
  secret/internal paths out of `sync_two_way`.

## Provider setup (StorageDialog)

Open **Storage** from the bookshelf. Each provider kind supports **multiple named
endpoints** (unique, case-insensitive names); **Test** verifies the connection
before saving; endpoints can be Synced or Deleted individually. Import/export
dialogs pick a destination by exact endpoint id. All three dialogs show live
progress indicators and a collapsible activity trace.

### Local disk

The default library root — any folder. (The browser-era OPFS / File-System-Access
routes died with the web app.)

### WebDAV (Nextcloud, Koofr, NAS, …)

Enter the server URL, username, password. `dav://` / `davs://` are normalized to
`http://` / `https://`; private-LAN hosts are accepted; non-loopback requires
https by default. **Test connection** probes write access (`PROPFIND Depth: 1` +
`PUT`/`DELETE`) and lists discovered writable subfolders when `/` is read-only.

Server-side behavior the client handles (hardened 2026-12-10→12):

- **MKCOL 403/409** on existing folders → treated as OK after a `PROPFIND Depth: 0`
  check; MKCOL is sent canonical (no trailing slash).
- **Apache `mod_dav` 301 → `<dir>/`** on MKCOL when the directory already exists →
  proceeds straight to PUT (repeated exports/syncs to the same folder work).
- Path-only `<*:href>` parsing (case/namespace-insensitive), percent-decoding,
  2xx-gated PROPFIND, visited+depth loop guard, visited-host scoping for NAS
  shared roots.
- Shared reqwest client with connect/read timeouts + a 32 MB response cap; the
  store mutex is released before network I/O.

No CORS or mixed-content concerns — the app talks HTTP natively (no browser).
Untrusted TLS certificates (self-signed NAS) must be installed in the OS trust
store; the client does not bypass verification.

### Google Drive

The Rust provider takes a **Google Drive API access token** (paste it into the
endpoint form) — the full in-app OAuth consent flow is deferred
(`rust/sketchist-storage/src/providers.rs`). Drive v3 maps store paths to flat
file names (`/` → `~`), with folder validation, `nextPageToken` pagination, and
segment-boundary/`~`-escaping handled.

- **No-API-key route**: run Google Drive for Desktop (or rclone/Syncthing) and put
  the library (or a book export folder) inside the synced folder — Sketchist only
  ever sees a local folder.

### iCloud

Capability-probed (iOS only) — ships with M6; not functional on desktop yet.

### SFTP

Endpoint URL `sftp://host[:port][/path]` (bare `host[:port]` works; port 22
default; any `user@` in the URL is ignored — the User/Password fields win),
plus username and password. The optional path scopes every sync under it.
Transport is pure-Rust SSH (`russh` + `russh-sftp`, password auth) — no C
toolchain anywhere. **Test connection** authenticates and creates the target
directory, so a passing test proves credentials and write access.

Known limits (documented in `providers.rs`): host keys use **known-hosts
TOFU** (SEC-TOFU-01) — the first connection to a host pins its SHA-256
fingerprint in `<config dir>/sftp_known_hosts` (mode 0600); a later key
change aborts with a pinned-vs-got diff and remediation hint (delete the
stale `host:port` line only when the change is legitimate). A confirm
dialog in the app UI is still a follow-up. Each operation opens a fresh
session (fine at comic-library volumes; a long-lived session is a later
optimization).

## Book sync (`.books/`)

Designate a sync location in StorageDialog, then use **Sync books** on the
bookshelf (`BookSyncDialog`): push/pull per book, **pull as new local book**,
**offload** (move a book off-device keeping a remote copy), multiple copies
(primary + named backups), and selective remote-copy deletion. The manifest is a
pure-Rust FIPS 180-4 SHA-256 over `.books/<bookId>/`; conflicts are backed up to
`copies/<copyId>/` rather than overwritten. The editor also has
**Page → Copy pages…** for copying pages between local books. `sync_two_way`
fails fast on connectivity/auth errors, skips redundant GETs, and fast-uploads
single-file exports. **Import from endpoint** on the bookshelf pulls books back
onto this device.

## Export destinations

The export dialog writes into the library's `exports/` folder and can target a
configured endpoint (exact endpoint id); sync errors are surfaced. **Email** is
disabled with a tooltip + manual-export hint on platforms where `share_plus`
file sharing is unimplemented (Linux/web). After any export, a folder icon opens
the enclosing local `exports/` folder or the remote provider URL.

## Troubleshooting

- **"Google Drive needs an access token"** → paste a valid Drive API token; the
  consent flow is deferred (see above).
- **WebDAV 401** → check username/password; Basic auth is sent with the
  `Basic ` scheme (fixed 2026-12-10).
- **Sync/export hangs** → fixed 2026-12-12 (`strip_base` for root LAN URLs,
  fail-fast on connectivity/auth, single-file fast-upload). For diagnostics set
  `SKETCHIST_DEBUG_REMOTE=1` (or legacy `GPEN_DEBUG_REMOTE=1`): release builds
  are otherwise silent; you get `[sketchist-remote]` stderr logs + HTTP traces.
- **Read-only provider path** → the Test probe lists writable subfolders; point
  the endpoint at one of them.
- **Repeated exports to the same folder fail** → the Apache `mod_dav` 301-on-MKCOL
  case is fixed (2026-12-12); update the app if you see it.
- Traces: StorageDialog / Import / Export dialogs show live progress + a
  collapsible trace box; non-2xx responses include sanitized body snippets.