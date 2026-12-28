#!/bin/bash
# Tests for windows/s10-apps.sh (fake ssh, cmd.exe and powershell.exe; temp HOME, APPDATA and LOCALAPPDATA).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
APPS=$HERE/../s10-apps.sh
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home" "$T/appdata" "$T/local"
export CALLS=$T/calls
fail=0 n=0
ok() { n=$((n + 1)); if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=$((fail + 1)); fi; }

PS1B64=$(base64 -w0 "$HERE/../s10-tela.ps1")
# fake ssh: the root step prints progress + SITE lines and saves the remote script; s10-tela prints the S10 state
cat > "$T/bin/ssh" <<EOF
#!/bin/bash
echo "ssh \$*" >> "\$CALLS"
for a; do last=\$a; done
case "\$last" in
"set -e"*) printf '%s\n' "\$last" > "$T/remote.sh"
    echo "progresso do atheron"
    echo "SITE:ATHERON=192.0.2.10"
    echo "SITE:PS1=$PS1B64" ;;
*) case "\$*" in *s10-tela*) echo '{"conectado":true,"estado":"device"}' ;; esac ;;
esac
EOF
# shellcheck disable=SC2016  # literal $CALLS / $1 in the fakes
printf '#!/bin/sh\necho "cmd $*" >> "$CALLS"\ncase "$2" in "where scrcpy") [ -n "${HAS_SCRCPY:-}" ] ;; esac\n' > "$T/bin/cmd"
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "powershell $*" >> "$CALLS"\n' > "$T/bin/powershell"
chmod +x "$T"/bin/*
export S10_WINCMD=$T/bin/cmd S10_POWERSHELL=$T/bin/powershell APPDATA=$T/appdata LOCALAPPDATA=$T/local
run() { : > "$CALLS"; HOME=$T/home PATH="$T/bin:$PATH" bash "$APPS" > "$T/out" 2>&1; }

count() { grep -c "$1" "$2" 2>/dev/null || true; }

run; rc=$?
ok "fresh run exits 0" "[ $rc -eq 0 ]"
ok "creates the tunnel key" "[ -f '$T/home/.ssh/s10-tela_ed25519' ] && grep -q 'wtg-s10-tela' '$T/home/.ssh/s10-tela_ed25519.pub'"
ok "root step: tunnel key, dev-user, install-dev as the dev user" "grep -q 'user-step-s10.sh --tunnel-key /root/wtg-s10-tela.pub' '$T/remote.sh' && grep -q 'user-step-s10.sh --dev-user claude' '$T/remote.sh' && grep -q 'asdev bash .*/atheron/dev/install-dev.sh' '$T/remote.sh' && grep -q 'runuser -u claude' '$T/remote.sh'"
ok "the public key goes to the atheron, the private one never" "grep -qF \"\$(cut -d' ' -f2 '$T/home/.ssh/s10-tela_ed25519.pub')\" '$T/remote.sh' && ! grep -q 'PRIVATE KEY' '$T/remote.sh'"
ok "progress shown, SITE lines hidden" "grep -q 'progresso do atheron' '$T/out' && ! grep -q 'SITE:' '$T/out'"
ok "s10-tela.ps1 installed byte for byte" "cmp -s '$HERE/../s10-tela.ps1' '$T/local/s10/s10-tela.ps1'"
ok "scrcpy missing -> winget install" "grep -q 'cmd //c winget install --id Genymobile.scrcpy -e' '$CALLS'"
ok "ssh config: s10-tela (s10tunnel, 2222, own key) and atheron-claude" "grep -A5 '^Host s10-tela\$' '$T/home/.ssh/config' | grep -q 'User s10tunnel' && grep -A2 '^Host s10-tela\$' '$T/home/.ssh/config' | grep -q 'Port 2222' && grep -q 'IdentityFile ~/.ssh/s10-tela_ed25519' '$T/home/.ssh/config' && grep -A4 '^Host atheron-claude\$' '$T/home/.ssh/config' | grep -q 'User claude' && grep -q 'HostName 192.0.2.10' '$T/home/.ssh/config'"
ok "tunnel tested through the restricted account" "grep -q 'túnel s10-tela ok' '$T/out'"
ok "Start menu shortcut with Ctrl+Alt+S" "grep -q \"Hotkey = 'CTRL+ALT+S'\" '$CALLS' && grep -q 'S10 tela.lnk' '$CALLS'"
ok "VS Code files are left alone" "[ ! -e '$T/appdata/Code' ]"

