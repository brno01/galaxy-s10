#!/usr/bin/env bash
# termux/boot/30-vigia-atheron.sh with fake ssh/curl/termux-notification in a temp HOME. One cycle per run (VIGIA_ONCE).
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script=$here/../boot/30-vigia-atheron.sh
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
    printf '  FAIL: %s\n' "$name" >&2
    sed 's/^/        /' "$LOG" "$T/push" 2>/dev/null | tail -n 6 >&2
  fi
}
not() { ! "$@"; }

BIN=$T/bin H=$T/home
CONF=$H/.config/cerberus/vigia-atheron.conf
LOG=$H/.local/state/cerberus/vigia-atheron.log
mkdir -p "$BIN"
# shellcheck disable=SC2016  # the bodies are expanded by the fake commands, not here
{
  printf '#!/bin/sh\nT=%s\n%s\n' "$T" 'echo "$*" >> "$T/ssh"; cat "$T/reply"; exit "$(cat "$T/rc")"' >"$BIN/ssh"
  printf '#!/bin/sh\nT=%s\n%s\n' "$T" 'cat > "$T/curl-stdin"; echo "$*" >> "$T/push"' >"$BIN/curl"
}
printf '#!/bin/sh\nexit 0\n' | tee "$BIN/termux-notification" >"$BIN/termux-wake-lock"
chmod +x "$BIN"/*

new_home() {
  rm -rf -- "$H" "$T/push" "$T/ssh" "$T/curl-stdin"
  mkdir -p "$H/.config/cerberus" "$H/.ssh"
  echo key >"$H/.ssh/vigia_atheron"
  echo host >"$H/.ssh/known_hosts_atheron"
  printf '%s\n' 'VIGIA_HOSTS="100.64.0.1:2222 192.0.2.1"' "VIGIA_NTFY_URL='https://ntfy.example/secret-topic'" >"$CONF"
}
cycle() { # cycle RC REPLY: the anvil answers REPLY with exit RC (255 = ssh could not connect)
  echo "$1" >"$T/rc"
  printf '%s\n' "$2" >"$T/reply"
  env -i HOME="$H" PATH="$BIN:/usr/bin:/bin" VIGIA_ONCE=1 sh "$script"
}
OK='{"ok":true,"idade_s":0,"estado":"ok"}'
DOWN='{"ok":false,"idade_s":0,"estado":"incus_parado"}'

echo "-- healthy"
new_home
cycle 0 "$OK"
check "logs ok" grep -q 'ok host=100.64.0.1:2222 idade_s=0 estado=ok' "$LOG"
check "no alert" not test -e "$T/push"
check "logs in to the restricted account" grep -q 'anvil-s10-watch@100.64.0.1' "$T/ssh"
check "refuses unknown host keys" grep -q 'StrictHostKeyChecking=yes' "$T/ssh"
check "first answer wins" test "$(wc -l <"$T/ssh")" = 1

echo "-- outage: alert on the third failure, once, and a recovery notice"
new_home
cycle 255 ""
cycle 255 ""
check "two failures: silent" not test -e "$T/push"
check "every path is tried" grep -q '@192.0.2.1' "$T/ssh"
cycle 255 ""
check "third failure: alert names the anvil" grep -q 'Title: ANVIL sem resposta' "$T/push"
cycle 255 ""
check "no repeat before VIGIA_RENOTIFY" test "$(wc -l <"$T/push")" = 1
cycle 0 "$OK"
check "recovery notice" grep -q 'Title: Anvil recuperado' "$T/push"
check "never says atheron to the owner" not grep -qi atheron "$T/push"

echo "-- the anvil answers, but is not well"
new_home
for _ in 1 2 3; do cycle 2 "$DOWN"; done
check "alert says it has a problem, not that it is silent" grep -q 'Title: ANVIL com problema' "$T/push"
check "alert carries the reason" grep -q 'incus_parado' "$T/push"
cycle 255 ""
check "a later silence does not reuse the old reason" grep -q '"vigia_estado":null' "$H/.local/state/cerberus/vigia-atheron.json"

echo "-- the topic is a secret"
check "topic reaches curl on stdin" grep -q 'secret-topic' "$T/curl-stdin"
check "topic is not in argv" not grep -q 'secret-topic' "$T/push"
check "topic is not in the log" not grep -q 'secret-topic' "$LOG"

echo "-- site values"
new_home
: >"$CONF"
cycle 0 "$OK"
check "no VIGIA_HOSTS: says so and tries nothing" grep -q 'CONFIG: VIGIA_HOSTS' "$LOG"
check "no VIGIA_HOSTS: no ssh" not test -e "$T/ssh"
check "no real address in the script" not grep -qE '(100|192\.168)\.[0-9]+\.[0-9]+' "$script"

printf '%s passed, %s failed\n' "$passed" "$failed"
[ "$failed" = 0 ]
