#!/data/data/com.termux/files/usr/bin/sh
# Termux:Boot: EXTERNAL watchdog of the anvil. The file, key and state names still say "atheron", the server this
# phone watched first; renaming them would only break what is installed.
# Every VIGIA_INTERVAL seconds (default 60) it asks the anvil "are you well?" over ssh to the restricted account
# anvil-s10-watch (its key forces the command anvil/watch/anvil-s10-watch; whatever we send is ignored). Contract:
#   exit 0  {"ok":true,"idade_s":N,"estado":...}          well
#   exit 1  {"ok":false,"idade_s":N|null,"socorro":...}   a rescue ran there (the anvil has none and never sends it)
#   exit 2  {"ok":false,"idade_s":N,"estado":"<reason>"}  it answers, but is not well
# Hosts (host or host:port, port 22 when absent) are tried in order (Tailscale on 2222, LAN cable, LAN wi-fi); the
# first one that answers (exit 0/1/2) wins. Every path is plain OpenSSH (not Tailscale SSH), so the forced command
# in authorized_keys / sshd's ForceCommand applies. Timeout
# or connection failure on every host = "no answer". Alerts (termux-notification, optional ntfy):
#   - rescue triggered (exit 1);  - VIGIA_FAIL_THRESHOLD (3) failures in a row (no answer, or exit 2 with its reason);
#   - "recovered" when it is healthy again. One alert per new state, repeated at most every VIGIA_RENOTIFY (1800 s).
# Config (sh variables, sourced; wins over the environment): ~/.config/cerberus/vigia-atheron.conf. Knobs:
#   VIGIA_INTERVAL VIGIA_HOSTS VIGIA_USER VIGIA_KEY VIGIA_KNOWN_HOSTS VIGIA_SSH_TIMEOUT VIGIA_FAIL_THRESHOLD
#   VIGIA_RENOTIFY VIGIA_NTFY_URL VIGIA_MAX_BYTES VIGIA_STATE_DIR
# Files (VIGIA_STATE_DIR, default ~/.local/state/cerberus): vigia-atheron.log (rotated at VIGIA_MAX_BYTES, one old
# copy .1), vigia-atheron.json (summary of the last cycle), vigia-atheron.state (own memory, survives
# restarts), vigia-atheron.pid. Single instance. SIGTERM/SIGINT exit cleanly. VIGIA_ONCE=1 runs one cycle (tests).
# VIGIA_HOSTS is required (site value, see termux/vigia-atheron.conf.example). The ntfy URL is a secret: never logged, never in argv (curl reads it from stdin).
HOME_DIR=${HOME:-/data/data/com.termux/files/home}
CONF=${VIGIA_CONF:-$HOME_DIR/.config/cerberus/vigia-atheron.conf}
# shellcheck disable=SC1090  # user config, sh variables
[ -r "$CONF" ] && . "$CONF"

INTERVAL=${VIGIA_INTERVAL:-60}
HOSTS=${VIGIA_HOSTS:-}
SSH_USER=${VIGIA_USER:-anvil-s10-watch}
KEY=${VIGIA_KEY:-$HOME_DIR/.ssh/vigia_atheron}
KNOWN=${VIGIA_KNOWN_HOSTS:-$HOME_DIR/.ssh/known_hosts_atheron}
SSH_TIMEOUT=${VIGIA_SSH_TIMEOUT:-45}
THRESH=${VIGIA_FAIL_THRESHOLD:-3}
RENOTIFY=${VIGIA_RENOTIFY:-1800}
NTFY_URL=${VIGIA_NTFY_URL:-}
MAX=${VIGIA_MAX_BYTES:-1048576}
STATE_DIR=${VIGIA_STATE_DIR:-$HOME_DIR/.local/state/cerberus}
# Harmless to send: the forced command wins and ignores it.
REMOTE_CMD=/usr/local/sbin/anvil-s10-watch

val=
for v in INTERVAL SSH_TIMEOUT THRESH RENOTIFY MAX; do
    eval "val=\$$v"
    case $val in '' | *[!0-9]*) echo "30-vigia-atheron: invalid number in $v ('$val')" >&2; exit 1 ;; esac
