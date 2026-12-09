#!/bin/bash
# Passo do USUÁRIO: instala o monitor/guardião do Galaxy S10 (adb por USB) no atheron (Debian).
# Uso: bash user-step-s10.sh [--check|--undo|--vnc-key|--tunnel-key <arquivo.pub>|--dev-user[-undo] <usuário>]
#                                                                                          Detalhes: ../README.md
#   (sem args)            instala o serviço, o usuário do túnel, a senha do VNC (aleatória, só se faltar) e a regra udev
# Segredos do VNC (F3): moram SÓ no credstore (/etc/credstore/atheron-s10.vnc-{access-key,password}, root 0600). Este passo nunca
# grava o caminho antigo (/etc/cerberus-s10/...), que vira link de compatibilidade criado por reorg/user-step-reorg-credstore.sh
# (checkout do cerberus em /opt/atheron/src); enquanto o segredo estiver só no caminho antigo, como arquivo comum, ele RECUSA.
#   --vnc-key             pede (entrada oculta) a "Chave de acesso da API de Intent" do droidVNC-NG e grava em
#                         /etc/credstore/atheron-s10.vnc-access-key (0600), reiniciando o serviço
#   --tunnel-key <.pub>   autoriza uma chave pública do nomad para o usuário s10tunnel (só túnel + estado)
#   --dev-user <usuário>  conta de desenvolvimento no atheron (ex.: claude): entra no grupo cerberus-s10 (adb do S10 pelo
#                         socket) e ganha uma cópia 0600 da senha do VNC; --dev-user-undo <usuário> desfaz
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
BIN=/usr/local/sbin/cerberus-s10
ESTADO_BIN=/usr/local/sbin/cerberus-s10-estado
UNIT=/etc/systemd/system/cerberus-s10.service
RULE=/etc/udev/rules.d/51-cerberus-s10.rules
TMPF=/etc/tmpfiles.d/cerberus-s10-publico.conf
DEFAULTS=${S10_DEFAULTS:-/etc/default/cerberus-s10}   # EnvironmentFile of the unit: site values (tailnet IP, home Wi-Fi, serial)
LOCAL_ENV=$HERE/s10.local.env                         # git-ignored; format in s10.env.example
PUBDIR=/run/cerberus-s10-publico
SSHD_DIR=${S10_SSHD_DIR:-/etc/ssh/sshd_config.d}
DROPIN=$SSHD_DIR/50-s10tunnel.conf
SHELLS=${S10_SHELLS:-/etc/shells}
SVC_USER=cerberus-s10
TUN_USER=s10tunnel
STATE=/var/lib/cerberus-s10
# sobrescrevíveis só para os testes (S10_ALLOW_NONROOT=1 pula root/chown/systemctl nos modos --vnc-key e --tunnel-key)
OLDDIR=${S10_ETC:-/etc/cerberus-s10}                  # caminho antigo: só LIDO (detecção de segredo ainda não migrado), nunca escrito
OLD_KEY=$OLDDIR/vnc-access-key
OLD_PW=$OLDDIR/vnc-password
CREDSTORE=${S10_CREDSTORE:-/etc/credstore}
KEYFILE=$CREDSTORE/atheron-s10.vnc-access-key
PWFILE=$CREDSTORE/atheron-s10.vnc-password
REORG_CMD="no checkout do cerberus (/opt/atheron/src), como root: bash reorg/user-step-reorg-credstore.sh --apply --grupo g1b"
TUN_HOME=${S10_TUNNEL_HOME:-/home/$TUN_USER}
NONROOT=${S10_ALLOW_NONROOT:-}
KEY_RE='^[A-Za-z0-9._~-]{4,128}$'
PUB_RE='^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521)) [A-Za-z0-9+/=]+( .*)?$'

need_root() { [ "$(id -u)" -eq 0 ] || [ -n "$NONROOT" ] || { echo "rode como root"; exit 1; }; }

