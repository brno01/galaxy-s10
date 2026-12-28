#!/bin/bash
# Tests for atheron/dev/install-dev.sh (fake id and systemctl).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
DEV=$HERE/../dev
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
fail=0 n=0
ok() { n=$((n + 1)); if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail + 1)); fi; }

# shellcheck disable=SC2016
printf '#!/bin/sh\nif [ "$1" = -nG ]; then [ -n "${FAKE_MEMBER:-}" ] && echo "dev cerberus-s10" || echo dev; exit 0; fi\nexec /usr/bin/id "$@"\n' > "$T/bin/id"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "systemctl $*" >> "$CALLS"\nexit "${FAKE_SYSTEMCTL_RC:-0}"\n' > "$T/bin/systemctl"
chmod +x "$T"/bin/*
export CALLS=$T/calls
H=$T/home
inst() { HOME=$H PATH="$T/bin:$PATH" bash "$DEV/install-dev.sh" "$@"; }
: > "$CALLS"
FAKE_MEMBER=1 inst > "$T/out" 2>&1; rc=$?
ok "install exits 0" "[ $rc -eq 0 ]"
ok "install: systemd --user rereads environment.d" "grep -qx 'systemctl --user daemon-reload' '$CALLS'"
FAKE_SYSTEMCTL_RC=1 FAKE_MEMBER=1 inst > "$T/out" 2>&1; rc=$?
ok "install without a systemd --user: done, but says so" "[ $rc -eq 0 ] && grep -q 'enable-linger' '$T/out'"
ok "install: adb guard, s10-acordar and env" "cmp -s '$DEV/adb' '$H/.local/bin/adb' && cmp -s '$DEV/s10-acordar' '$H/.local/bin/s10-acordar' && cmp -s '$DEV/s10-adb.env.sh' '$H/.config/dev/env.d/s10-adb.sh'"
ok "install: executables 0755" "[ \"\$(stat -c %a '$H/.local/bin/adb')\" = 755 ] && [ \"\$(stat -c %a '$H/.local/bin/s10-acordar')\" = 755 ]"
inst > "$T/out" 2>&1; rc=$?
ok "install without the group: explains" "[ $rc -eq 0 ] && grep -q 'dev-user' '$T/out'"
inst --check > "$T/out" 2>&1; rc=$?
ok "check reports the missing group" "[ $rc -ne 0 ] && grep -q 'FALTA:  grupo cerberus-s10' '$T/out'"
: > "$CALLS"
inst --undo > "$T/out" 2>&1; rc=$?
ok "undo: systemd --user rereads environment.d" "grep -qx 'systemctl --user daemon-reload' '$CALLS'"
ok "undo removes files" "[ $rc -eq 0 ] && [ ! -e '$H/.local/bin/adb' ] && [ ! -e '$H/.local/bin/s10-acordar' ] && [ ! -e '$H/.config/dev/env.d/s10-adb.sh' ] && [ ! -e '$H/.config/environment.d/s10-adb.conf' ]"
# an adb the account already had survives install + undo
printf '#!/bin/sh\necho meu adb\n' > "$H/.local/bin/adb"
FAKE_MEMBER=1 inst > "$T/out" 2>&1
ok "install keeps a foreign adb as adb.antes-s10" "grep -q 'meu adb' '$H/.local/bin/adb.antes-s10' && cmp -s '$DEV/adb' '$H/.local/bin/adb'"
ok "install writes environment.d for systemd --user" "grep -qx 'ADB_SERVER_SOCKET=localfilesystem:/run/cerberus-s10/adb.sock' '$H/.config/environment.d/s10-adb.conf'"
inst --undo > "$T/out" 2>&1
ok "undo restores the foreign adb" "grep -q 'meu adb' '$H/.local/bin/adb' && [ ! -e '$H/.local/bin/adb.antes-s10' ]"
echo "--- $n checks, $fail failed"
[ "$fail" -eq 0 ]
