#!/usr/bin/env bash
# Host side (anvil, root): the S10's adb server (anvil-s10.service, USB) and the doors that let the two dev containers
# reach it (anvil-s10-gate). Needs the user anvil-s10 and the step 50 patch (dotfiles-step50-host-access.patch).
#   install.sh            install / update (idempotent)
#   install.sh --check    read only: exit 0 nothing pending, 10 pending
#   install.sh --undo     remove the doors (the adb server, its key and the bootstrap are not touched)
# The container addresses come from /etc/anvil/isolation.expected, the gateways from the bridges.
# Exit codes: 0 ok, 1 error, 10 pending (--check), 64 usage, 78 precondition missing.
set -euo pipefail
if [ "${ANVIL_TEST_MODE:-}" != 1 ]; then PATH=/usr/sbin:/usr/bin:/sbin:/bin; export PATH; ROOT=""; else ROOT=${ANVIL_ROOT:?}; fi
umask 022

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
BROKER=$HERE/../../atheron/s10-trabalho-adb
LIB=/usr/local/lib/anvil-s10-adb
ACCESS=/etc/anvil/host-access.d/anvil-s10-adb.conf
EXPECTED=$ROOT/etc/anvil/isolation.expected
declare -A PORT=([personal]=15037 [clubpetro]=15038)
declare -A ADDRESSES=() GATEWAY=()
ROLES=(personal clubpetro)
MODE=apply
PENDING=0
CHANGED=0

die() { printf 'anvil-s10-adb: %s\n' "$2" >&2; exit "$1"; }
say() { printf '%s\n' "$*"; }
unit() { printf 'anvil-s10-adb-%s.service' "$1"; }

case "${1:-}" in
  "") ;;
  --check) MODE=check ;;
  --undo) MODE=undo ;;
  *) die 64 "usage: install.sh [--check|--undo]" ;;
esac
[ "$MODE" = check ] || [ -n "$ROOT" ] || [ "$(id -u)" = 0 ] || die 1 "run as root (or use --check)"