# ---- segredos do VNC no credstore (F3) -------------------------------------------------------------------------------
# o segredo existe só no caminho antigo, como arquivo comum (ainda não passou pelo passo do credstore)
so_no_caminho_antigo() { [ ! -e "$2" ] && [ ! -L "$2" ] && [ -f "$1" ] && [ ! -L "$1" ]; }
# o caminho antigo é um link (de compatibilidade) cujo alvo não existe e o credstore também não tem o arquivo
link_quebrado_sem_credstore() { [ -L "$1" ] && [ ! -e "$1" ] && [ ! -e "$2" ] && [ ! -L "$2" ]; }
# recusa (exit 1) se algum dos segredos pedidos está só no caminho antigo; $@ = pares "<id> <antigo> <credstore>"
recusar_se_so_no_antigo() {
    local id old new
    while [ $# -ge 3 ]; do
        id=$1 old=$2 new=$3; shift 3
        if link_quebrado_sem_credstore "$old" "$new"; then
            # regenerating here would silently change the secret: the credstore file must come back (or the link be handled) first
            echo "recuso: o caminho antigo $old é um link quebrado e o credstore ($new) não existe (segredo $id); gerar outro mudaria o segredo em silêncio." >&2
            echo "Recupere o arquivo do credstore (ou refaça o link/passo do credstore): $REORG_CMD" >&2
            exit 1
        fi
        if so_no_caminho_antigo "$old" "$new"; then
            echo "recuso: o segredo $id ainda está só em $old (arquivo comum); este passo só grava no credstore ($new)." >&2
            echo "Passe-o antes para o credstore, $REORG_CMD" >&2
            exit 1
        fi
    done
}
recusar_se_so_no_antigo_vnc() {
    recusar_se_so_no_antigo vnc-access-key "$OLD_KEY" "$KEYFILE" vnc-password "$OLD_PW" "$PWFILE"
}
# o diretório do credstore: criado 0700 se faltar; se já existe, não pode ser gravável por grupo/outros
garantir_credstore() {
    [ -d "$CREDSTORE" ] || install -d -m 0700 "$CREDSTORE"
    [ ! -L "$CREDSTORE" ] || { echo "$CREDSTORE é link simbólico: recuso" >&2; exit 1; }
    [ $((8#$(stat -c %a "$CREDSTORE") & 8#022)) -eq 0 ] || { echo "$CREDSTORE é gravável por grupo/outros: recuso" >&2; exit 1; }
}
# grava stdin em $1 (um arquivo do credstore) com troca atômica: temporário criado DENTRO do credstore (umask 077), fsync,
# rename, fsync do diretório. Nunca mexe no caminho antigo (um rename por cima dele trocaria o link de compatibilidade e
# bifurcaria o segredo). Nada do valor é impresso.
gravar_no_credstore() {
    local dest=$1 tmp
    [ ! -L "$dest" ] || { echo "$dest é link simbólico: recuso" >&2; exit 1; }
    garantir_credstore
    tmp=$(umask 077; mktemp "$CREDSTORE/.atheron-s10.XXXXXX")
    if ! { cat > "$tmp" && chmod 600 "$tmp" && sync "$tmp" && mv -f "$tmp" "$dest" && sync "$CREDSTORE"; }; then
        rm -f "$tmp"
        echo "não consegui gravar $dest" >&2
        exit 1
    fi
}
# 8 caracteres (a autenticação VNC só usa 8); gerada aqui, vai só para o stdout do pipe
gerar_senha() {
    python3 -I -c 'import secrets, string; print("".join(secrets.choice(string.ascii_letters + string.digits) for _ in range(8)))'
}
# senha do VNC (gerada só se faltar) e arquivo da chave de acesso (vazio, para o LoadCredential= da unit achar a fonte)
provision_secrets() {
    recusar_se_so_no_antigo_vnc
    garantir_credstore
    [ -e "$KEYFILE" ] || : | gravar_no_credstore "$KEYFILE"
    [ -s "$PWFILE" ] || gerar_senha | gravar_no_credstore "$PWFILE"
}
# aviso (não bloqueia a gravação no credstore): caminho antigo virou arquivo comum ao lado do credstore = segredo bifurcado
# $1 = id, $2 = antigo, $3 = credstore
estado_do_caminho_antigo() {
    if [ -L "$2" ]; then
        if [ "$(readlink -f "$2")" = "$(readlink -f "$3")" ] && [ -e "$3" ]; then echo link
        else echo outro-link; fi
    elif [ -e "$2" ]; then echo comum
    else echo ausente; fi
}

check() {
    local rc=0
    ok() { echo "ok:     $*"; }
    bad() { echo "FALTA:  $*"; rc=1; }
    if command -v adb >/dev/null; then ok "adb instalado"; else bad "adb não instalado"; fi
    if id "$SVC_USER" >/dev/null 2>&1; then ok "usuário $SVC_USER ($(id -nG "$SVC_USER"))"; else bad "usuário $SVC_USER"; fi
    if id "$TUN_USER" >/dev/null 2>&1; then ok "usuário do túnel $TUN_USER ($(id -nG "$TUN_USER"))"; else bad "usuário $TUN_USER"; fi
    if grep -qs 'permitopen="/run/cerberus-s10/adb.sock:' "$TUN_HOME/.ssh/authorized_keys"; then
        bad "authorized_keys com o formato antigo (inválido) do permitopen: rode --tunnel-key de novo"
    fi
    if [ -f "$DROPIN" ]; then ok "drop-in do sshd $DROPIN"; else bad "drop-in do sshd $DROPIN"; fi
    if grep -qs '^Include .*sshd_config.d' /etc/ssh/sshd_config; then ok "sshd_config inclui sshd_config.d"; else echo "aviso:  /etc/ssh/sshd_config não inclui sshd_config.d: o drop-in não vale"; fi
    if [ "$(getent passwd "$TUN_USER" | cut -d: -f7)" = "$ESTADO_BIN" ]; then ok "shell de $TUN_USER = $ESTADO_BIN (vale também no Tailscale SSH)"
    else bad "shell de $TUN_USER deveria ser $ESTADO_BIN (o Tailscale SSH ignora o authorized_keys)"; fi
    if grep -qs '^restrict,port-forwarding' "$TUN_HOME/.ssh/authorized_keys"; then
        ok "$TUN_HOME/.ssh/authorized_keys restrito ($(grep -c '^restrict' "$TUN_HOME/.ssh/authorized_keys") chave(s))"
    else bad "nenhuma chave do nomad em $TUN_HOME/.ssh/authorized_keys (use --tunnel-key <arquivo.pub>)"; fi
    if [ -f "$TMPF" ]; then ok "tmpfiles $TMPF"; else bad "tmpfiles $TMPF"; fi
    if [ -d "$PUBDIR" ]; then ok "diretório público $PUBDIR ($(stat -c '%a %U' "$PUBDIR"))"; else bad "diretório $PUBDIR ausente"; fi
    if [ -f "$PUBDIR/resumo.json" ]; then
        if [ "$(stat -c %a "$PUBDIR/resumo.json")" = 644 ]; then ok "resumo.json 644 (sem IP/porta/serial)"
        else bad "resumo.json com modo $(stat -c %a "$PUBDIR/resumo.json") (esperado 644)"; fi
    else bad "$PUBDIR/resumo.json ainda não existe"; fi
    if [ -f "$RULE" ]; then ok "regra udev"; else bad "regra udev $RULE"; fi
    if [ -x "$BIN" ]; then ok "$BIN"; else bad "$BIN"; fi
    if [ -x "$ESTADO_BIN" ]; then ok "$ESTADO_BIN"; else bad "$ESTADO_BIN"; fi
    if [ -f "$UNIT" ]; then ok "unit"; else bad "unit $UNIT"; fi
    if grep -qs '^S10_TAILNET_IP=.' "$DEFAULTS"; then ok "$DEFAULTS com S10_TAILNET_IP"
    else bad "$DEFAULTS sem S10_TAILNET_IP (copie atheron/s10.env.example para atheron/s10.local.env, preencha e reinstale)"; fi
    if systemctl is-active --quiet cerberus-s10; then ok "serviço ativo"; else bad "serviço inativo"; fi
    if command -v ping >/dev/null; then ok "ping (sonda do Tailscale)"; else bad "ping (apt install iputils-ping)"; fi
    if command -v avahi-browse >/dev/null; then ok "avahi-browse (fallback mDNS)"; else echo "aviso:  avahi-utils ausente (o guardião usa só 'adb mdns services')"; fi
    # onde cada segredo mora (só caminhos e modos; nunca o valor)
    local id old new what est
    for id in vnc-password vnc-access-key; do
        if [ "$id" = vnc-password ]; then old=$OLD_PW new=$PWFILE what="senha do VNC"; else old=$OLD_KEY new=$KEYFILE what="chave de acesso do droidVNC-NG"; fi
        est=$(estado_do_caminho_antigo "$id" "$old" "$new")
        if [ -s "$new" ]; then
            ok "$what no credstore $new ($(stat -c %a "$new"), não exibida)"
        elif [ "$est" = comum ]; then
            bad "$what (credencial $id) só no caminho antigo $old, arquivo comum: rode antes $REORG_CMD"
            continue
        elif [ "$id" = vnc-password ]; then
            bad "$new vazio/ausente (rode o instalador)"
        else
            echo "aviso:  $new vazio/ausente: o VNC só sobe pelo botão do app, SEM senha, até você rodar --vnc-key"
        fi
        case "$est" in
        link) ok "caminho antigo $old é link de compatibilidade para o credstore (some com --retirar-links)" ;;
        outro-link) bad "caminho antigo $old é um link que não leva a $new" ;;
        comum) bad "caminho antigo $old é arquivo comum ao lado do credstore (credencial $id bifurcada): o credstore vale; confira com o reorg $REORG_CMD" ;;
        esac
    done
    if command -v ss >/dev/null; then
        local l
        l=$(ss -ltnH 'sport = :5037' 2>/dev/null || true)
        if [ -n "$l" ]; then bad "há um listener TCP em :5037 ($(echo "$l" | awk '{print $4}' | tr '\n' ' ')): o adb deve usar só o socket unix"
        else ok "nenhum listener TCP :5037"; fi
    fi
    local devs
    devs=$(getent group "$SVC_USER" | cut -d: -f4 | tr ',' '\n' | grep -vxE "$SVC_USER|$TUN_USER" | grep -v "^$" | tr '\n' ' ' || true)
    echo "info:   contas de desenvolvimento com o adb do S10 (grupo $SVC_USER): ${devs:-nenhuma}"
    if [ -S /run/cerberus-s10/adb.sock ]; then ok "socket do adb $(stat -c '%a %U:%G' /run/cerberus-s10/adb.sock)"
    else bad "/run/cerberus-s10/adb.sock ausente (adb server parado?)"; fi
    if [ -f /run/cerberus-s10/estado.json ]; then
        echo "estado: $(tr -d '\n ' < /run/cerberus-s10/estado.json | cut -c1-200)"
    else bad "/run/cerberus-s10/estado.json ainda não existe"; fi
    return "$rc"
}

# monta a linha de authorized_keys do túnel para uma chave pública (stdout)
tunnel_line() {
    printf 'restrict,port-forwarding,permitlisten="127.0.0.1:1",permitopen="127.0.0.1:27183",permitopen="[/run/cerberus-s10/adb.sock]:*",permitopen="[%s/adb.sock]:*",command="%s" %s\n' "$TUN_HOME" "$ESTADO_BIN" "$1"
}

# reescreve linhas no formato antigo (permitopen="/run/...:*" é inválido para o sshd: a porta é lida após o '/')
migrate_ak() {
    local ak=$1
    [ -f "$ak" ] || return 0
    sed -i 's#permitopen="/run/cerberus-s10/adb.sock:\*"#permitopen="[/run/cerberus-s10/adb.sock]:*"#' "$ak"
}

# reload do sshd só se a configuração validar (sshd -t); devolve 1 se inválida
reload_sshd() {
    if command -v sshd >/dev/null 2>&1 && ! sshd -t; then return 1; fi
    systemctl reload ssh 2>/dev/null || systemctl reload sshd 2>/dev/null || true
}

# the tests source the functions above (provision_secrets) without running a mode
if [ "${S10_TEST_LIB:-}" = 1 ] && (return 0 2>/dev/null); then return 0; fi

case "${1:-}" in
--check) check; exit $? ;;
--vnc-key)
    need_root
    recusar_se_so_no_antigo vnc-access-key "$OLD_KEY" "$KEYFILE"
    printf 'Chave de acesso da API de Intent do droidVNC-NG (copie do app; não aparece na tela): ' >&2
    IFS= read -rs key || true
    echo >&2
    [[ "$key" =~ $KEY_RE ]] || { echo "chave inválida (4 a 128 caracteres de A-Za-z0-9._~-)" >&2; exit 1; }
    printf '%s\n' "$key" | gravar_no_credstore "$KEYFILE"
    [ -n "$NONROOT" ] || systemctl restart cerberus-s10
    echo "chave gravada em $KEYFILE (0600). O guardião passa a iniciar o VNC com chave + senha."
    exit 0 ;;