# second run: idempotent (one block, hosts not duplicated, scrcpy present -> no winget)
HAS_SCRCPY=1 run; rc=$?
ok "rerun exits 0" "[ $rc -eq 0 ]"
ok "rerun: hosts once" "[ \$(count '^Host s10-tela\$' '$T/home/.ssh/config') -eq 1 ] && [ \$(count '^Host atheron-claude\$' '$T/home/.ssh/config') -eq 1 ]"
ok "rerun: scrcpy present -> no winget" "! grep -q winget '$CALLS'"

# ssh config: a new atheron address replaces ours; a host written by hand is kept
sed -i 's/SITE:ATHERON=192.0.2.10/SITE:ATHERON=192.0.2.20/' "$T/bin/ssh"
printf 'Host atheron-claude\n    HostName meu.atheron\n    User claude\n' >> "$T/home/.ssh/config"
HAS_SCRCPY=1 run
ok "ssh config: our host follows the new address, once" "grep -A1 '^Host s10-tela\$' '$T/home/.ssh/config' | grep -q 'HostName 192.0.2.20' && [ \$(count '^Host s10-tela\$' '$T/home/.ssh/config') -eq 1 ] && ! grep -q 192.0.2.10 '$T/home/.ssh/config'"
ok "ssh config: hand-written atheron-claude kept, ours not added" "[ \$(count '^Host atheron-claude\$' '$T/home/.ssh/config') -eq 1 ] && grep -q 'HostName meu.atheron' '$T/home/.ssh/config'"

# the root step fails: its output is shown and nothing changes on Windows
cp "$T/home/.ssh/config" "$T/cfg.before"
sed -i 's/^    echo "progresso do atheron"/    echo "progresso do atheron"; echo "erro no atheron"; exit 1/' "$T/bin/ssh"
HAS_SCRCPY=1 run; rc=$?
ok "root step fails: exit 1, its output shown, Windows untouched" "[ $rc -ne 0 ] && grep -q 'erro no atheron' '$T/out' && grep -q 'nada foi mudado no Windows' '$T/out' && cmp -s '$T/cfg.before' '$T/home/.ssh/config'"
sed -i 's/; echo "erro no atheron"; exit 1//' "$T/bin/ssh"

# --trabalho: the work step runs in the same root ssh, and the work alias appears; without it, neither
run_trab() { : > "$CALLS"; HOME=$T/home PATH="$T/bin:$PATH" bash "$APPS" "$@" > "$T/out" 2>&1; }
HAS_SCRCPY=1 run_trab; rc=$?
ok "without --trabalho: no work step, no work alias" "[ $rc -eq 0 ] && ! grep -q 'user-step-s10-trabalho' '$T/remote.sh' && ! grep -q '^Host atheron-trabalho' '$T/home/.ssh/config'"
HAS_SCRCPY=1 run_trab --trabalho; rc=$?
ok "--trabalho: work step for clubpetro opened by claude" "[ $rc -eq 0 ] && grep -q 'S10_WORK_USER=clubpetro S10_PERSONAL_USER=claude bash .*/atheron/user-step-s10-trabalho.sh' '$T/remote.sh'"
ok "--trabalho: atheron-trabalho alias (clubpetro, 2222) and the hint" "grep -A3 '^Host atheron-trabalho\$' '$T/home/.ssh/config' | grep -q 'User clubpetro' && grep -q 's10-trabalho liga' '$T/out'"
HAS_SCRCPY=1 run_trab --bogus; rc=$?
ok "unknown option: usage, exit 2" "[ $rc -eq 2 ]"

(unset APPDATA; HOME=$T/home PATH="$T/bin:$PATH" bash "$APPS" > "$T/out" 2>&1); rc=$?
ok "without APPDATA: says what is missing" "[ $rc -ne 0 ] && grep -q 'APPDATA não definido' '$T/out'"
echo "--- $n checks, $fail failed"
[ "$fail" -eq 0 ]
