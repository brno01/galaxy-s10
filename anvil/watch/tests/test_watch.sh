#!/usr/bin/env bash
# anvil-s10-watch (the reply) and install.sh against a fake root and fake system commands. Needs no root.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
T=$(mktemp -d) || exit 1
trap 'rm -rf -- "$T"' EXIT
passed=0 failed=0
check() { # check NAME COMMAND...
  local name=$1
  shift
  if "$@" >/dev/null 2>&1; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    printf '  FAIL: %s\n        rc=%s out=%s\n' "$name" "${RC:-}" "${OUT:-}" >&2
  fi
}
not() { ! "$@"; }
rc_is() { [ "$RC" = "$1" ]; }
out_has() { [[ $OUT == *"$1"* ]]; }

ROOT=$T/root BIN=$T/bin CALLS=$T/calls
KEY='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleExampleExampleExampleExampleExample0 s10-example'
FROM=100.64.0.10,192.0.2.0/24
DROPIN=$ROOT/etc/ssh/sshd_config.d/20-anvil-s10-watch.conf
AUTH=$ROOT/etc/ssh/authorized_keys.d/anvil-s10-watch
SCRIPT=$ROOT/usr/local/sbin/anvil-s10-watch

# shellcheck disable=SC2016  # $T and $* belong to the generated command
fake() { # fake NAME: stdin is the body; every call is recorded
  { printf '#!/bin/sh\nT=%s\necho "%s $*" >>"$T/calls"\n' "$T" "$1"; cat; } >"$BIN/$1"
  chmod +x "$BIN/$1"
}
new_root() {
  rm -rf -- "$ROOT" "$BIN" "$T/user" "$T/sshd-bad" "$T/incus-down"
  mkdir -p "$ROOT/etc/ssh/sshd_config.d" "$ROOT/etc/ssh/authorized_keys.d" "$BIN"
  : >"$CALLS"
  printf '%s\n' "$KEY" >"$T/key.pub"
  # shellcheck disable=SC2016  # the bodies are expanded by the fake commands, not here
  {
    echo 'case "$*" in *is-active*) [ ! -e "$T/incus-down" ] ;; esac' | fake systemctl
    echo '[ ! -e "$T/sshd-bad" ]' | fake sshd
    echo '[ -e "$T/user" ]' | fake getent
    echo ': >"$T/user"' | fake useradd
    echo 'rm -f "$T/user"' | fake userdel
  }
}
run() {
  OUT=$(env -i PATH="$BIN:/usr/bin:/bin" ANVIL_TEST_MODE=1 ANVIL_ROOT="$ROOT" bash "$here/../install.sh" "$@" 2>&1) && RC=0 || RC=$?
}
reply() {
  OUT=$(env -i PATH="$BIN:/usr/bin:/bin" ANVIL_TEST_MODE=1 SSH_ORIGINAL_COMMAND='touch /nope' sh "$here/../anvil-s10-watch" 2>&1) && RC=0 || RC=$?
}

echo "-- reply: the contract the S10 reads"
new_root
reply
check "healthy: exit 0" rc_is 0
check "healthy: json" test "$OUT" = '{"ok":true,"idade_s":0,"estado":"ok"}'
: >"$T/incus-down"
reply
check "incus down: exit 2 (a failure for the S10, never a rescue)" rc_is 2
check "incus down: says why" out_has '"estado":"incus_parado"'

echo "-- install"
new_root
run --check
check "check on a clean machine: pending" rc_is 10
check "check writes nothing" not test -e "$SCRIPT"
run "$T/key.pub" "$FROM"
check "install: exit 0" rc_is 0
check "script is executable" test "$(stat -c %a "$SCRIPT")" = 755
check "key is limited by source, restrict and command" \
  grep -qxF "from=\"$FROM\",restrict,command=\"/usr/local/sbin/anvil-s10-watch\" $KEY" "$AUTH"
check "only one key" test "$(wc -l <"$AUTH")" = 1
check "drop-in only admits the account" test "$(grep -v '^#' "$DROPIN")" = 'AllowUsers anvil-s10-watch'
check "system account without a home" grep -q 'useradd --system .*--no-create-home' "$CALLS"
check "sshd is reloaded" grep -qx 'systemctl reload ssh' "$CALLS"
check "sshd is never restarted" not grep -q 'restart' "$CALLS"
check "config tested before the reload" test "$(grep -E 'sshd -t|reload' "$CALLS" | head -n 1)" = 'sshd -t'
run --check
check "check after install: nothing pending" rc_is 0
: >"$CALLS"
run "$T/key.pub" "$FROM"
check "second run: exit 0" rc_is 0
check "second run does not touch sshd" not grep -q 'reload' "$CALLS"

echo "-- a bad sshd config is rolled back"
new_root
: >"$T/sshd-bad"
run "$T/key.pub" "$FROM"
check "exit 1" rc_is 1
check "drop-in removed" not test -e "$DROPIN"
check "no reload" not grep -q 'reload' "$CALLS"

echo "-- bad input"
new_root
run "$T/key.pub"
check "missing source list" rc_is 64
run "$T/key.pub" '192.0.2.1,x"y'
check "source list with a quote" rc_is 64
printf 'not a key\n' >"$T/bad.pub"
run "$T/bad.pub" "$FROM"
check "not a public key" rc_is 64
printf '%s\n%s\n' "$KEY" "$KEY" >"$T/two.pub"
run "$T/two.pub" "$FROM"
check "two keys" rc_is 64
printf 'command="/bin/sh" %s\n' "$KEY" >"$T/options.pub"
run "$T/options.pub" "$FROM"
check "key with options" rc_is 64
check "nothing written" not test -e "$AUTH"

echo "-- undo"
new_root
run "$T/key.pub" "$FROM"
run --undo
check "undo: exit 0" rc_is 0
check "files removed" test -z "$(find "$ROOT" -type f -name '*anvil-s10-watch*')"
check "account removed" grep -q 'userdel anvil-s10-watch' "$CALLS"

printf '%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" = 0 ]
