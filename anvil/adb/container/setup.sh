#!/usr/bin/env bash
# Run INSIDE a dev container, as the dev user (no root): makes the S10 on the anvil host show up in adb, Flutter and
# the IDEs. Installs anvil-s10-adb-proxy and its systemd user unit on 127.0.0.1:5037.
#   setup.sh --role personal|clubpetro            install / update (idempotent)
#   setup.sh --role personal|clubpetro --check    exit 0 working, 10 something is missing
#   setup.sh --undo                               remove
# The host is the container's default gateway. adb must come from the Android SDK or apt; this script installs no
# packages.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
LIB=$HOME/.local/lib/anvil-s10-adb
PROXY=$LIB/anvil-s10-adb-proxy
UNIT_NAME=anvil-s10-adb.service
UNIT=$HOME/.config/systemd/user/$UNIT_NAME
LOCAL_PORT=5037
UID_NOW=$(id -u)
if [ "${ANVIL_TEST_MODE:-}" = 1 ]; then
  LOCAL_PORT=${ANVIL_S10_LOCAL_PORT:?}
  UID_NOW=${ANVIL_TEST_UID:?}
fi

say() { printf '%s\n' "$*"; }
die() { printf 'anvil-s10-adb: %s\n' "$2" >&2; exit "$1"; }
usage() { die 64 "usage: setup.sh --role personal|clubpetro [--check] | setup.sh --undo"; }

ROLE="" MODE=apply
while [ $# -gt 0 ]; do
  case "$1" in
    --role) ROLE=${2:-}; shift ;;
    --check) MODE=check ;;
    --undo) MODE=undo ;;
    *) usage ;;
  esac
  shift
done
[ "$UID_NOW" != 0 ] || die 1 "run as the dev user, not root"

if [ "$MODE" = undo ]; then
  [ ! -f "$UNIT" ] || systemctl --user disable --now "$UNIT_NAME"
  rm -f -- "$UNIT" "$PROXY"
  systemctl --user daemon-reload
  say "removed"
  exit 0
fi

case "$ROLE" in
  personal) PORT=15037 ;;
  clubpetro) PORT=15038 ;;
  *) usage ;;
esac
GATEWAY=$(ip -4 route show default | sed -n 's/^default via \([0-9.]*\) .*/\1/p' | head -n 1)
[ -n "$GATEWAY" ] || die 1 "no default gateway: is this a container on an anvil bridge?"

unit_text() {
  cat <<E
# Managed by anvil-s10-adb (setup.sh).
[Unit]
Description=S10 on the anvil host as a local adb server (anvil-s10-adb-proxy)

[Service]
ExecStart=%h/.local/lib/anvil-s10-adb/anvil-s10-adb-proxy --upstream $GATEWAY:$PORT --port $LOCAL_PORT
Restart=always
RestartSec=2

[Install]
WantedBy=default.target
E
}

# What answers on the local adb port: prints the server's error, succeeds on OKAY.
probe() {
  python3 -I - "$LOCAL_PORT" <<'E'
import socket, sys
try:
    with socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5) as sock:
        sock.sendall(b"000chost:version")
        answer = sock.recv(1024)
except OSError as error:
    sys.exit("nothing answers on 127.0.0.1:%s (%s)" % (sys.argv[1], error.strerror))
if not answer.startswith(b"OKAY"):
    sys.exit(answer[8:].decode("utf-8", "replace") or "no answer")
E
}

warn_environment() {
  local name
  for name in ADB_SERVER_SOCKET ANDROID_ADB_SERVER_ADDRESS ANDROID_ADB_SERVER_PORT; do
    [ -z "${!name:-}" ] || say "warning: $name is set and adb would skip the proxy: unset it (also in your IDE)"
  done
  command -v adb >/dev/null || [ -x "${ANDROID_HOME:-/nonexistent}/platform-tools/adb" ] \
    || say "note: no adb here yet: install the Android SDK platform-tools (Flutter needs it)"
}

if [ "$MODE" = check ]; then
  pending=0
  warn_environment
  { [ -x "$PROXY" ] && cmp -s "$HERE/anvil-s10-adb-proxy" "$PROXY"; } || { say "would: install $PROXY"; pending=1; }
  { [ -f "$UNIT" ] && [ "$(unit_text)" = "$(cat "$UNIT")" ]; } || { say "would: write $UNIT"; pending=1; }
  if ! why=$(probe 2>&1); then say "not working: $why"; pending=1; fi
  [ "$pending" = 0 ] || exit 10
  say "ok: adb on 127.0.0.1:$LOCAL_PORT reaches the S10 gate at $GATEWAY:$PORT (try: adb devices -l)"
  exit 0
fi

command -v python3 >/dev/null || die 1 "python3 is missing in this container"
install -D -m 755 "$HERE/anvil-s10-adb-proxy" "$PROXY"
mkdir -p "$(dirname "$UNIT")"
unit_text >"$UNIT"
systemctl --user daemon-reload
# a local adb server (started by Flutter or an IDE) would hold the port; with the proxy already there this is refused
if command -v adb >/dev/null; then adb kill-server >/dev/null 2>&1 || true; fi
systemctl --user enable "$UNIT_NAME"
systemctl --user restart "$UNIT_NAME"
warn_environment
say "installed: check with: bash $HERE/setup.sh --role $ROLE --check"