--tunnel-key)
    need_root
    pub=${2:-}
    [ -n "$pub" ] && [ -f "$pub" ] || { echo "uso: $0 --tunnel-key <arquivo-de-chave-publica>"; exit 2; }
    install -d -m 0700 "$TUN_HOME/.ssh"
    AK=$TUN_HOME/.ssh/authorized_keys
    touch "$AK"
    migrate_ak "$AK"
    n=0
    while IFS= read -r line; do
        case "$line" in ''|'#'*) continue ;; esac
        [[ "$line" =~ $PUB_RE ]] || { echo "linha ignorada (não é uma chave pública simples, sem opções): ${line:0:30}..." >&2; continue; }
        new=$(tunnel_line "$line")
        if ! grep -qxF "$new" "$AK"; then
            # troca qualquer linha restrita antiga da MESMA chave (outras opções/formatos) pela nova
            grep -vF -- " $line" "$AK" > "$AK.tmp" || true
            mv -f "$AK.tmp" "$AK"
            printf '%s\n' "$new" >> "$AK"
        fi
        n=$((n + 1))
    done < "$pub"
    [ "$n" -gt 0 ] || { echo "nenhuma chave válida em $pub" >&2; exit 1; }
    chmod 600 "$AK"
    [ -n "$NONROOT" ] || chown -R "$TUN_USER:$(id -gn "$TUN_USER")" "$TUN_HOME/.ssh"
    echo "$n chave(s) autorizada(s) para $TUN_USER (só túnel para o adb/27183 e leitura do estado)."
    exit 0 ;;
