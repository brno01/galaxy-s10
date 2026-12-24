#!/usr/bin/env bash
# container/setup.sh (run by the dev user inside a container) with a temporary HOME and fake systemctl/ip/id.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
setup=$here/../container/setup.sh
T=$(mktemp -d)
FAKE_PID=""
trap '[ -z "$FAKE_PID" ] || kill "$FAKE_PID"; rm -rf -- "$T"' EXIT
passed=0 failed=0
ok() { passed=$((passed + 1)); }
ko() { failed=$((failed + 1)); printf '  FAIL: %s\n' "$1" >&2; [ -z "${2:-}" ] || printf '        %s\n' "$2" >&2; }
has() { if [[ $1 == *"$2"* ]]; then ok; else ko "$3" "missing '$2' in: ${1:0:600}"; fi; }
rc_is() { if [ "$RC" = "$1" ]; then ok; else ko "$2" "exit $RC, expected $1: ${OUT:0:600}"; fi; }

BIN=$T/bin HOME_DIR=$T/home CALLS=$T/calls
mkdir -p "$BIN" "$HOME_DIR"
: >"$CALLS"
cat >"$BIN/systemctl" <<E
#!/bin/sh
echo "systemctl \$*" >>"$CALLS"
E
cat >"$BIN/ip" <<'E'
#!/bin/sh
echo "default via 203.0.113.1 dev eth0 proto dhcp src 203.0.113.11 metric 1024"
E
cat >"$BIN/adb" <<E
#!/bin/sh
echo "adb \$*" >>"$CALLS"
E
chmod +x "$BIN"/*
UNIT=$HOME_DIR/.config/systemd/user/anvil-s10-adb.service
PROXY=$HOME_DIR/.local/lib/anvil-s10-adb/anvil-s10-adb-proxy
PORT=$((20000 + RANDOM % 9000))
run() {
  OUT=$(env -i PATH="$BIN:/usr/bin:/bin" HOME="$HOME_DIR" ANVIL_TEST_MODE=1 ANVIL_S10_LOCAL_PORT="$PORT" "${EXTRA[@]}" \
    bash "$setup" "$@" 2>&1) && RC=0 || RC=$?
}
EXTRA=(ANVIL_TEST_UID=1000)

echo "-- arguments"
run; rc_is 64 "a role is required"
run --role admin; rc_is 64 "unknown role"
EXTRA=(ANVIL_TEST_UID=0); run --role personal; rc_is 1 "refuses root"
EXTRA=(ANVIL_TEST_UID=1000)

echo "-- check before installing"
run --role clubpetro --check
rc_is 10 "pending"
if [ ! -e "$UNIT" ] && [ ! -e "$PROXY" ]; then ok; else ko "--check writes nothing"; fi

echo "-- apply"
run --role clubpetro
rc_is 0 "apply"
unit=$(cat "$UNIT" 2>/dev/null)
has "$unit" "--upstream 203.0.113.1:15038 --port $PORT" "gateway of the container, port of its role"
has "$unit" "Restart=always" "comes back"
if [ -x "$PROXY" ] && cmp -s "$PROXY" "$here/../container/anvil-s10-adb-proxy"; then ok; else ko "proxy installed"; fi
calls=$(cat "$CALLS")
has "$calls" "adb kill-server" "a local adb server would hold the port"
has "$calls" "systemctl --user enable anvil-s10-adb.service" "enabled"
has "$calls" "systemctl --user restart anvil-s10-adb.service" "started"
run --role personal
has "$(cat "$UNIT")" "--upstream 203.0.113.1:15037" "role change rewrites the unit"

echo "-- check says when the gate does not answer, and when it does"
python3 -B - "$PORT" "$T/answer" <<'E' &
import socket, sys
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen()
while True:
    c, _ = s.accept(); c.recv(64)
    try:
        answer = open(sys.argv[2], "rb").read()
    except OSError:
        answer = b""
    c.sendall(answer); c.close()
E
FAKE_PID=$!
sleep 0.5
printf 'FAIL0026anvil-s10: cannot reach the host gate' >"$T/answer"
run --role personal --check
rc_is 10 "gate unreachable is pending"
has "$OUT" "cannot reach the host gate" "shows why"
printf 'OKAY00040029' >"$T/answer"
run --role personal --check
rc_is 0 "all good"
EXTRA=(ANVIL_TEST_UID=1000 ADB_SERVER_SOCKET=tcp:elsewhere:5037)
run --role personal --check
has "$OUT" "ADB_SERVER_SOCKET" "warns about a variable that would bypass the proxy"
EXTRA=(ANVIL_TEST_UID=1000)

echo "-- undo"
: >"$CALLS"
run --undo
rc_is 0 "undo"
if [ ! -e "$UNIT" ] && [ ! -e "$PROXY" ]; then ok; else ko "removed"; fi
has "$(cat "$CALLS")" "systemctl --user disable --now anvil-s10-adb.service" "stopped"

printf '%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = 0 ]
