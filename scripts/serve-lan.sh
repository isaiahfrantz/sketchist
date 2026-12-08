#!/usr/bin/env bash
# Serve the GutterPen web app so it can be tested from other devices on the
# LAN (iPad / Android tablets / phones). Binds 0.0.0.0 and prints the URL to
# type into the device.
#
# Usage:
#   scripts/serve-lan.sh              dev server with HMR   (default port 5173)
#   scripts/serve-lan.sh --preview    production build + vite preview (4173)
#   scripts/serve-lan.sh --port 8080  any port
#
# Plain http on a LAN IP is not a secure context, so:
#   - OPFS is unavailable -> persistence falls back to IndexedDB (still
#     survives reloads; e2e/idb-fallback.mjs locks this in)
#   - "real folder" storage (File System Access) is unavailable
#   - Google OAuth redirect origins must include this http origin
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MODE=dev
PORT=""
while [ $# -gt 0 ]; do
  case "$1" in
    --preview) MODE=preview ;;
    --port) PORT="${2:?--port needs a value}"; shift ;;
    --port=*) PORT="${1#--port=}" ;;
    -h | --help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

if [ -z "$PORT" ]; then
  if [ "$MODE" = preview ]; then PORT=4173; else PORT=5173; fi
fi

# step off a busy port (vite dev would otherwise silently increment)
while (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; do
  exec 3>&- 3<&- || true
  PORT=$((PORT + 1))
done

lan_ip() {
  local ip=""
  ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
  if [ -z "$ip" ]; then
    ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i < NF; i++) if ($i == "src") { print $(i + 1); exit }}')"
  fi
  echo "${ip:-<this-machine-ip>}"
}

if [ "$MODE" = preview ]; then
  echo "building apps/web (production)…"
  pnpm --filter web build
fi

IP="$(lan_ip)"
VITE="$ROOT/apps/web/node_modules/.bin/vite"
cat <<EOF

  GutterPen web app — LAN test server ($MODE, port $PORT)

    this machine : http://localhost:$PORT/
    other devices: http://$IP:$PORT/   <- type this into the iPad/Android

  notes
    - plain http is not a secure context: persistence uses the IndexedDB
      fallback (survives reloads); "real folder" storage is unavailable
    - device can't connect? allow the port through the firewall, e.g.
        sudo ufw allow $PORT/tcp
    - Ctrl-C stops the server

EOF

cd "$ROOT/apps/web"  # vite resolves root/config from cwd
# direct vite bin: pnpm's arg forwarding mangles a leading `--`
if [ "$MODE" = preview ]; then
  exec "$VITE" preview --host 0.0.0.0 --port "$PORT" --strictPort
else
  exec "$VITE" --host 0.0.0.0 --port "$PORT"
fi