--dev-user|--dev-user-undo)
    need_root
    dev=${2:-}
    case "$dev" in
    ''|root|"$SVC_USER"|"$TUN_USER") echo "uso: $0 $1 <usuário de desenvolvimento> (não root, $SVC_USER nem $TUN_USER)"; exit 2 ;;
    esac
    entry=$(getent passwd "$dev") || { echo "usuário '$dev' não existe"; exit 2; }
    dev_home=$(printf '%s\n' "$entry" | cut -d: -f6)
    dev_pw=$dev_home/.config/s10/vnc-password
    member=0
    id -nG "$dev" | tr ' ' '\n' | grep -qx "$SVC_USER" && member=1
    # everything inside the account's home is done AS the account: root never follows a path it controls (a planted
    # symlink would otherwise make root overwrite any file)
    as_dev() { "${S10_RUNUSER:-runuser}" -u "$dev" -- "$@"; }
    if [ "$1" = --dev-user-undo ]; then
        [ "$member" -eq 1 ] && gpasswd -d "$dev" "$SVC_USER"
        as_dev rm -f "$dev_pw"
        echo "$dev fora do grupo $SVC_USER e sem a cópia da senha do VNC (vale no próximo login)."
        exit 0
    fi
    recusar_se_so_no_antigo vnc-password "$OLD_PW" "$PWFILE"
    # the group opens /run/cerberus-s10 (adb socket, estado.json): full adb control of the S10 for this account
    [ "$member" -eq 1 ] || usermod -aG "$SVC_USER" "$dev"
    if [ -s "$PWFILE" ]; then
        # root reads the password file and hands it over on stdin; the account writes its own copy
        # shellcheck disable=SC2016  # $1/$d expand in the account's sh, not here
        as_dev sh -c 'umask 077; d=$1; mkdir -p "$d" && chmod 700 "$d" && cat > "$d/vnc-password.tmp" &&
            chmod 600 "$d/vnc-password.tmp" && mv -f "$d/vnc-password.tmp" "$d/vnc-password"' sh "$dev_home/.config/s10" < "$PWFILE"
        pw_note="senha do VNC copiada para $dev_pw (0600)"
    else
        pw_note="sem senha do VNC em $PWFILE: a aba do VS Code vai pedir a senha"
    fi
    echo "$dev no grupo $SVC_USER (adb do S10 pelo socket); $pw_note."
    echo "O grupo novo só vale num login novo do $dev (feche e reabra as sessões; systemctl --user, tmux)."
    exit 0 ;;