done
[ "$THRESH" -ge 1 ] || THRESH=1

LOG=$STATE_DIR/vigia-atheron.log
JSON=$STATE_DIR/vigia-atheron.json
STATEF=$STATE_DIR/vigia-atheron.state
PIDF=$STATE_DIR/vigia-atheron.pid
mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR" 2>/dev/null

log() { printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S')" "$*" >> "$LOG"; }
now_s() { date +%s; }
# one line, no control characters, at most 500 chars
oneline() { tr '\000-\037' ' ' | cut -c1-500; }
json_escape() { sed 's/\\/\\\\/g; s/"/\\"/g'; }
json_num() { case $1 in '' | *[!0-9]*) printf null ;; *) printf '%s' "$1" ;; esac; }
json_str() { if [ -n "$1" ]; then printf '"%s"' "$(printf '%s' "$1" | json_escape)"; else printf null; fi; }

rotate() {
    [ -f "$LOG" ] || return 0
    size=$(wc -c < "$LOG" 2>/dev/null || echo 0)
    if [ "${size:-0}" -gt "$MAX" ]; then
        mv -f "$LOG" "$LOG.1"
        log "log rotated"
    fi
}

# Alive = pid exists AND (when /proc is readable) it really is this script: the pidfile can outlive a reboot and the
# pid be reused by an unrelated process.
running_pid() {
    p=$(cat "$PIDF" 2>/dev/null) || return 1
    case $p in '' | *[!0-9]*) return 1 ;; esac
    kill -0 "$p" 2>/dev/null || return 1
    if [ -r "/proc/$p/cmdline" ]; then
        tr '\0' ' ' < "/proc/$p/cmdline" | grep -q '30-vigia-atheron' || return 1
    fi
    return 0
}

if running_pid; then
    exit 0   # already running (boot script and ~/.bashrc hook may both start us)
fi
echo $$ > "$PIDF"

TMPD=$(mktemp -d "$STATE_DIR/tmp.XXXXXX" 2>/dev/null) || TMPD=$STATE_DIR/tmp.$$
mkdir -p "$TMPD"
OUT=$TMPD/out
ERR=$TMPD/err
CHILD=
SLEEPER=

cleanup() {
    [ -n "$CHILD" ] && kill "$CHILD" 2>/dev/null
    [ -n "$SLEEPER" ] && kill "$SLEEPER" 2>/dev/null
    [ "$(cat "$PIDF" 2>/dev/null)" = "$$" ] && rm -f "$PIDF"
    rm -rf "$TMPD"
}
trap cleanup EXIT
trap 'log "signal received: exiting"; exit 0' TERM INT HUP

# ---- persistent memory (only keys we wrote ourselves are accepted) ----
ST=ok            # state we are in / last alerted on: ok | socorro | sem_resposta
FAILS=0          # consecutive cycles without an answer (or exit 2)
LAST_NOTIFY=0
LAST_OK=
LAST_SOCORRO=
LAST_SOCORRO_MSG=
HOST=
IDADE=
VSTATE=
RESULT=

load_state() {
    [ -r "$STATEF" ] || return 0
    while IFS='=' read -r k v; do
        case $k in
        ST) case $v in ok | socorro | sem_resposta) ST=$v ;; esac ;;
        FAILS) case $v in '' | *[!0-9]*) ;; *) FAILS=$v ;; esac ;;
        LAST_NOTIFY) case $v in '' | *[!0-9]*) ;; *) LAST_NOTIFY=$v ;; esac ;;
        LAST_OK) case $v in '' | *[!0-9]*) ;; *) LAST_OK=$v ;; esac ;;
        LAST_SOCORRO) case $v in '' | *[!0-9]*) ;; *) LAST_SOCORRO=$v ;; esac ;;
        LAST_SOCORRO_MSG) LAST_SOCORRO_MSG=$(printf '%s' "$v" | oneline) ;;
        HOST) HOST=$(printf '%s' "$v" | tr -cd '0-9a-zA-Z.:_-') ;;
        esac
    done < "$STATEF"
}

