#!/bin/bash
# Tests for atheron/dev/s10-acordar (fake adb).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
CMD=$HERE/../dev/s10-acordar
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/inst"
export CALLS=$T/calls S10_TESTE=1 S10_ACORDAR_ESPERA=0
fail=0 n=0
ok() { n=$((n + 1)); if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail + 1)); fi; }

# fake adb: FAKE_STATE (device), FAKE_WAKE (Asleep until the key arrives), FAKE_STUCK (the key does nothing),
# FAKE_KEY_RC (the key command fails), FAKE_BIG (dumpsys longer than a pipe buffer)
cat > "$T/bin/fakeadb" <<'EOF2'
#!/bin/bash
echo "adb[${ADB_SERVER_SOCKET:-}] $*" >> "$CALLS"
case "$*" in
get-state) echo "${FAKE_STATE:-device}"; [ "${FAKE_STATE:-device}" = device ] ;;
"shell input keyevent 224") [ -n "${FAKE_STUCK:-}" ] || touch "$CALLS.awake"; exit "${FAKE_KEY_RC:-0}" ;;
"shell dumpsys power")
    [ -e "$CALLS.awake" ] && FAKE_WAKE=Awake
    echo "  mWakefulness=${FAKE_WAKE:-Asleep}"
    [ -z "${FAKE_BIG:-}" ] || head -c 300000 /dev/zero | tr '\0' 'x' ;;
esac
EOF2
chmod +x "$T/bin/fakeadb"
export S10_ADB=$T/bin/fakeadb S10_CERBERUS_DIR=$T/none
run() { : > "$CALLS"; rm -f "$CALLS.awake"; bash "$CMD" "$@" > "$T/out" 2>&1; }

run; rc=$?
ok "asleep: wake key sent, checked, exit 0" "[ $rc -eq 0 ] && grep -q 'shell input keyevent 224\$' '$CALLS' && grep -q 'tela do S10 ligada' '$T/out'"
FAKE_WAKE=Awake run; rc=$?
ok "already on: no key, exit 0" "[ $rc -eq 0 ] && ! grep -q keyevent '$CALLS' && grep -q 'já estava ligada' '$T/out'"
FAKE_BIG=1 FAKE_WAKE=Awake run; rc=$?
ok "a long dumpsys still says on (no SIGPIPE under pipefail)" "[ $rc -eq 0 ] && ! grep -q keyevent '$CALLS'"
FAKE_STUCK=1 run; rc=$?
ok "key sent but still off: exit 5" "[ $rc -eq 5 ] && grep -q 'continua desligada' '$T/out'"
FAKE_KEY_RC=1 run; rc=$?
ok "the key could not be sent: exit 1" "[ $rc -eq 1 ] && grep -q 'não conseguiu mandar' '$T/out'"
FAKE_STATE=unauthorized run; rc=$?
ok "phone not ready: exit 3 with the state, no key" "[ $rc -eq 3 ] && grep -q unauthorized '$T/out' && ! grep -q keyevent '$CALLS'"
run --bogus; rc=$?
ok "unknown argument: usage, exit 2, adb not called" "[ $rc -eq 2 ] && [ ! -s '$CALLS' ]"

# where the server is: the guardian's socket on the atheron, adb's own default (127.0.0.1:5037) in an anvil container
FAKE_WAKE=Awake ADB_SERVER_SOCKET=tcp:evil:1 run
ok "no guardian here: default adb server, inherited socket dropped" "grep -q '^adb\\[\\] get-state' '$CALLS'"
mkdir -p "$T/guard"; touch "$T/guard/adb.sock"
S10_CERBERUS_DIR=$T/guard FAKE_WAKE=Awake run
ok "guardian here: its unix socket" "grep -qF 'adb[localfilesystem:$T/guard/adb.sock] get-state' '$CALLS'"
rm "$T/guard/adb.sock"
S10_CERBERUS_DIR=$T/guard FAKE_STATE=x run; rc=$?
ok "guardian here but no access to the socket: exit 4, names the group" "[ $rc -eq 4 ] && grep -q 'grupo cerberus-s10' '$T/out'"

# a root executor runs this through `runuser`: the adb next to the script wins, and the environment picks nothing
cp "$CMD" "$T/inst/s10-acordar"; cp "$T/bin/fakeadb" "$T/inst/adb"
# shellcheck disable=SC2016  # expands in the fake
printf '#!/bin/sh\necho "WRONG $*" >> "$CALLS"\n' > "$T/bin/wrongadb"; chmod +x "$T/bin/wrongadb"
: > "$CALLS"; touch "$CALLS.awake"
env -u S10_TESTE HOME=/nonexistent PATH=/usr/bin:/bin S10_ADB="$T/bin/wrongadb" bash "$T/inst/s10-acordar" > "$T/out" 2>&1; rc=$?
ok "outside the tests: adb next to the script, S10_ADB ignored" "[ $rc -eq 0 ] && grep -q 'get-state' '$CALLS' && ! grep -q WRONG '$CALLS'"
echo "--- $n checks, $fail failed"
[ "$fail" -eq 0 ]
