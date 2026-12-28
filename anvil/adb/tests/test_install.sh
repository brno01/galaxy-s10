#!/usr/bin/env bash
# install.sh (host side) against a fake root and fake systemctl/ip/getent. Needs no root.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
installer=$here/../install.sh
T=$(mktemp -d)
trap 'rm -rf -- "$T"' EXIT
passed=0 failed=0
ok() { passed=$((passed + 1)); }
ko() { failed=$((failed + 1)); printf '  FAIL: %s\n' "$1" >&2; [ -z "${2:-}" ] || printf '        %s\n' "$2" >&2; }
has() { if [[ $1 == *"$2"* ]]; then ok; else ko "$3" "missing '$2' in: ${1:0:600}"; fi; }
hasnt() { if [[ $1 != *"$2"* ]]; then ok; else ko "$3" "unexpected '$2'"; fi; }
rc_is() { if [ "$RC" = "$1" ]; then ok; else ko "$2" "exit $RC, expected $1: ${OUT:0:600}"; fi; }
text() { cat "$ROOT$1" 2>/dev/null; }

new_root() {
  ROOT=$T/root BIN=$T/bin CALLS=$T/calls
  rm -rf -- "$ROOT" "$BIN" "$CALLS"
  mkdir -p "$ROOT/etc/anvil" "$ROOT/etc/systemd/system" "$BIN"
  : >"$CALLS"
  cat >"$ROOT/etc/anvil/isolation.expected" <<'E'
table inet anvil_host
rule input iifname=tailscale0;tcp.dport=8443;accept
rule input iifname=anvil-personal;ip.saddr=198.51.100.11;ether.saddr=02:00:00:00:00:11;tcp.dport=8443;accept
rule input iifname=anvil-clubpetro;ip.saddr=203.0.113.11;ether.saddr=02:00:00:00:01:11;tcp.dport=8443;accept
E
  cat >"$BIN/systemctl" <<E
#!/bin/sh
echo "systemctl \$*" >>"$CALLS"
E
  cat >"$BIN/udevadm" <<E
#!/bin/sh
echo "udevadm \$*" >>"$CALLS"
E
  cat >"$BIN/getent" <<'E'
#!/bin/sh
[ "$2" = anvil-s10 ] && echo "anvil-s10:x:987:977::/var/lib/anvil-s10:/usr/sbin/nologin"
E
  cat >"$BIN/ip" <<'E'
#!/bin/sh
case "$*" in
  *anvil-personal*) echo "5: anvil-personal    inet 198.51.100.1/24 scope global anvil-personal\       valid_lft forever" ;;
  *anvil-clubpetro*) echo "6: anvil-clubpetro    inet 203.0.113.1/24 scope global anvil-clubpetro\       valid_lft forever" ;;
  *) exit 1 ;;