--undo)
    [ "$(id -u)" -eq 0 ] || { echo "rode como root"; exit 1; }
    systemctl disable --now cerberus-s10 2>/dev/null || true
    rm -f "$UNIT" "$BIN" "$RULE" "$TMPF"
    rm -rf "$PUBDIR"
    if id "$TUN_USER" >/dev/null 2>&1; then usermod -s /bin/sh "$TUN_USER" || true; fi
    [ -L "$TUN_HOME/adb.sock" ] && rm -f "$TUN_HOME/adb.sock"
    rm -f "$ESTADO_BIN"
    if [ -f "$SHELLS" ]; then grep -vxF "$ESTADO_BIN" "$SHELLS" > "$SHELLS.tmp" || true; cat "$SHELLS.tmp" > "$SHELLS"; rm -f "$SHELLS.tmp"; fi
    if [ -f "$DROPIN" ]; then
        rm -f "$DROPIN"
        [ -f "$DROPIN.antes-s10" ] && cp -a "$DROPIN.antes-s10" "$DROPIN"
        reload_sshd || true
    fi
    for f in "$UNIT" "$RULE" "$DEFAULTS"; do
        [ -f "$f.antes-s10" ] && cp -a "$f.antes-s10" "$f"
    done
    systemctl daemon-reload
    udevadm control --reload-rules
    udevadm trigger --subsystem-match=usb --attr-match=idVendor=04e8 || true
    echo "removido. Mantidos de propósito: usuários $SVC_USER e $TUN_USER, $STATE (chave adb, pins), os segredos do VNC no credstore ($CREDSTORE/atheron-s10.vnc-*) e $TUN_HOME/.ssh; apague à mão se quiser."
    exit 0 ;;