save_state() {
    printf 'ST=%s\nFAILS=%s\nLAST_NOTIFY=%s\nLAST_OK=%s\nLAST_SOCORRO=%s\nLAST_SOCORRO_MSG=%s\nHOST=%s\n' \
        "$ST" "$FAILS" "$LAST_NOTIFY" "$LAST_OK" "$LAST_SOCORRO" "$LAST_SOCORRO_MSG" "$HOST" > "$STATEF.tmp" &&
        mv -f "$STATEF.tmp" "$STATEF"
}

# Summary of the last cycle (valid JSON; the rescue reply goes in as an escaped string).
write_json() {
    {
        printf '{"versao":1,"atualizado_epoch":%s,"estado":"%s","ultimo_resultado":"%s","falhas_seguidas":%s,' \
            "$(now_s)" "$ST" "$RESULT" "$FAILS"
        printf '"host":%s,"ultimo_ok_epoch":%s,"ultimo_socorro_epoch":%s,"ultimo_socorro":%s,' \
            "$(json_str "$HOST")" "$(json_num "$LAST_OK")" "$(json_num "$LAST_SOCORRO")" "$(json_str "$LAST_SOCORRO_MSG")"
        printf '"idade_s":%s,"vigia_estado":%s}\n' "$(json_num "$IDADE")" "$(json_str "$VSTATE")"
    } > "$JSON.tmp" && mv -f "$JSON.tmp" "$JSON"
}

# ---- alerts ----
have_timeout() { command -v timeout > /dev/null 2>&1; }

notify() { # notify <title (ASCII)> <body>
    log "ALERT: $1 - $2"
    if command -v termux-notification > /dev/null 2>&1; then
        if have_timeout; then T="timeout 15"; else T=""; fi
        # shellcheck disable=SC2086  # $T is "timeout 15" or empty on purpose
        $T termux-notification --id cerberus-vigia-atheron --title "$1" --content "$2" --priority high \
            > /dev/null 2>&1 || log "termux-notification failed"
    fi
    if [ -n "$NTFY_URL" ]; then
        case $NTFY_URL in
        *\"* | *\\*) log "ntfy: VIGIA_NTFY_URL has invalid characters; skipped" ;;
        *)
            if command -v curl > /dev/null 2>&1; then
                printf 'url = "%s"\n' "$NTFY_URL" | curl -sS -f --max-time 10 -K - \
                    -H "Title: $1" -d "$2" > /dev/null 2>&1 || log "ntfy POST failed"
            else
                log "ntfy: curl not installed"
            fi
            ;;
        esac
    fi
    LAST_NOTIFY=$(now_s)
}

due() { [ $(($(now_s) - LAST_NOTIFY)) -ge "$RENOTIFY" ]; }

decide() {
    case $RESULT in
    ok)
        if [ "$ST" != ok ]; then
            notify "Anvil recuperado" "O anvil voltou a responder que esta bem (caminho $HOST)."
        fi
        ST=ok
        FAILS=0
        ;;
    socorro)
        if [ "$ST" != socorro ] || due; then
            notify "ANVIL: socorro acionado" "O anvil executou um socorro. ${LAST_SOCORRO_MSG}"
        fi
        ST=socorro
        FAILS=0
        ;;
    sem_resposta)
        FAILS=$((FAILS + 1))
        if [ "$FAILS" -ge "$THRESH" ]; then
            if [ "$ST" != sem_resposta ] || due; then
                if [ -n "$VSTATE" ]; then
                    notify "ANVIL com problema" "O anvil responde, mas nao esta bem: $VSTATE ($FAILS falhas seguidas)."
                else
                    notify "ANVIL sem resposta" "Sem resposta do anvil em nenhum caminho ($FAILS falhas seguidas)."
                fi
            fi
            ST=sem_resposta
        fi
        ;;
    esac
}

