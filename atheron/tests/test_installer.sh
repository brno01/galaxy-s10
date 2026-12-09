#!/bin/bash
# Tests for the --vnc-key and --tunnel-key modes of user-step-s10.sh (non-root, temp dirs, no systemctl).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
INST=$HERE/../user-step-s10.sh
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
export S10_ALLOW_NONROOT=1 S10_ETC="$T/etc" S10_CREDSTORE="$T/credstore" S10_TUNNEL_HOME="$T/home"
fail=0 n=0
ok() { n=$((n + 1)); if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail + 1)); fi; }
KEYC=$T/credstore/atheron-s10.vnc-access-key
PWC=$T/credstore/atheron-s10.vnc-password
KEY=Ab3-xyz_9.key~
printf '%s\n' "$KEY" | bash "$INST" --vnc-key > "$T/out" 2> "$T/err"; rc=$?
ok "vnc-key exits 0" "[ $rc -eq 0 ]"
ok "vnc-key file in the credstore 0600 with the key" "[ \"\$(stat -c %a '$KEYC')\" = 600 ] && [ \"\$(cat '$KEYC')\" = '$KEY' ]"
ok "key never printed" "! grep -q -- '$KEY' '$T/out' '$T/err'"
ok "credstore dir 0700" "[ \"\$(stat -c %a '$T/credstore')\" = 700 ]"
ok "the old directory is not created or written" "[ ! -e '$T/etc' ]"
ok "no temporary file left in the credstore" "[ \$(ls -A '$T/credstore' | wc -l) -eq 1 ]"
printf 'bad key; reboot\n' | bash "$INST" --vnc-key > "$T/out" 2> "$T/err"; rc=$?
ok "invalid key rejected" "[ $rc -ne 0 ] && grep -q inválida '$T/err'"
ok "invalid key leaves the old one" "[ \"\$(cat '$KEYC')\" = '$KEY' ]"
printf '' | bash "$INST" --vnc-key > /dev/null 2>&1; rc=$?
ok "empty key rejected" "[ $rc -ne 0 ]"