"") ;;
*) echo "uso: $0 [--check|--undo|--vnc-key|--tunnel-key <arquivo.pub>]"; exit 2 ;;
esac

need_root
# 1) testes e validações ANTES de mexer no sistema
python3 -I "$HERE/tests/test_cerberus_s10.py" >/dev/null 2>&1 || { echo "testes do cerberus-s10 falharam"; exit 1; }
python3 -I -m py_compile "$HERE/cerberus-s10" || { echo "cerberus-s10 não compila"; exit 1; }
if command -v systemd-analyze >/dev/null; then
    # o ExecStart ainda não existe: valida uma cópia apontando para o script local
    tmp=$(mktemp -d)
    sed "s#^ExecStart=.*#ExecStart=$HERE/cerberus-s10#" "$HERE/cerberus-s10.service" > "$tmp/cerberus-s10.service"
    systemd-analyze verify "$tmp/cerberus-s10.service" || { rm -rf "$tmp"; echo "unit inválida"; exit 1; }
    rm -rf "$tmp"
fi
# 2) pacotes (só se faltarem)
command -v adb >/dev/null || apt-get install -y adb
command -v ping >/dev/null || apt-get install -y iputils-ping
command -v avahi-browse >/dev/null || apt-get install -y avahi-utils   # fallback do mDNS
# 3) usuários de sistema: o serviço (dono do USB e do socket do adb) e o do túnel SSH (mesmo grupo, sem plugdev)
getent group "$SVC_USER" >/dev/null || groupadd -r "$SVC_USER"
id "$SVC_USER" >/dev/null 2>&1 || useradd -r -M -d "$STATE" -s /usr/sbin/nologin -g "$SVC_USER" "$SVC_USER"
gpasswd -d "$SVC_USER" plugdev >/dev/null 2>&1 || true
# o túnel precisa de um shell real para o comando forçado; a conta fica sem senha ('*' em vez de '!': o sshd recusa contas '!')
id "$TUN_USER" >/dev/null 2>&1 || useradd -r -m -d "$TUN_HOME" -s /bin/sh -g "$SVC_USER" "$TUN_USER"
usermod -p '*' "$TUN_USER"
install -d -m 0700 -o "$TUN_USER" -g "$SVC_USER" "$TUN_HOME/.ssh"
# 3b) segredos do droidVNC-NG: só no credstore (root 0600); a unit os repassa por LoadCredential
provision_secrets
# 4) cópia de segurança (uma vez) do que existir
for f in "$UNIT" "$RULE" "$DROPIN" "$DEFAULTS"; do
    [ -f "$f" ] && [ ! -f "$f.antes-s10" ] && cp -a "$f" "$f.antes-s10"