# ---- one probe ----
# run_ssh <host> <port>: reply in $OUT, stderr in $ERR, returns ssh's exit status. Runs in the background + wait so a
# SIGTERM is handled at once instead of after the (up to 45 s) ssh.
run_ssh() {
    : > "$OUT"
    : > "$ERR"
    if have_timeout; then
        timeout "$SSH_TIMEOUT" ssh -n -T -i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 \
            -o ServerAliveCountMax=2 -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$KNOWN" \
            -o GlobalKnownHostsFile=/dev/null -o IdentitiesOnly=yes -p "$2" "$SSH_USER@$1" "$REMOTE_CMD" > "$OUT" 2> "$ERR" &
    else
        ssh -n -T -i "$KEY" -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 \
            -o ServerAliveCountMax=2 -o StrictHostKeyChecking=yes -o UserKnownHostsFile="$KNOWN" \
            -o GlobalKnownHostsFile=/dev/null -o IdentitiesOnly=yes -p "$2" "$SSH_USER@$1" "$REMOTE_CMD" > "$OUT" 2> "$ERR" &
    fi
    CHILD=$!
    wait "$CHILD"
    rc=$?
    CHILD=
    return $rc
}

probe() {
    RESULT=sem_resposta
    IDADE=
    VSTATE=
    REPLY=
    for h in $HOSTS; do
        # host[:port] -> host and port (default 22); $h becomes host:port for the log and the state json
        case $h in
        *:*) hp=${h##*:}; hh=${h%:*} ;;
        *) hp=22; hh=$h ;;
        esac
        case $hp in '' | *[!0-9]*) log "CONFIG: bad port in VIGIA_HOSTS entry '$h'; skipped"; continue ;; esac
        h=$hh:$hp
        run_ssh "$hh" "$hp"
        rc=$?
        REPLY=$(oneline < "$OUT")
        case $rc in
        0 | 1 | 2)
            IDADE=$(printf '%s' "$REPLY" | sed -n 's/.*"idade_s"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p')
            VSTATE=$(printf '%s' "$REPLY" | sed -n 's/.*"estado"[[:space:]]*:[[:space:]]*"\([a-z_]*\)".*/\1/p')
            HOST=$h
            if [ "$rc" -eq 0 ]; then
                RESULT=ok
                log "ok host=$h idade_s=${IDADE:-?} estado=${VSTATE:-?}"
            elif [ "$rc" -eq 1 ]; then
                RESULT=socorro
                log "RESCUE triggered by the anvil host=$h reply=$REPLY"
            else
                log "the anvil answered that it is not well (exit 2) host=$h reply=$REPLY"
            fi
            return 0
            ;;
        *)
            log "no answer host=$h rc=$rc err=$(oneline < "$ERR" | cut -c1-200)"
            ;;
        esac
    done
    return 0
}

CFG_ERR=
check_config() {
    e=
    command -v ssh > /dev/null 2>&1 || e="ssh not installed (pkg install openssh)"
    [ -z "$e" ] && [ ! -r "$KEY" ] && e="ssh key missing: $KEY (run bootstrap.sh)"
    [ -z "$e" ] && [ ! -s "$KNOWN" ] && e="known hosts missing/empty: $KNOWN (see anvil/watch/README.md)"
    [ -z "$e" ] && [ -z "$HOSTS" ] && e="VIGIA_HOSTS missing in $CONF (see termux/vigia-atheron.conf.example)"
    if [ -n "$e" ]; then
        # a monitor that cannot even try is a setup problem, not an outage of the anvil: no alert, one log line per change
        [ "$e" = "$CFG_ERR" ] || log "CONFIG: $e"
        CFG_ERR=$e
        return 1
    fi
    CFG_ERR=
    return 0
}

cycle() {
    check_config || return 0
    probe
    if [ "$RESULT" = ok ]; then
        LAST_OK=$(now_s)
    elif [ "$RESULT" = socorro ]; then
        LAST_SOCORRO=$(now_s)
        LAST_SOCORRO_MSG=$REPLY
    fi
    decide
    save_state
    write_json
}

load_state
log "vigia-atheron started (pid $$, every ${INTERVAL}s, hosts: $HOSTS)"
while :; do
    termux-wake-lock 2> /dev/null
    rotate
    cycle
    [ -n "${VIGIA_ONCE:-}" ] && break
    sleep "$INTERVAL" &
    SLEEPER=$!
    wait "$SLEEPER"
    SLEEPER=
done
