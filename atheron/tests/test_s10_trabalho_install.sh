#!/bin/bash
# Tests for atheron/user-step-s10-trabalho.sh, s10-trabalho, s10-adb and s10-run (temp root, fake system commands).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
A=$HERE/..
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/root"
export CALLS=$T/calls GROUPS_DB=$T/groups
fail=0 n=0
ok() { n=$((n + 1)); if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail + 1)); fi; }
# fake getent over a tiny groups file; clubpetro uid 1002, claude 1001
cat > "$T/bin/getent" <<'EOF'
#!/bin/sh
case "$1 $2" in
"passwd clubpetro") echo "clubpetro:x:1002:1003::/home/clubpetro:/bin/bash" ;;
"passwd claude") echo "claude:x:1001:1002::/home/claude:/bin/bash" ;;
"group s10-trabalho") grep '^s10-trabalho:' "$GROUPS_DB" 2>/dev/null || exit 2 ;;
"group cerberus-s10") grep '^cerberus-s10:' "$GROUPS_DB" 2>/dev/null || echo "cerberus-s10:x:977:claude" ;;
*) exit 2 ;;
esac
EOF
# shellcheck disable=SC2016  # literal variables in the fakes
printf '#!/bin/sh\necho "groupadd $*" >> "$CALLS"\necho "s10-trabalho:x:990:" >> "$GROUPS_DB"\n' > "$T/bin/groupadd"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "usermod $*" >> "$CALLS"\nsed -i "s/^s10-trabalho:x:990:.*/s10-trabalho:x:990:$3/" "$GROUPS_DB"\n' > "$T/bin/usermod"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "gpasswd $*" >> "$CALLS"\n' > "$T/bin/gpasswd"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "groupdel $*" >> "$CALLS"\nsed -i "/^s10-trabalho:/d" "$GROUPS_DB"\n' > "$T/bin/groupdel"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "systemctl $*" >> "$CALLS"\ncase "$1" in is-active) [ -n "${FAKE_ACTIVE:-}" ] ;; is-enabled) exit 1 ;; show) case "$*" in *RuntimeMaxUSec*) echo "${FAKE_RUNTIMEMAX:-8h}" ;; *) echo "Wed 2026-11-25 10:00:00 -03" ;; esac ;; esac\n' > "$T/bin/systemctl"
# fake visudo: refuses a file without NOPASSWD (stands for "invalid")
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "visudo $*" >> "$CALLS"\ngrep -q NOPASSWD "$2"\n' > "$T/bin/visudo"
chmod +x "$T"/bin/*
export S10_ALLOW_NONROOT=1 S10_TRABALHO_ROOT=$T/root S10_SKIP_TESTS=1 S10_GETENT=$T/bin/getent S10_GROUPADD=$T/bin/groupadd \
    S10_USERMOD=$T/bin/usermod S10_GPASSWD=$T/bin/gpasswd S10_GROUPDEL=$T/bin/groupdel S10_SYSTEMCTL=$T/bin/systemctl \
    S10_VISUDO=$T/bin/visudo
R=$T/root
inst() { : > "$CALLS"; bash "$A/user-step-s10-trabalho.sh" "$@" > "$T/out" 2>&1; }

inst; rc=$?
ok "install exits 0" "[ $rc -eq 0 ]"
ok "group created, work account added" "grep -qx 'groupadd --system s10-trabalho' '$CALLS' && grep -qx 'usermod -aG s10-trabalho clubpetro' '$CALLS'"
ok "work account NOT added to cerberus-s10" "! grep -q 'cerberus-s10 clubpetro\|-aG cerberus-s10' '$CALLS'"
ok "broker, commands and unit installed" "cmp -s '$A/s10-trabalho-adb' '$R/usr/local/sbin/s10-trabalho-adb' && [ -x '$R/usr/local/bin/s10-adb' ] && [ -x '$R/usr/local/bin/s10-run' ] && [ -x '$R/usr/local/bin/s10-trabalho' ] && cmp -s '$A/s10-trabalho-adb.service' '$R/etc/systemd/system/s10-trabalho-adb.service'"
ok "defaults: numeric uid of the work account; tcpip, VNC and sshd denied" "grep -qx 'S10_TRABALHO_UIDS=1002' '$R/etc/default/s10-trabalho' && grep -qx 'S10_TRABALHO_DENY_TCP=\"5555 5900 8022\"' '$R/etc/default/s10-trabalho'"
ok "sudoers: only restart/stop of the unit, for claude, 0440, validated" "grep -qx 'claude ALL=(root) NOPASSWD: /usr/bin/systemctl restart s10-trabalho-adb.service, /usr/bin/systemctl stop s10-trabalho-adb.service' '$R/etc/sudoers.d/s10-trabalho' && [ \"\$(stat -c %a '$R/etc/sudoers.d/s10-trabalho')\" = 440 ] && grep -q '^visudo -cf' '$CALLS'"
ok "unit is not enabled nor started (window closed)" "! grep -qE 'systemctl (enable|start|restart)' '$CALLS' && grep -qx 'systemctl daemon-reload' '$CALLS'"
# guardian ports come from its config; the owner's package list survives a reinstall
mkdir -p "$R/etc/default"; printf 'S10_VNC_PORT=5901\nS10_SSH_PORT=8222\n' > "$R/etc/default/cerberus-s10"
echo 'S10_TRABALHO_PACOTES="br.com.empresa"' >> "$R/etc/default/s10-trabalho"
inst; rc=$?
ok "deny list follows the guardian's ports" "grep -qx 'S10_TRABALHO_DENY_TCP=\"5555 5901 8222\"' '$R/etc/default/s10-trabalho'"
ok "package list kept across reinstalls" "grep -qx 'S10_TRABALHO_PACOTES=\"br.com.empresa\"' '$R/etc/default/s10-trabalho'"
ok "idempotent: group and membership not redone" "[ $rc -eq 0 ] && ! grep -q groupadd '$CALLS' && ! grep -q usermod '$CALLS'"
S10_WORK_USER=claude inst; rc=$?
ok "work and personal account must differ" "[ $rc -eq 2 ]"
S10_WORK_USER=root inst; rc=$?
ok "root as work account refused" "[ $rc -eq 2 ]"
S10_WORK_USER=ninguem inst; rc=$?
ok "missing work account refused" "[ $rc -eq 2 ] && grep -q 'não existe' '$T/out'"
# an invalid sudoers never goes live
rm -f "$R/etc/sudoers.d/s10-trabalho"
S10_PERSONAL_USER=claude S10_VISUDO=/bin/false inst; rc=$?
ok "sudoers refused by visudo: not installed, exit 1" "[ $rc -ne 0 ] && [ ! -e '$R/etc/sudoers.d/s10-trabalho' ]"
inst
inst --check; rc=$?
ok "check passes after install" "[ $rc -eq 0 ] && grep -q 'clubpetro fora do grupo cerberus-s10' '$T/out' && grep -q 'janela fechada' '$T/out'"
# --sempre: permanent mode
inst --sempre; rc=$?
ok "sempre: drop-in without the 8 h limit, restart on failure, no hard Requires" "[ $rc -eq 0 ] && cmp -s '$A/s10-trabalho-adb-sempre.conf' '$R/etc/systemd/system/s10-trabalho-adb.service.d/10-sempre.conf' && grep -qx 'RuntimeMaxSec=infinity' '$A/s10-trabalho-adb-sempre.conf' && grep -qx 'Restart=on-failure' '$A/s10-trabalho-adb-sempre.conf' && grep -qx 'Requires=' '$A/s10-trabalho-adb-sempre.conf' && grep -qx 'Wants=cerberus-s10.service' '$A/s10-trabalho-adb-sempre.conf'"
ok "sempre: boot link via add-wants, daemon-reload before it, restart to apply" "grep -qx 'systemctl add-wants multi-user.target s10-trabalho-adb.service' '$CALLS' && grep -qx 'systemctl restart s10-trabalho-adb.service' '$CALLS' && [ \"\$(grep -n -m1 daemon-reload '$CALLS' | cut -d: -f1)\" -lt \"\$(grep -n add-wants '$CALLS' | cut -d: -f1)\" ]"
ok "sempre: profile.d installed" "cmp -s '$A/s10-trabalho-profile.sh' '$R/etc/profile.d/s10-trabalho-adb.sh'"
ok "sempre: group membership and sudoers untouched" "! grep -q 'usermod\|gpasswd' '$CALLS'"
inst --check; rc=$?
ok "check in sempre mode fails without the boot link (fake systemctl made no link)" "[ $rc -ne 0 ] && grep -q 'modo SEMPRE' '$T/out' && grep -q 'FALTA:  não sobe no boot' '$T/out'"
mkdir -p "$R/etc/systemd/system/multi-user.target.wants"; ln -sf /x "$R/etc/systemd/system/multi-user.target.wants/s10-trabalho-adb.service"
FAKE_ACTIVE=1 inst --check; rc=$?
ok "check in sempre mode passes with link and active unit" "[ $rc -eq 0 ] && grep -q 'sobe no boot' '$T/out' && grep -q 'intermediário ativo' '$T/out'"
inst --sempre; rc=$?
ok "sempre is idempotent" "[ $rc -eq 0 ]"
inst --sempre-undo; rc=$?
ok "sempre-undo removes drop-in, boot link and profile.d, stops the unit, keeps the base install" "[ $rc -eq 0 ] && [ ! -e '$R/etc/systemd/system/s10-trabalho-adb.service.d' ] && [ ! -L '$R/etc/systemd/system/multi-user.target.wants/s10-trabalho-adb.service' ] && [ ! -e '$R/etc/profile.d/s10-trabalho-adb.sh' ] && grep -q 'systemctl stop s10-trabalho-adb.service' '$CALLS' && [ -e '$R/usr/local/sbin/s10-trabalho-adb' ]"
inst --check; rc=$?
ok "check back in window mode passes" "[ $rc -eq 0 ] && grep -q 'modo JANELA' '$T/out'"
inst --undo; rc=$?
ok "undo removes files, sudoers and the group" "[ $rc -eq 0 ] && [ ! -e '$R/usr/local/sbin/s10-trabalho-adb' ] && [ ! -e '$R/etc/sudoers.d/s10-trabalho' ] && grep -qx 'groupdel s10-trabalho' '$CALLS' && grep -q 'systemctl stop s10-trabalho-adb.service' '$CALLS'"

ok "sempre before the base install is refused" "! bash '$A/user-step-s10-trabalho.sh' --sempre > '$T/out' 2>&1 && grep -q 'instale antes' '$T/out'"
inst; inst --sempre; inst --undo
ok "full undo also removes the sempre files" "[ ! -e '$R/etc/profile.d/s10-trabalho-adb.sh' ] && [ ! -e '$R/etc/systemd/system/s10-trabalho-adb.service.d' ]"

# s10-trabalho (window control)
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "sudo $*" >> "$CALLS"\nshift; exec "$@"\n' > "$T/bin/sudo"; chmod +x "$T/bin/sudo"
win() { : > "$CALLS"; S10_SUDO=$T/bin/sudo S10_JOURNALCTL=$T/bin/systemctl bash "$A/s10-trabalho" "$@" > "$T/out" 2>&1; }
win liga
ok "liga: sudo -n restart of the unit" "grep -qx 'sudo -n $T/bin/systemctl restart s10-trabalho-adb.service' '$CALLS'"
win desliga
ok "desliga: sudo -n stop" "grep -qx 'sudo -n $T/bin/systemctl stop s10-trabalho-adb.service' '$CALLS'"
FAKE_ACTIVE=1 win status
ok "status open shows since when" "grep -q 'ABERTO desde Wed 2026-11-25' '$T/out'"
win status
ok "status closed" "grep -q 'fechado' '$T/out'"
FAKE_ACTIVE=1 FAKE_RUNTIMEMAX=infinity win status
ok "status in sempre mode says SEMPRE" "grep -q 'SEMPRE ligado' '$T/out'"
FAKE_RUNTIMEMAX=infinity win status
ok "status in sempre mode, stopped" "grep -q 'SEMPRE (modo permanente), mas parado' '$T/out'"
win log 5
ok "log reads the journal of the unit" "grep -q -- '-u s10-trabalho-adb.service -n 5' '$CALLS'"

# s10-adb / s10-run (work account side)
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "adb $ADB_SERVER_SOCKET port=${ANDROID_ADB_SERVER_PORT:-} $*" >> "$CALLS"\n' > "$T/bin/fakeadb"; chmod +x "$T/bin/fakeadb"
: > "$CALLS"
S10_TRABALHO_SOCKET=$T/nope.sock S10_ADB_BIN=$T/bin/fakeadb sh "$A/s10-adb" devices > "$T/out" 2>&1; rc=$?
ok "s10-adb with the window closed: clear message, exit 69, no adb" "[ $rc -eq 69 ] && grep -q 's10-trabalho liga' '$T/out' && [ ! -s '$CALLS' ]"
python3 -c "import socket,sys; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1])" "$T/b.sock"
ANDROID_ADB_SERVER_PORT=5038 S10_TRABALHO_SOCKET=$T/b.sock S10_ADB_BIN=$T/bin/fakeadb sh "$A/s10-adb" install app.apk; rc=$?
ok "s10-adb: broker socket, account's own port ignored" "[ $rc -eq 0 ] && grep -qx 'adb localfilesystem:$T/b.sock port= install app.apk' '$CALLS'"
: > "$CALLS"
ANDROID_ADB_SERVER_PORT=5038 S10_TRABALHO_SOCKET=$T/b.sock sh "$A/s10-run" "$T/bin/fakeadb" devices; rc=$?
ok "s10-run runs the command with the broker socket" "[ $rc -eq 0 ] && grep -qx 'adb localfilesystem:$T/b.sock port= devices' '$CALLS'"
sh "$A/s10-run" > /dev/null 2>&1; rc=$?
ok "s10-run without a command: usage" "[ $rc -eq 2 ]"
ok "unit: unix sockets only, no restart, 8 h window, not WantedBy" "grep -qx 'RestrictAddressFamilies=AF_UNIX' '$A/s10-trabalho-adb.service' && grep -qx 'IPAddressDeny=any' '$A/s10-trabalho-adb.service' && grep -qx 'RuntimeMaxSec=8h' '$A/s10-trabalho-adb.service' && grep -qx 'Restart=no' '$A/s10-trabalho-adb.service' && ! grep -q WantedBy '$A/s10-trabalho-adb.service'"

# /etc/profile.d snippet: only for the work group, opt-outs, precedence left to adb (ANDROID_ADB_SERVER_PORT untouched)
# shellcheck disable=SC2016
printf '#!/bin/sh\n[ "$1" = -Gn ] && echo "${FAKE_GROUPS:-users}"\n' > "$T/bin/id"; chmod +x "$T/bin/id"
mkdir -p "$T/home"
# shellcheck disable=SC2016  # the inner script is single-quoted on purpose
prof() { env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" "$@" sh -c '. "$1"; echo "SOCK=${ADB_SERVER_SOCKET:-unset} PORT=${ANDROID_ADB_SERVER_PORT:-unset}"' sh "$A/s10-trabalho-profile.sh"; }
ok "profile.d: member gets the broker socket, even before it exists" "[ \"\$(prof FAKE_GROUPS='clubpetro s10-trabalho')\" = 'SOCK=localfilesystem:/run/s10-trabalho/adb.sock PORT=unset' ]"
ok "profile.d: non-member gets nothing" "[ \"\$(prof FAKE_GROUPS='claude cerberus-s10')\" = 'SOCK=unset PORT=unset' ]"
ok "profile.d: group name must match exactly" "[ \"\$(prof FAKE_GROUPS='s10-trabalho-x xs10-trabalho')\" = 'SOCK=unset PORT=unset' ]"
ok "profile.d: S10_TRABALHO_OFF opts out" "[ \"\$(prof FAKE_GROUPS=s10-trabalho S10_TRABALHO_OFF=1)\" = 'SOCK=unset PORT=unset' ]"
mkdir -p "$T/home/.config"; : > "$T/home/.config/s10-trabalho.off"
ok "profile.d: ~/.config/s10-trabalho.off opts out" "[ \"\$(prof FAKE_GROUPS=s10-trabalho)\" = 'SOCK=unset PORT=unset' ]"
rm -f "$T/home/.config/s10-trabalho.off"
ok "profile.d: leaves the account's own ANDROID_ADB_SERVER_PORT alone" "[ \"\$(prof FAKE_GROUPS=s10-trabalho ANDROID_ADB_SERVER_PORT=5038)\" = 'SOCK=localfilesystem:/run/s10-trabalho/adb.sock PORT=5038' ]"
ok "profile.d: a socket already set is kept" "[ \"\$(prof FAKE_GROUPS=s10-trabalho ADB_SERVER_SOCKET=localfilesystem:/x)\" = 'SOCK=localfilesystem:/x PORT=unset' ]"
ok "profile.d: no output, also under dash-style sh -e" "[ -z \"\$(env -i PATH='$T/bin:/usr/bin:/bin' HOME='$T/home' FAKE_GROUPS=s10-trabalho sh -e -c '. \"\$1\"' sh '$A/s10-trabalho-profile.sh')\" ]"
echo "--- $n checks, $fail failed"
[ "$fail" -eq 0 ]