done
# 5) instala
install -m 0755 "$HERE/cerberus-s10" "$BIN"
install -m 0755 "$HERE/cerberus-s10-estado" "$ESTADO_BIN"
# O Tailscale SSH (porta 22 da tailnet) ignora authorized_keys e comando forçado: o último recurso é o SHELL do usuário,
# que só imprime o estado (os túneis -L continuam funcionando). Registrado em /etc/shells só se faltar.
grep -qxF "$ESTADO_BIN" "$SHELLS" || echo "$ESTADO_BIN" >> "$SHELLS"
usermod -s "$ESTADO_BIN" "$TUN_USER"
# Tailscale SSH (port 22 on the tailnet) only forwards unix sockets inside the user's home: link the adb socket there
ln -sfn /run/cerberus-s10/adb.sock "$TUN_HOME/adb.sock"
migrate_ak "$TUN_HOME/.ssh/authorized_keys"
# drop-in do OpenSSH para o s10tunnel: só encaminhamento local, sem TTY/X11/agente; valida antes de recarregar
install -d -m 0755 "$SSHD_DIR"
install -m 0644 "$HERE/50-s10tunnel.conf" "$DROPIN"
if ! reload_sshd; then
    rm -f "$DROPIN"; [ -f "$DROPIN.antes-s10" ] && cp -a "$DROPIN.antes-s10" "$DROPIN"
    echo "sshd -t reprovou o drop-in; removido."; exit 1
fi
install -m 0644 "$HERE/51-cerberus-s10.rules" "$RULE"
install -m 0644 "$HERE/cerberus-s10.service" "$UNIT"
# site values: merge atheron/s10.local.env into $DEFAULTS (replaces only the keys it has; other lines are kept)
if [ -f "$LOCAL_ENV" ]; then
    [ -f "$DEFAULTS" ] || install -m 0640 -o root -g root /dev/null "$DEFAULTS"
    while IFS= read -r line; do
        [[ "$line" =~ ^[A-Z0-9_]+=.*$ ]] || continue
        grep -v "^${line%%=*}=" "$DEFAULTS" > "$DEFAULTS.tmp" || true
        printf '%s\n' "$line" >> "$DEFAULTS.tmp"
        cat "$DEFAULTS.tmp" > "$DEFAULTS"; rm -f "$DEFAULTS.tmp"
    done < "$LOCAL_ENV"
elif ! grep -qs '^S10_TAILNET_IP=.' "$DEFAULTS"; then
    echo "AVISO: sem $LOCAL_ENV e sem S10_TAILNET_IP em $DEFAULTS: o serviço não sobe. Copie atheron/s10.env.example para atheron/s10.local.env, preencha e rode de novo."
fi
install -m 0644 "$HERE/cerberus-s10-publico.tmpfiles" "$TMPF"
systemd-tmpfiles --create "$TMPF"
udevadm control --reload-rules
udevadm trigger --subsystem-match=usb --attr-match=idVendor=04e8 || true
systemctl daemon-reload
systemctl enable --now cerberus-s10
systemctl restart cerberus-s10
sleep 8
check || true
echo "ligado. Próximos passos do dono, nesta ordem:"
echo "  1) bash $0 --vnc-key                      (cola a chave de acesso do droidVNC-NG)"
echo "  2) bash $0 --tunnel-key <nomad.pub>       (autoriza o nomad no usuário $TUN_USER)"
echo "  3) no nomad: s10 setup-vnc                (busca a senha do VNC)"
echo "Se o estado for 'unauthorized': aceite a chave RSA no S10 (scrcpy) e marque 'Sempre permitir'."
echo "Desfazer: bash $0 --undo"
