#!/bin/sh
# Headless Joplin client: syncs Phil's notes from Joplin Server and serves the Joplin
# Data API (the "Web Clipper" API) on 127.0.0.1:41184 inside this pod only, so Claude can
# read and write notes via `kubectl exec`. Same pattern as jspiers/headless-joplin:
# `joplin config --import`, a sync + decrypt loop, and `joplin server start`.
#
# Flux substitution is DISABLED for the ConfigMap holding this file, so shell variables
# with braces are safe here.
set -eu

export HOME=/data
PREFIX=/data/npm
VERSION="${JOPLIN_CLI_VERSION:?}"
INTERVAL="${JOPLIN_SYNC_INTERVAL:-300}"

# Install the pinned Joplin terminal app onto the volume once per Joplin AND Node version.
# Joplin ships native modules (sqlite3, sharp, keytar) built for one Node ABI, so a Node
# image bump alone must reinstall, or the old build fails to load.
MARKER="$VERSION node$(node --version)"
if [ "$(cat "$PREFIX/.installed" 2>/dev/null || true)" != "$MARKER" ]; then
  echo "installing joplin $MARKER"
  rm -rf "$PREFIX"
  npm install -g --prefix "$PREFIX" --no-fund --no-audit --loglevel=error "joplin@$VERSION"
  echo "$MARKER" > "$PREFIX/.installed"
fi
export PATH="$PREFIX/bin:$PATH"

# Settings come from env (joplin-cli-secret). Built with node so that passwords containing
# shell or JSON special characters survive untouched; the file never leaves /tmp.
CFG=/tmp/joplin-config.json
node -e '
const e = process.env;
const cfg = {
  "sync.target": 9,                                  // Joplin Server
  "sync.9.path": e.JOPLIN_URL,
  "sync.9.username": e.JOPLIN_SYNC_USERNAME,         // application id (acts as the email)
  "sync.9.password": e.JOPLIN_SYNC_PASSWORD,         // application password
  "sync.interval": 0,                                // syncing is driven by the loop below
  "api.token": e.JOPLIN_API_TOKEN,
  "encryption.masterPassword": e.JOPLIN_E2EE_PASSWORD,
};
require("fs").writeFileSync(process.argv[1], JSON.stringify(cfg), { mode: 0o600 });
' "$CFG"
joplin config --import < "$CFG" > /dev/null
rm -f "$CFG"
joplin version

# Sync + decrypt loop. Runs beside the API server, as headless-joplin does.
(
  while true; do
    joplin sync 2>&1 | sed 's/^/sync: /' || true
    joplin e2ee decrypt 2>&1 | sed 's/^/decrypt: /' || true
    date +"%T next sync in ${INTERVAL}s"
    sleep "$INTERVAL"
  done
) &

exec joplin server start