esac
E
  chmod +x "$BIN"/*
}
run() {
  OUT=$(env -i PATH="$BIN:/usr/bin:/bin" ANVIL_TEST_MODE=1 ANVIL_ROOT="$ROOT" bash "$installer" "$@" 2>&1) && RC=0 || RC=$?
}
tree() { (cd "$ROOT" && find . -type f -printf '%p %m %s\n' | sort); }

echo "-- check on a clean host changes nothing"
new_root
before=$(tree)
run --check
rc_is 10 "pending changes"
has "$OUT" "would: write /etc/anvil/host-access.d/anvil-s10-adb.conf" "lists the port declaration"
has "$OUT" "would: write /etc/systemd/system/anvil-s10-adb-personal.service" "lists the unit"
if [ "$(tree)" = "$before" ] && ! grep -q . "$CALLS"; then ok; else ko "--check must not write or call systemctl" "$(cat "$CALLS")"; fi

echo "-- apply"
run
rc_is 0 "apply"
has "$(text /etc/anvil/host-access.d/anvil-s10-adb.conf)" "personal,15037" "personal port"
has "$(text /etc/anvil/host-access.d/anvil-s10-adb.conf)" "clubpetro,15038" "clubpetro port"
env_p=$(text /etc/anvil/s10-adb-personal.env)
has "$env_p" "ANVIL_S10_ROLE=personal" "role"
has "$env_p" "ANVIL_S10_LISTEN=198.51.100.1:15037" "listens on the gateway of its own bridge"
has "$env_p" "ANVIL_S10_ALLOW=198.51.100.11" "only its container"
has "$(text /etc/anvil/s10-adb-clubpetro.env)" "ANVIL_S10_LISTEN=203.0.113.1:15038" "clubpetro listens on its bridge"
unit_p=$(text /etc/systemd/system/anvil-s10-adb-personal.service)
unit_c=$(text /etc/systemd/system/anvil-s10-adb-clubpetro.service)
has "$unit_p" "IPAddressDeny=any" "kernel filter: deny"
has "$unit_p" "IPAddressAllow=198.51.100.11" "kernel filter: allow its container"
hasnt "$unit_p" "203.0.113.11" "not the other container"
has "$unit_c" "IPAddressAllow=203.0.113.11" "clubpetro's filter"
has "$unit_p" "User=anvil-s10" "no root"
has "$unit_p" "InaccessiblePaths=-/var/lib/anvil-s10" "the adb key is not the gate's business"
has "$unit_c" "EnvironmentFile=-/etc/anvil/s10-adb-clubpetro.local" "optional owner settings (work packages)"
if cmp -s "$here/../../../atheron/s10-trabalho-adb" "$ROOT/usr/local/lib/anvil-s10-adb/s10_broker.py"; then ok; else ko "broker installed from the repository"; fi
if [ -x "$ROOT/usr/local/lib/anvil-s10-adb/anvil-s10-gate" ]; then ok; else ko "gate installed and executable"; fi
calls=$(cat "$CALLS")
has "$calls" "systemctl daemon-reload" "reload"
has "$calls" "systemctl enable anvil-s10-adb-personal.service" "enable"
has "$calls" "systemctl restart anvil-s10-adb-clubpetro.service" "start"
has "$OUT" "step 50" "tells that the firewall still has to be reapplied"

echo "-- the adb server is a service of its own: no VNC, no secrets"
server=$(text /etc/systemd/system/anvil-s10.service)
has "$server" "ExecStart=/usr/bin/adb -L localfilesystem:/run/anvil-s10/adb.sock nodaemon server" "only adb, on the unix socket"
has "$server" "User=anvil-s10" "no root"
has "$server" "Environment=HOME=/var/lib/anvil-s10" "keeps the key the phone already authorized"
has "$server" "Restart=always" "comes back by itself"
for word in vnc LoadCredential RestartPreventExitStatus; do hasnt "${server,,}" "${word,,}" "no $word in the adb server"; done
has "$(text /etc/udev/rules.d/51-anvil-s10.rules)" 'GROUP="anvil-s10"' "only the service opens the USB node"
has "$calls" "systemctl enable anvil-s10.service" "starts at boot"
has "$calls" "udevadm control --reload" "udev reads the rule"

echo "-- the adb server is cut from the network"
dropin=/etc/systemd/system/anvil-s10.service.d/50-adb-door.conf
has "$(text $dropin)" "IPAddressDeny=any" "no network for the adb server"
has "$(text $dropin)" "IPAddressAllow=localhost" "loopback only"
has "$calls" "systemctl restart anvil-s10.service" "restarted to take it"

echo "-- the installed gate runs from its installed location"
out=$(env -i PATH=/usr/bin:/bin ANVIL_S10_ROLE=personal python3 -B "$ROOT/usr/local/lib/anvil-s10-adb/anvil-s10-gate" 2>&1); code=$?
if [ "$code" = 2 ] && [[ $out == *ANVIL_S10_ALLOW* ]]; then ok; else ko "installed gate loads its broker" "exit $code: $out"; fi

echo "-- firewall not reapplied yet: still pending"
run --check
rc_is 10 "pending until step 50 runs"
has "$OUT" "15037" "names the closed port"
cat >>"$ROOT/etc/anvil/isolation.expected" <<'E'
rule input iifname=anvil-personal;ip.saddr=198.51.100.11;ether.saddr=02:00:00:00:00:11;tcp.dport=15037;accept
rule input iifname=anvil-clubpetro;ip.saddr=203.0.113.11;ether.saddr=02:00:00:00:01:11;tcp.dport=15038;accept
E
run --check
rc_is 0 "nothing pending"
hasnt "$OUT" "would:" "idempotent"

echo "-- reapply changes nothing"
: >"$CALLS"
run
rc_is 0 "second apply"
hasnt "$(cat "$CALLS")" "restart" "no restart without a change"
has "$(cat "$CALLS")" "systemctl enable --now anvil-s10-adb-personal.service" "a stopped unit comes back"

echo "-- undo"
: >"$CALLS"
run --undo
rc_is 0 "undo"
for f in /etc/anvil/host-access.d/anvil-s10-adb.conf /etc/anvil/s10-adb-personal.env /etc/systemd/system/anvil-s10-adb-personal.service \
  /etc/systemd/system/anvil-s10-adb-clubpetro.service /usr/local/lib/anvil-s10-adb/anvil-s10-gate; do
  if [ ! -e "$ROOT$f" ]; then ok; else ko "removed $f"; fi
done
has "$(cat "$CALLS")" "systemctl disable --now anvil-s10-adb-personal.service" "stopped"
if [ -e "$ROOT/etc/systemd/system/anvil-s10.service" ]; then ok; else ko "undo keeps the adb server"; fi

echo "-- preconditions"
new_root; printf '#!/bin/sh\nexit 2\n' >"$BIN/getent"
run; rc_is 78 "user anvil-s10 missing"
has "$OUT" "useradd" "tells how to create the user"
new_root; rm "$ROOT/etc/anvil/isolation.expected"
run; rc_is 78 "no firewall description"
new_root; sed -i '/anvil-clubpetro/d' "$ROOT/etc/anvil/isolation.expected"
run; rc_is 78 "no container address for a role"
if [ ! -e "$ROOT/etc/anvil/host-access.d" ]; then ok; else ko "nothing written when a precondition fails"; fi
new_root
run --bogus; rc_is 64 "unknown option"

printf '%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" = 0 ]