# F3: the writer only touches the credstore (temp file INSIDE it, fsync, rename), never the old path
mkdir -p "$T/etc" "$T/fbin"
ln -s "$KEYC" "$T/etc/vnc-access-key"
KEY2=Zz9-new_key.2~
# shellcheck disable=SC2016  # literals expand in the fakes
printf '#!/bin/sh\necho "mv $*" >> "$LOG_W"\nexec /bin/mv "$@"\n' > "$T/fbin/mv"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "sync $*" >> "$LOG_W"\nexec /bin/sync "$@"\n' > "$T/fbin/sync"
chmod +x "$T"/fbin/*
export LOG_W=$T/wcalls; : > "$LOG_W"
printf '%s\n' "$KEY2" | PATH="$T/fbin:$PATH" bash "$INST" --vnc-key > "$T/out" 2> "$T/err"; rc=$?
ok "vnc-key with the compat link in place exits 0" "[ $rc -eq 0 ]"
ok "the compat link is still a link to the credstore file" "[ -L '$T/etc/vnc-access-key' ] && [ \"\$(readlink '$T/etc/vnc-access-key')\" = '$KEYC' ]"
ok "the new value is readable through the link and in the credstore" "[ \"\$(cat '$T/etc/vnc-access-key')\" = '$KEY2' ] && [ \"\$(cat '$KEYC')\" = '$KEY2' ]"
ok "rename source is a temp file inside the credstore and the target is the credstore file" "grep -q \"^mv -f $T/credstore/\\.[^ ]* $KEYC\\\$\" '$LOG_W'"
ok "the old path is never a rename target" "! grep -q 'vnc-access-key\$' '$LOG_W' || ! grep -q ' $T/etc/' '$LOG_W'"
ok "the file is fsynced before the rename and the directory after" "grep -q '^sync $T/credstore/\\.' '$LOG_W' && grep -qx 'sync $T/credstore' '$LOG_W'"
rm -f "$T/etc/vnc-access-key"

# F3: refuse while the secret is still only at the old path as a plain file (the credstore step runs first)
rm -rf "$T/credstore"
printf 'old-plain\n' > "$T/etc/vnc-access-key"; chmod 600 "$T/etc/vnc-access-key"
printf '%s\n' "$KEY" | bash "$INST" --vnc-key > "$T/out" 2> "$T/err"; rc=$?
ok "vnc-key refuses while only the old plain file exists" "[ $rc -ne 0 ] && grep -q 'reorg/user-step-reorg-credstore.sh --apply --grupo g1b' '$T/err' && grep -q '/opt/atheron/src' '$T/err'"
ok "the refusal names the secret, not its value" "grep -q 'vnc-access-key' '$T/err' && ! grep -q -- '$KEY' '$T/out' '$T/err'"
ok "the refusal creates nothing in the credstore and leaves the old file alone" "[ ! -e '$T/credstore' ] && [ \"\$(cat '$T/etc/vnc-access-key')\" = old-plain ]"
rm -f "$T/etc/vnc-access-key"

# --check reports where each secret lives (paths and modes only)
chk() { PATH="$T/fbin:$PATH" bash "$INST" --check > "$T/chk" 2>&1; }
SECRET_PW=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 12)
mkdir -p "$T/credstore"; chmod 700 "$T/credstore"
printf '%s\n' "$KEY" > "$KEYC"; chmod 600 "$KEYC"
printf '%s\n' "$SECRET_PW" > "$PWC"; chmod 600 "$PWC"
chk
ok "check: both secrets reported in the credstore (paths)" "grep -q 'ok: .*senha do VNC.*$PWC' '$T/chk' && grep -q 'ok: .*chave de acesso.*$KEYC' '$T/chk'"
ok "check: no secret value in the output" "! grep -q -- '$SECRET_PW' '$T/chk' && ! grep -q -- '$KEY' '$T/chk'"
rm -f "$PWC"; printf 'old-plain\n' > "$T/etc/vnc-password"; chmod 600 "$T/etc/vnc-password"
chk
ok "check: secret only at the old path as a plain file is flagged with the fix" "grep -q 'FALTA: .*vnc-password' '$T/chk' && grep -q 'grupo g1b' '$T/chk'"
ln -sf "$PWC" "$T/etc/vnc-password"; printf '%s\n' "$SECRET_PW" > "$PWC"; chmod 600 "$PWC"
chk
ok "check: the old path as a compat link is fine" "grep -q 'link de compatibilidade' '$T/chk' && ! grep -q 'FALTA: .*vnc-password' '$T/chk'"
rm -f "$T/etc/vnc-password"; printf 'fork\n' > "$T/etc/vnc-password"
chk
ok "check: a plain file beside the credstore file (a fork) is flagged" "grep -q 'FALTA: .*vnc-password.*arquivo comum' '$T/chk'"
rm -f "$T/etc/vnc-password"

# provisioning (install path): generate the password only when missing, into the credstore, nothing printed
# shellcheck disable=SC1090  # the installer path is a variable
prov() { ( set -e; S10_TEST_LIB=1 source "$INST"; provision_secrets ) > "$T/out" 2> "$T/err"; }
rm -rf "${T:?}/credstore" "${T:?}/etc"
prov; rc=$?
ok "provision on a clean host exits 0" "[ $rc -eq 0 ]"
ok "provision creates the credstore dir 0700 and an empty key file 0600" "[ \"\$(stat -c %a '$T/credstore')\" = 700 ] && [ -f '$KEYC' ] && [ ! -s '$KEYC' ] && [ \"\$(stat -c %a '$KEYC')\" = 600 ]"
ok "provision generates an 8-character password 0600 in the credstore" "[ \"\$(stat -c %a '$PWC')\" = 600 ] && grep -qE '^[A-Za-z0-9]{8}\$' '$PWC'"
ok "provision prints no secret" "! grep -qf '$PWC' '$T/out' '$T/err'"
ok "provision never creates the old directory" "[ ! -e '$T/etc' ]"
cp "$PWC" "$T/pw.before"
prov
ok "provision keeps an existing password (idempotent)" "cmp -s '$T/pw.before' '$PWC'"
mkdir -p "$T/etc"; printf 'old-plain\n' > "$T/etc/vnc-password"; rm -f "$PWC"
prov; rc=$?
ok "provision refuses while the password is only at the old path" "[ $rc -ne 0 ] && grep -q 'grupo g1b' '$T/err' && [ ! -e '$PWC' ]"
rm -f "$T/etc/vnc-password"
chmod 777 "$T/credstore"
prov; rc=$?
ok "provision refuses an existing credstore dir writable by others" "[ $rc -ne 0 ]"
chmod 700 "$T/credstore"
rm -rf "${T:?}/etc"

# F3: a compat link whose credstore file is MISSING (broken link): refuse, never regenerate/replace the secret
rm -rf "${T:?}/credstore" "${T:?}/etc"; mkdir -p "$T/etc"
ln -s "$KEYC" "$T/etc/vnc-access-key"; ln -s "$PWC" "$T/etc/vnc-password"
prov; rc=$?
ok "provision refuses a broken compat link and creates nothing in the credstore" "[ $rc -ne 0 ] && grep -q 'link' '$T/err' && grep -q 'grupo g1b' '$T/err' && [ ! -e '$T/credstore' ]"
ok "the broken-link refusal gives paths only" "grep -q 'vnc-' '$T/err' && ! grep -qE '[A-Za-z0-9]{8}\\\$' '$T/out'"
printf '%s\n' "$KEY" | bash "$INST" --vnc-key > "$T/out" 2> "$T/err"; rc=$?
ok "vnc-key refuses a broken compat link and creates nothing" "[ $rc -ne 0 ] && [ ! -e '$T/credstore' ] && [ -L '$T/etc/vnc-access-key' ]"
rm -rf "${T:?}/etc"

PUB="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItestkey nomad"
printf '# c\n%s\ncommand="evil" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIother x\n\n' "$PUB" > "$T/nomad.pub"
bash "$INST" --tunnel-key "$T/nomad.pub" > "$T/out" 2> "$T/err"; rc=$?
AK=$T/home/.ssh/authorized_keys
ok "tunnel-key exits 0" "[ $rc -eq 0 ]"
ok "authorized_keys 0600, .ssh 0700" "[ \"\$(stat -c %a '$AK')\" = 600 ] && [ \"\$(stat -c %a '$T/home/.ssh')\" = 700 ]"
ok "exactly one key line (option-bearing line refused)" "[ \$(grep -c . '$AK') -eq 1 ] && ! grep -q evil '$AK'"
ok "restrict + port-forwarding" "grep -q '^restrict,port-forwarding,' '$AK'"
ok "remote forwards blocked" "grep -q 'permitlisten=\"127.0.0.1:1\"' '$AK'"
ok "only the video port and the adb socket (bracket form)" "grep -qF 'permitopen=\"127.0.0.1:27183\",permitopen=\"[/run/cerberus-s10/adb.sock]:*\"' '$AK'"
ok "forced command" "grep -q 'command=\"/usr/local/sbin/cerberus-s10-estado\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAItestkey nomad\$' '$AK'"
bash "$INST" --tunnel-key "$T/nomad.pub" > /dev/null 2>&1
ok "idempotent" "[ \$(grep -c . '$AK') -eq 1 ]"
bash "$INST" --tunnel-key /nonexistent > /dev/null 2>&1; rc=$?
ok "missing file rejected" "[ $rc -ne 0 ]"
printf 'garbage\n' > "$T/bad.pub"
bash "$INST" --tunnel-key "$T/bad.pub" > /dev/null 2>&1; rc=$?
ok "no valid key rejected" "[ $rc -ne 0 ]"
# migração: linha antiga (inválida) da mesma chave e de outra chave que não está no arquivo passado
OLD='restrict,port-forwarding,permitlisten="127.0.0.1:1",permitopen="127.0.0.1:27183",permitopen="/run/cerberus-s10/adb.sock:*",command="/usr/local/sbin/cerberus-s10-estado"'
printf '%s ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIotherkey outro\n%s %s\n' "$OLD" "$OLD" "$PUB" > "$AK"
bash "$INST" --tunnel-key "$T/nomad.pub" > /dev/null 2>&1
ok "old form never survives" "! grep -qF 'permitopen=\"/run/cerberus-s10/adb.sock:' '$AK'"
ok "other key migrated to the bracket form" "grep -qF '[/run/cerberus-s10/adb.sock]:*\",command=\"/usr/local/sbin/cerberus-s10-estado\" ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIotherkey outro' '$AK'"
ok "same key not duplicated" "[ \$(grep -c 'AAAAC3NzaC1lZDI1NTE5AAAAItestkey' '$AK') -eq 1 ]"
ok "no permitopen with a bare path anywhere" "! grep -q 'permitopen=\"/' '$AK'"
ok "sshd drop-in: local forwarding only" "grep -q 'Match User s10tunnel' '$HERE/../50-s10tunnel.conf' && grep -q 'AllowStreamLocalForwarding local' '$HERE/../50-s10tunnel.conf' && grep -q 'AllowTcpForwarding local' '$HERE/../50-s10tunnel.conf' && grep -q 'PermitTTY no' '$HERE/../50-s10tunnel.conf' && grep -q 'X11Forwarding no' '$HERE/../50-s10tunnel.conf' && grep -q 'AllowAgentForwarding no' '$HERE/../50-s10tunnel.conf'"
ok "installer validates sshd before reload and sets the shell" "grep -q 'sshd -t' '$HERE/../user-step-s10.sh' && grep -q 'usermod -s \"\$ESTADO_BIN\"' '$HERE/../user-step-s10.sh' && grep -q '\$SHELLS' '$HERE/../user-step-s10.sh'"
ok "unit: UMask=0007" "grep -qx 'UMask=0007' '$HERE/../cerberus-s10.service'"
ok "forced command script only prints the state" "grep -qx 'exec cat /run/cerberus-s10/estado.json' '$HERE/../cerberus-s10-estado'"
ok "udev: only the S10 product, group cerberus-s10" "grep -q 'idProduct}==\"6860\", MODE=\"0660\", GROUP=\"cerberus-s10\"' '$HERE/../51-cerberus-s10.rules' && ! grep -q 'plugdev\$' '$HERE/../51-cerberus-s10.rules'"
for opt in ProtectProc=invisible ProcSubset=pid MemoryDenyWriteExecute=yes SystemCallFilter=@system-service RuntimeDirectoryMode=0750 "Wants=network-online.target" "LoadCredential=vnc-password:"; do
    ok "unit: $opt" "grep -q '$opt' '$HERE/../cerberus-s10.service'"
done
ok "unit: LoadCredential reads the credstore, for both secrets" "grep -qx 'LoadCredential=vnc-access-key:/etc/credstore/atheron-s10.vnc-access-key' '$HERE/../cerberus-s10.service' && grep -qx 'LoadCredential=vnc-password:/etc/credstore/atheron-s10.vnc-password' '$HERE/../cerberus-s10.service'"
ok "unit: no LoadCredential from the old directory" "! grep -v '^#' '$HERE/../cerberus-s10.service' | grep -q 'LoadCredential=.*cerberus-s10/'"
ok "work-broker unit hides the credstore" "grep -qx 'InaccessiblePaths=-/var/lib/cerberus-s10 -/etc/credstore' '$HERE/../s10-trabalho-adb.service'"
ok "no installed unit mentions the old directory (the reorg link retirement scans /etc/systemd)" "! grep -q '/etc/cerberus-s10' '$HERE/../cerberus-s10.service' '$HERE/../s10-trabalho-adb.service' '$HERE/../dev/s10-tela-web.service'"
ok "reader names both credstore files literally (the reorg checks it)" "grep -q 'atheron-s10.vnc-access-key' '$HERE/../cerberus-s10' && grep -q 'atheron-s10.vnc-password' '$HERE/../cerberus-s10'"
ok "reader has no reference to the old directory in code" "! grep -q '/etc/cerberus-s10' '$HERE/../cerberus-s10'"
ok "unit: tailscaled ordering" "grep -q '^After=.*network-online.target tailscaled.service' '$HERE/../cerberus-s10.service'"
ok "unit: public dir writable, optional (dash prefix)" "grep -qx 'ReadWritePaths=-/run/cerberus-s10-publico' '$HERE/../cerberus-s10.service' && grep -qx 'ProtectSystem=strict' '$HERE/../cerberus-s10.service' && grep -qx 'UMask=0007' '$HERE/../cerberus-s10.service'"
ok "unit: no Environment for the public path (default in code)" "! grep -q S10_PUBLIC '$HERE/../cerberus-s10.service'"
ok "tmpfiles: public dir 0755 cerberus-s10" "grep -qx 'd /run/cerberus-s10-publico 0755 cerberus-s10 cerberus-s10 -' '$HERE/../cerberus-s10-publico.tmpfiles'"
ok "installer installs and removes the tmpfiles" "grep -q 'tmpfiles.d/cerberus-s10-publico.conf' '$HERE/../user-step-s10.sh' && grep -q 'systemd-tmpfiles --create' '$HERE/../user-step-s10.sh'"
ok "installer --check looks at resumo.json mode" "grep -q 'resumo.json' '$HERE/../user-step-s10.sh'"
# --dev-user / --dev-user-undo: a development account gets the adb socket (group) and the VNC password (0600)
mkdir -p "$T/bin" "$T/devhome"
# fake id/usermod/gpasswd/getent record calls; the "dev" account exists, "ghost" does not
cat > "$T/bin/getent" <<EOF2
#!/bin/sh
[ "\$1 \$2" = "passwd dev" ] && { echo "dev:x:1500:1500::$T/devhome:/bin/bash"; exit 0; }
[ "\$1 \$2" = "passwd root" ] && { echo "root:x:0:0::/root:/bin/bash"; exit 0; }
exit 2
EOF2
# shellcheck disable=SC2016  # literal $LOG_DEV in the fakes
for c in usermod gpasswd; do printf '#!/bin/sh\necho "%s $*" >> "$LOG_DEV"\n' "$c" > "$T/bin/$c"; done
# shellcheck disable=SC2016
printf '#!/bin/sh\nif [ "$1" = -nG ]; then [ -e "$GROUP_MEMBER" ] && echo "dev cerberus-s10" || echo dev; exit 0; fi\nexec /usr/bin/id "$@"\n' > "$T/bin/id"
# fake runuser: records who it runs as, then runs the command (same uid in the tests)
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "runuser $1 $2" >> "$LOG_DEV"\nshift 3\nexec "$@"\n' > "$T/bin/runuser"
chmod +x "$T"/bin/*
export LOG_DEV=$T/devcalls GROUP_MEMBER=$T/member S10_RUNUSER=$T/bin/runuser
FAKE_PW=$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 12)   # random per run: no credential-looking literal in git
mkdir -p "$T/credstore"; chmod 700 "$T/credstore"
printf '%s\n' "$FAKE_PW" > "$PWC"; chmod 600 "$PWC"
: > "$LOG_DEV"
PATH="$T/bin:$PATH" bash "$INST" --dev-user dev > "$T/out" 2>&1; rc=$?
ok "dev-user exits 0" "[ $rc -eq 0 ]"
ok "dev-user adds the account to cerberus-s10" "grep -qx 'usermod -aG cerberus-s10 dev' '$LOG_DEV'"
ok "dev-user copies the VNC password 0600 into the account" "cmp -s '$PWC' '$T/devhome/.config/s10/vnc-password' && [ \"\$(stat -c %a '$T/devhome/.config/s10/vnc-password')\" = 600 ] && [ \"\$(stat -c %a '$T/devhome/.config/s10')\" = 700 ]"
ok "dev-user prints no password" "! grep -q -- '$FAKE_PW' '$T/out'"
ok "dev-user says a new login is needed" "grep -q 'login' '$T/out'"
ok "the copy is written AS the account (root never writes in its home)" "grep -qx 'runuser -u dev' '$LOG_DEV' && ! grep -q 'cp \"\$PWFILE\"' '$INST'"
ok "dev-user creates a missing ~/.config as the account" "[ -d '$T/devhome/.config' ]"
: > "$LOG_DEV"; touch "$GROUP_MEMBER"
PATH="$T/bin:$PATH" bash "$INST" --dev-user dev > "$T/out" 2>&1; rc=$?
ok "dev-user idempotent: already a member, no usermod" "[ $rc -eq 0 ] && ! grep -q usermod '$LOG_DEV'"
ok "rerun refreshes the password copy" "cmp -s '$PWC' '$T/devhome/.config/s10/vnc-password'"
# the password only at the old path as a plain file: refuse, change nothing (not even the group)
: > "$LOG_DEV"; rm -f "$GROUP_MEMBER" "$PWC" "$T/devhome/.config/s10/vnc-password"
mkdir -p "$T/etc"; printf 'old-plain\n' > "$T/etc/vnc-password"
PATH="$T/bin:$PATH" bash "$INST" --dev-user dev > "$T/out" 2>&1; rc=$?
ok "dev-user refuses while the password is only at the old path" "[ $rc -ne 0 ] && grep -q 'grupo g1b' '$T/out' && [ ! -s '$LOG_DEV' ] && [ ! -e '$T/devhome/.config/s10/vnc-password' ]"
# a broken compat link (credstore file missing) is refused too
: > "$LOG_DEV"; rm -f "$GROUP_MEMBER" "$PWC"; rm -rf "${T:?}/etc"; mkdir -p "$T/etc"; ln -s "$PWC" "$T/etc/vnc-password"
PATH="$T/bin:$PATH" bash "$INST" --dev-user dev > "$T/out" 2>&1; rc=$?
ok "dev-user refuses a broken compat link" "[ $rc -ne 0 ] && grep -q 'grupo g1b' '$T/out' && [ ! -s '$LOG_DEV' ]"
rm -rf "${T:?}/etc"; printf '%s\n' "$FAKE_PW" > "$PWC"; chmod 600 "$PWC"; touch "$GROUP_MEMBER"
for bad in root cerberus-s10 s10tunnel ghost ''; do
    : > "$LOG_DEV"
    PATH="$T/bin:$PATH" bash "$INST" --dev-user "$bad" > "$T/out" 2>&1; rc=$?
    ok "dev-user refuses '$bad'" "[ $rc -ne 0 ] && [ ! -s '$LOG_DEV' ]"
done
: > "$LOG_DEV"
PATH="$T/bin:$PATH" bash "$INST" --dev-user-undo dev > "$T/out" 2>&1; rc=$?
ok "dev-user-undo removes the group and the password copy (as the account)" "[ $rc -eq 0 ] && grep -qx 'gpasswd -d dev cerberus-s10' '$LOG_DEV' && grep -qx 'runuser -u dev' '$LOG_DEV' && [ ! -e '$T/devhome/.config/s10/vnc-password' ]"
rm -f "$GROUP_MEMBER"; : > "$LOG_DEV"
PATH="$T/bin:$PATH" bash "$INST" --dev-user-undo dev > "$T/out" 2>&1; rc=$?
ok "dev-user-undo idempotent: not a member, no gpasswd" "[ $rc -eq 0 ] && ! grep -q gpasswd '$LOG_DEV'"

echo "--- $n checks, $fail failed"
[ "$fail" -eq 0 ]
