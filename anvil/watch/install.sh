#!/usr/bin/env bash
# Host side (anvil, root) of the S10's external watchdog: a restricted SSH account that only answers "am I well?".
#   install.sh <s10-key.pub> <sources>   install / update (idempotent). Sources: addresses or networks the S10 comes
#                                        from, separated by commas (its tailnet address and the LAN)
#   install.sh --check                   read only: exit 0 installed, 10 pending
#   install.sh --undo                    remove the account, its key, the sshd drop-in and the script
# Exit codes: 0 ok, 1 error, 10 pending (--check), 64 usage.
set -euo pipefail
if [ "${ANVIL_TEST_MODE:-}" != 1 ]; then PATH=/usr/sbin:/usr/bin:/sbin:/bin; export PATH; ROOT=""; else ROOT=${ANVIL_ROOT:?}; fi
umask 022

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
ACCOUNT=anvil-s10-watch
SCRIPT=/usr/local/sbin/anvil-s10-watch
DROPIN=/etc/ssh/sshd_config.d/20-anvil-s10-watch.conf
KEYS=/etc/ssh/authorized_keys.d/$ACCOUNT   # AuthorizedKeysFile of the bootstrap (step 10)

die() { printf 'anvil-s10-watch: %s\n' "$2" >&2; exit "$1"; }
usage() { die 64 "$1 (usage: install.sh <s10-key.pub> <sources> | --check | --undo)"; }
need_root() { [ -n "$ROOT" ] || [ "$(id -u)" = 0 ] || die 1 "run as root"; }

dropin() {
  cat <<E
# Managed by anvil/watch/install.sh (galaxy-s10). The key in $KEYS holds the limits: source, no terminal,
# no forwarding and one forced command. Undo: install.sh --undo.
AllowUsers $ACCOUNT
E
}

check() {
  local pending=0
  cmp -s "$HERE/anvil-s10-watch" "$ROOT$SCRIPT" || { echo "PENDING: $SCRIPT"; pending=10; }
  dropin | cmp -s - "$ROOT$DROPIN" || { echo "PENDING: $DROPIN"; pending=10; }
  [ -s "$ROOT$KEYS" ] || { echo "PENDING: $KEYS"; pending=10; }
  getent passwd "$ACCOUNT" >/dev/null || { echo "PENDING: account $ACCOUNT"; pending=10; }
  return "$pending"
}

undo() {
  need_root
  rm -f -- "$ROOT$DROPIN"
  sshd -t
  systemctl reload ssh
  rm -f -- "$ROOT$KEYS" "$ROOT$SCRIPT"
  if getent passwd "$ACCOUNT" >/dev/null; then userdel "$ACCOUNT"; fi
  echo "removed"
}

apply() {
  local key sources=$2
  [ -r "$1" ] || usage "cannot read $1"
  key=$(cat -- "$1")
  # one bare key: a second line or an option (command=, from=) would escape the limits written below
  [[ $key =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+(\ [A-Za-z0-9@._-]+)?$ ]] || usage "$1 must hold exactly one ssh-ed25519 public key"
  [[ $sources =~ ^[0-9a-f.:/]+(,[0-9a-f.:/]+)*$ ]] || usage "invalid source list"
  need_root

  install -D -m 755 "$HERE/anvil-s10-watch" "$ROOT$SCRIPT"
  # /bin/sh because sshd runs the forced command through the login shell; no password, no home
  getent passwd "$ACCOUNT" >/dev/null ||
    useradd --system --user-group --no-create-home --home-dir / --shell /bin/sh "$ACCOUNT"
  printf 'from="%s",restrict,command="%s" %s\n' "$sources" "$SCRIPT" "$key" >"$ROOT$KEYS.new"
  chmod 644 "$ROOT$KEYS.new"
  mv -f -- "$ROOT$KEYS.new" "$ROOT$KEYS"

  if ! dropin | cmp -s - "$ROOT$DROPIN"; then
    dropin >"$ROOT$DROPIN"
    if ! sshd -t; then
      rm -f -- "$ROOT$DROPIN"
      die 1 "sshd refused the new configuration; it was removed and sshd was not touched"
    fi
    systemctl reload ssh   # never restart: open sessions stay up
  fi
  echo "installed: $ACCOUNT answers $sources"
}

case "${1:-}" in
  --check) check ;;
  --undo) undo ;;
  "" | -*) usage "missing arguments" ;;
  *) [ $# = 2 ] || usage "expected a key and a source list"; apply "$1" "$2" ;;
esac