# Root must not run files that an unprivileged user can still change.
if [ -z "$ROOT" ] && [ "$MODE" != check ]; then
  for path in "$HERE" "$HERE/install.sh" "$HERE/anvil-s10-gate" "$BROKER"; do
    [ "$(stat -c %u "$path")" = 0 ] && (( (8#$(stat -c %a "$path") & 8#022) == 0 )) \
      || die 78 "$path is not root-owned or is writable by others: extract the package as root into /root (README)"
  done
fi

preconditions() {
  local role
  getent passwd anvil-s10 >/dev/null || die 78 \
    "user anvil-s10 is missing: useradd --system --user-group --home-dir /var/lib/anvil-s10 --shell /usr/sbin/nologin anvil-s10"
  [ -f "$EXPECTED" ] || die 78 "$EXPECTED is missing: run the bootstrap step 50 first"
  [ -f "$BROKER" ] || die 78 "$BROKER is missing: extract the whole package"
  for role in "${ROLES[@]}"; do
    ADDRESSES[$role]=$(sed -n "s/^rule input iifname=anvil-$role;ip\.saddr=\([0-9.]*\);ether\.saddr=[0-9a-f:]*;tcp\.dport=8443;accept\$/\1/p" \
      "$EXPECTED" | tr '\n' ' ' | sed 's/ $//')
    [ -n "${ADDRESSES[$role]}" ] || die 78 "no dev container of role $role in $EXPECTED"
    GATEWAY[$role]=$(ip -4 -o addr show dev "anvil-$role" | sed -n 's/.* inet \([0-9.]*\)\/.*/\1/p' | head -n 1) || true
    [ -n "${GATEWAY[$role]}" ] || die 78 "bridge anvil-$role has no IPv4 address"
  done
}

# put DEST MODE: write stdin to DEST when it differs.
put() {
  local dest=$ROOT$1 mode=$2 tmp
  tmp=$(mktemp)
  cat >"$tmp"
  if ! cmp -s "$tmp" "$dest" || [ "$(stat -c %a "$dest")" != "$mode" ]; then
    if [ "$MODE" = check ]; then
      say "would: write $1"
      PENDING=1
    else
      install -D -m "$mode" "$tmp" "$dest"
      say "wrote $1"
      CHANGED=1
    fi
  fi
  rm -f -- "$tmp"
}

env_file() {
  cat <<E
# Managed by anvil-s10-adb. Owner settings (work packages) go in /etc/anvil/s10-adb-$1.local.
ANVIL_S10_ROLE=$1
ANVIL_S10_LISTEN=${GATEWAY[$1]}:${PORT[$1]}
ANVIL_S10_ALLOW=${ADDRESSES[$1]}
E
}

unit_file() {
  cat <<E
# Managed by anvil-s10-adb.
[Unit]
Description=anvil S10: adb door for the $1 dev container (anvil-s10-gate)
Wants=anvil-s10.service network-online.target
After=anvil-s10.service network-online.target incus.service

[Service]
User=anvil-s10
EnvironmentFile=/etc/anvil/s10-adb-$1.env
EnvironmentFile=-/etc/anvil/s10-adb-$1.local
ExecStart=$LIB/anvil-s10-gate
Restart=on-failure
RestartSec=5
# second barrier after nftables: the kernel drops every other source of this unit
IPAddressDeny=any
IPAddressAllow=${ADDRESSES[$1]}
RestrictAddressFamilies=AF_UNIX AF_INET
InaccessiblePaths=-/var/lib/anvil-s10
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectProc=invisible
ProcSubset=pid
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
LockPersonality=yes
MemoryDenyWriteExecute=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
RestrictNamespaces=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service
CapabilityBoundingSet=
TasksMax=64
MemoryMax=256M
LimitNOFILE=1024

[Install]
WantedBy=multi-user.target
E
}

# The adb server alone, on a unix socket: the screen is scrcpy, which goes through the doors like any adb client.
# HOME holds the RSA key the phone already authorized; losing it means accepting a new one on a broken display.
server_unit() {
  cat <<'E'
# Managed by anvil-s10-adb.
[Unit]
Description=anvil: Galaxy S10 adb server (USB, unix socket only)
After=local-fs.target

[Service]
User=anvil-s10
Group=anvil-s10
ExecStart=/usr/bin/adb -L localfilesystem:/run/anvil-s10/adb.sock nodaemon server
Restart=always
RestartSec=5
KillMode=control-group
Environment=HOME=/var/lib/anvil-s10
Environment=ADB_MDNS=0
StateDirectory=anvil-s10
StateDirectoryMode=0700
RuntimeDirectory=anvil-s10
RuntimeDirectoryMode=0700
UMask=0077

NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
ProtectProc=invisible
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
ProtectHostname=yes
LockPersonality=yes
RestrictRealtime=yes
RestrictSUIDSGID=yes
RestrictNamespaces=yes
SystemCallArchitectures=native
SystemCallFilter=@system-service
CapabilityBoundingSet=
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK
# USB device nodes only; no PrivateDevices, adb needs /dev/bus/usb
DevicePolicy=closed
DeviceAllow=char-usb_device rw

[Install]
WantedBy=multi-user.target
E
}

udev_rule() {
  cat <<'E'
# Samsung Galaxy S10 (04e8:6860, MTP+ADB): only the anvil-s10 service user may open the USB node.
SUBSYSTEM=="usb", ATTR{idVendor}=="04e8", ATTR{idProduct}=="6860", MODE="0660", GROUP="anvil-s10"
E
}

# The adb server runs outside the containers' firewall. It needs USB and loopback, never the network.
server_dropin() {
  cat <<E
# Managed by anvil-s10-adb.
[Service]
IPAddressDeny=any
IPAddressAllow=localhost
E
}

access_file() {
  local role
  say "# Managed by anvil-s10-adb: read by bootstrap step 50 (ROLE,PORT). Addresses come from the bootstrap."
  for role in "${ROLES[@]}"; do say "$role,${PORT[$role]}"; done
}

firewall_status() {
  local role address
  for role in "${ROLES[@]}"; do
    for address in ${ADDRESSES[$role]}; do
      grep -qE "^rule input iifname=anvil-$role;ip\.saddr=${address//./\\.};.*;tcp\.dport=${PORT[$role]};accept\$" "$EXPECTED" && continue
      say "PENDING: port ${PORT[$role]} is closed for $address: apply the step 50 patch and run step 50 again (README)"
      PENDING=1
    done
  done
}

undo() {
  local role
  for role in "${ROLES[@]}"; do
    [ ! -f "$ROOT/etc/systemd/system/$(unit "$role")" ] || systemctl disable --now "$(unit "$role")"
    rm -f -- "$ROOT/etc/systemd/system/$(unit "$role")" "$ROOT/etc/anvil/s10-adb-$role.env"
  done
  rm -f -- "$ROOT$ACCESS" "$ROOT$LIB/anvil-s10-gate" "$ROOT$LIB/s10_broker.py"
  [ ! -d "$ROOT$LIB" ] || rmdir --ignore-fail-on-non-empty "$ROOT$LIB"
  local dropin=$ROOT/etc/systemd/system/anvil-s10.service.d/50-adb-door.conf restart=0
  if [ -f "$dropin" ]; then rm -f -- "$dropin"; restart=1; fi
  systemctl daemon-reload
  [ "$restart" = 0 ] || systemctl restart anvil-s10.service
  say "removed. Run bootstrap step 50 again to take the port rules out of the firewall."
}

main() {
  local role
  if [ "$MODE" = undo ]; then undo; return; fi
  preconditions
  put "/etc/udev/rules.d/51-anvil-s10.rules" 644 < <(udev_rule)
  if [ "$MODE" = apply ] && [ "$CHANGED" = 1 ]; then udevadm control --reload; fi
  put "/etc/systemd/system/anvil-s10.service" 644 < <(server_unit)
  put "/etc/systemd/system/anvil-s10.service.d/50-adb-door.conf" 644 < <(server_dropin)
  if [ "$MODE" = apply ] && [ "$CHANGED" = 1 ]; then
    systemctl daemon-reload
    systemctl enable anvil-s10.service
    systemctl restart anvil-s10.service
  fi
  put "$LIB/anvil-s10-gate" 755 <"$HERE/anvil-s10-gate"
  put "$LIB/s10_broker.py" 644 <"$BROKER"
  put "$ACCESS" 644 < <(access_file)
  for role in "${ROLES[@]}"; do
    put "/etc/anvil/s10-adb-$role.env" 644 < <(env_file "$role")
    put "/etc/systemd/system/$(unit "$role")" 644 < <(unit_file "$role")
  done
  if [ "$MODE" = apply ] && [ "$CHANGED" = 1 ]; then
    systemctl daemon-reload
    for role in "${ROLES[@]}"; do
      systemctl enable "$(unit "$role")"
      systemctl restart "$(unit "$role")"
    done
  elif [ "$MODE" = apply ]; then
    for role in "${ROLES[@]}"; do systemctl enable --now "$(unit "$role")"; done
  fi
  firewall_status
  if [ "$MODE" = check ] && [ "$PENDING" = 1 ]; then exit 10; fi
}

main
