# Storage setup & troubleshooting

How GutterPen's storage systems connect, and what to do when one fails.
(`DESIGN.md` §5.1 is the design source of truth.)

## Local disk

- **Browser storage (OPFS)** — default; lives inside the browser's own storage
  area. Nothing to configure.
- **Real folder** — File System Access API (Chromium/Edge desktop only). The
  folder handle is persisted; the browser may ask you to re-grant permission
  after a while ("choose the folder again" in the status line).
- **Desktop app** — the export dialog's **Save to disk…** uses a native
  Save-as… dialog and writes through the Electron main process: any folder you
  like, no browser sandbox in the way. (Browser builds cannot open native
  dialogs — that is the sandbox, not a bug.)
- **Cloud sync without any API key** — install Google Drive for Desktop (or
  rclone / Syncthing / Dropbox), let it create a local folder, then add a
  **Local disk → real folder** storage pointing at that folder. The provider's
  own client does the syncing; GutterPen never talks to Google at all.

## WebDAV (Nextcloud, Koofr, NAS, …)

Enter the server URL (e.g.
`https://cloud.example.com/remote.php/dav/files/user/`), username and password,
then **Test connection** (creates the target directory, default `gutterpen`).

### "Cannot reach server …" / connection fails in the browser only

A web page may only talk to your server if the server answers the browser's
**CORS preflight**. `PROPFIND`/`PUT` with an `Authorization` header are not
"simple" requests, so the browser sends an `OPTIONS` first and the server must
reply with `Access-Control-Allow-Origin` (matching your GutterPen origin),
`Access-Control-Allow-Methods` (including `PROPFIND, MKCOL, PUT, DELETE`) and
`Access-Control-Allow-Headers` (including `Authorization, Depth,
Content-Type`). Native WebDAV clients ignore CORS — which is exactly why the
server can work everywhere else but not in a browser tab.

- **Desktop app**: no server changes needed — the shell proxies WebDAV through
  its main process (Node fetch), which is not CORS-bound.
- **Browser**: enable CORS on the server, e.g. nginx:

  ```nginx
  add_header Access-Control-Allow-Origin  "$http_origin" always;
  add_header Access-Control-Allow-Methods "GET,PUT,PROPFIND,PROPPATCH,MKCOL,COPY,MOVE,DELETE,OPTIONS" always;
  add_header Access-Control-Allow-Headers "Authorization,Depth,Content-Type,Destination,Overwrite" always;
  if ($request_method = OPTIONS) { return 204; }
  ```

  Apache: equivalent `mod_headers` lines. Nextcloud: set
  `cors.allowed-domains` in `config.php` to your GutterPen origin.

Other causes of "cannot reach server":

- **Mixed content** — an `https://` page cannot talk to an `http://` server.
  Put TLS on the WebDAV server (or serve GutterPen over http locally).
- **Untrusted TLS certificate** — self-signed NAS certs must be installed in
  the OS/browser trust store first; browsers refuse them silently otherwise.
- **Wrong URL shape** — point at the DAV root (for Nextcloud usually
  `…/remote.php/dav/files/<user>/`), not the web UI root.
- The error message now names these causes explicitly; the storage page's
  "Connection fails in the browser? Server CORS help" panel has the snippets.

## Google Drive

Two supported routes:

1. **OAuth (API route)** — add a Google Drive storage, click **Connect Google
   account**, approve. Scope is `drive.file`: GutterPen only ever sees the
   files it created. Two sub-cases:
   - *Bundled client ID*: if the build was made with
     `VITE_GDRIVE_CLIENT_ID` set, no setup is needed at all — the form says so
     and you just Connect. (App authors: create an OAuth **Web application**
     client once in Google Cloud Console, authorize your origin(s); client IDs
     are not secrets. Build with the env var set.)
   - *Bring your own*: paste a client ID you created (Web application type,
     this site's origin in "Authorized JavaScript origins").
2. **No API at all** — Google Drive for Desktop (or rclone/Syncthing) + a
   **Local disk → real folder** storage pointed at your Drive folder (see
   above). The sync happens in Google's client; GutterPen only sees a folder.

Why not an in-app browser around the Drive web page? Google blocks embedding
its pages (X-Frame-Options / CSP), a web page cannot host an in-app browser at
all, and automating Drive's UI would violate Google's terms and break on every
release. The two routes above are the supported ones.

## SFTP (desktop app only)

Host/port/username/password; the target directory is created during
**Test connection**. Implemented in the Electron main process (Node `ssh2`).

## Backups

**Full backup** zips the library (books, pages, docs — *not* storage configs,
so secrets never leave the machine) and can download, email/share, or write to
any configured system.