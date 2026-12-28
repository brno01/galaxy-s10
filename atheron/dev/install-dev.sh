#!/bin/bash
# Prepares a development account on the atheron (e.g. claude) to test apps on the S10. No root: run AS that account,
# after root ran `user-step-s10.sh --dev-user <account>` (cerberus-s10 group).
#   bash install-dev.sh            install / update (idempotent)
#   bash install-dev.sh --check    show what is missing
#   bash install-dev.sh --undo     remove what this script installed
# Installs:
#   ~/.local/bin/adb                      guard in front of /usr/bin/adb (refuses kill-server, tcpip, -a, ...)
#   ~/.local/bin/s10-acordar              turns the S10 screen on
#   ~/.config/dev/env.d/s10-adb.sh        ADB_SERVER_SOCKET -> the cerberus-s10 socket (sourced by ~/.bashrc)
#   ~/.config/environment.d/s10-adb.conf  the same for systemd --user services
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
BIN=${S10_DEV_BIN:-$HOME/.local/bin}
ENVD=${S10_DEV_ENVD:-$HOME/.config/dev/env.d}
ENVIRONMENTD=${S10_DEV_ENVIRONMENTD:-$HOME/.config/environment.d}
SOCK=${S10_ADB_SOCK:-/run/cerberus-s10/adb.sock}

[ "$(id -u)" -ne 0 ] || { echo "rode como a conta de desenvolvimento (ex.: claude), não como root"; exit 1; }

check() {
    local rc=0
    ok() { echo "ok:     $*"; }
    bad() { echo "FALTA:  $*"; rc=1; }
    if id -nG | tr ' ' '\n' | grep -qx cerberus-s10; then ok "grupo cerberus-s10 nesta sessão"
    elif id -nG "$(id -un)" | tr ' ' '\n' | grep -qx cerberus-s10; then bad "grupo cerberus-s10 já concedido, mas esta sessão é anterior: faça login de novo"
    else bad "grupo cerberus-s10 (root: bash user-step-s10.sh --dev-user $(id -un))"; fi
    if [ -r "$SOCK" ] && [ -w "$SOCK" ]; then ok "socket do adb $SOCK"; else bad "acesso ao socket $SOCK"; fi
    if cmp -s "$HERE/adb" "$BIN/adb"; then ok "$BIN/adb (proteção)"; else bad "$BIN/adb"; fi
    if cmp -s "$HERE/s10-acordar" "$BIN/s10-acordar"; then ok "$BIN/s10-acordar"; else bad "$BIN/s10-acordar"; fi
    if cmp -s "$HERE/s10-adb.env.sh" "$ENVD/s10-adb.sh"; then ok "$ENVD/s10-adb.sh"; else bad "$ENVD/s10-adb.sh"; fi
    return "$rc"
}

# systemd --user only rereads environment.d on a daemon-reload (or at its next start)
reload_user_env() {
    systemctl --user daemon-reload 2>/dev/null ||
        echo "aviso: o systemd --user desta conta não respondeu; os serviços dela só veem a mudança quando ele reiniciar (sem sessão? root: loginctl enable-linger $(id -un))."
}

case "${1:-}" in
--check) check; exit $? ;;
--undo)
    cmp -s "$HERE/adb" "$BIN/adb" && rm -f "$BIN/adb"
    [ -e "$BIN/adb.antes-s10" ] && [ ! -e "$BIN/adb" ] && mv "$BIN/adb.antes-s10" "$BIN/adb"
    rm -f "$BIN/s10-acordar" "$ENVD/s10-adb.sh" "$ENVIRONMENTD/s10-adb.conf"
    reload_user_env
    echo "removido (o grupo cerberus-s10 continua: root, user-step-s10.sh --dev-user-undo $(id -un))."
    exit 0 ;;
'') ;;
*) echo "uso: $0 [--check|--undo]" >&2; exit 2 ;;
esac

mkdir -p "$BIN" "$ENVD" "$ENVIRONMENTD"
# an adb that is not ours (an older copy of the guard is fine) is kept once as adb.antes-s10
if [ -e "$BIN/adb" ] && ! grep -q 'cerberus-s10 adb server' "$BIN/adb" 2>/dev/null && [ ! -e "$BIN/adb.antes-s10" ]; then
    mv "$BIN/adb" "$BIN/adb.antes-s10"
fi
install -m 0755 "$HERE/adb" "$BIN/adb"
install -m 0755 "$HERE/s10-acordar" "$BIN/s10-acordar"
# systemd --user services and anything they start (not only interactive shells) see the socket too
printf 'ADB_SERVER_SOCKET=localfilesystem:%s\n' "$SOCK" > "$ENVIRONMENTD/s10-adb.conf"
install -m 0644 "$HERE/s10-adb.env.sh" "$ENVD/s10-adb.sh"
reload_user_env
if id -nG "$(id -un)" | tr ' ' '\n' | grep -qx cerberus-s10; then
    echo "pronto: adb do S10 nesta conta."
    id -nG | tr ' ' '\n' | grep -qx cerberus-s10 || echo "o adb no terminal vale a partir do próximo login (ou já: sg cerberus-s10 -c 'adb devices')."
else
    echo "instalado, mas esta conta ainda não está no grupo cerberus-s10 (root: user-step-s10.sh --dev-user $(id -un))."
fi
