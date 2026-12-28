# galaxy-s10

<!-- Gerado por dev-project em 2026-11-16. Mantenha curto (< 200 linhas): só o que o Claude não descobre sozinho lendo o código. -->

## Visão geral
- Área: personal
- O que é: um Galaxy S10 (Exynos, Android 12, tela quebrada) vira nó do homelab Cerberus: fica no USB do atheron 24/7 (adb = âncora de emergência), roda Termux (sshd 8022, só chave) e Tailscale; o nomad o controla por scrcpy através de túnel SSH até o adb do atheron.

## Stack
Python 3 só stdlib (atheron = Debian, python3.13), bash, sh do Termux. Sem gerenciador de pacotes. scrcpy 5.0.1 (Homebrew) e adb (`/usr/bin/adb`) no nomad.

## Comandos
| Ação | Comando |
|---|---|
| Testes do monitor | `python3 -I atheron/tests/test_cerberus_s10.py` |
| Testes do Termux | `bash termux/tests/test_termux.sh` |
| Testes do instalador | `bash atheron/tests/test_installer.sh` |
| Testes do wrapper `s10` | `bash nomad/tests/test_s10.sh` |
| Testes do Wake-on-LAN | `bash atheron/tests/test_wol.sh` |
| Lint | `shellcheck atheron/user-step-s10.sh atheron/user-step-s10-dev.sh atheron/tests/test_s10_dev.sh atheron/wol-atheron.sh atheron/tests/test_wol.sh nomad/s10 nomad/tests/test_s10.sh termux/tests/test_termux.sh atheron/tests/test_installer.sh windows/s10-dev.sh windows/s10-apps.sh windows/tests/test_s10_apps.sh atheron/dev/adb atheron/dev/s10-tela-web atheron/dev/install-dev.sh atheron/tests/test_dev_adb.sh atheron/tests/test_dev_tela.sh atheron/s10-trabalho atheron/user-step-s10-trabalho.sh atheron/tests/test_s10_trabalho_install.sh && shellcheck -s sh atheron/s10-trabalho-profile.sh termux/bootstrap.sh termux/boot/*.sh termux/acordar-atheron termux/dev-setup.sh termux/s10-dev-shell atheron/dev/s10-adb.env.sh atheron/s10-adb atheron/s10-run` |
| Wake-on-LAN no atheron (root) | `/usr/local/sbin/cerberus-wol` (cópia de `atheron/wol-atheron.sh`; `--check`, `--undo`) |
| Instalar no atheron (USUÁRIO) | `bash atheron/user-step-s10.sh` (`--check`, `--undo`) |
| Bootstrap do Termux (USUÁRIO) | ver README.md, seção Termux |
| Ambiente do VS Code (USUÁRIO, root no atheron) | `bash atheron/user-step-s10-dev.sh <chave.pub>` (pelo USB; roda `termux/dev-setup.sh` no Termux), ver README.md, seção "Desenvolver no S10" |
| Testes do passo do VS Code | `bash atheron/tests/test_s10_dev.sh` |
| Testes da conta de dev / tela | `bash atheron/tests/test_dev_adb.sh; bash atheron/tests/test_dev_tela.sh; bash windows/tests/test_s10_apps.sh; podman run --rm -v "$PWD:/repo:Z" -w /repo mcr.microsoft.com/powershell:lts-ubuntu-22.04 pwsh -NoProfile -File windows/tests/test_s10_tela.ps1` |
| Testes da conta de trabalho | `python3 -I atheron/tests/test_s10_trabalho_adb.py; bash atheron/tests/test_s10_trabalho_install.sh` |
| Conta de trabalho no S10 (USUÁRIO, root) | `bash atheron/user-step-s10-trabalho.sh` (`--check`, `--undo`, `--sempre`, `--sempre-undo`) ou `windows/s10-apps.sh --trabalho`; janela: `s10-trabalho liga`, `desliga`, `status`, `log` |
| Testar apps no S10 (USUÁRIO, Windows) | `windows/s10-apps.sh` (root no atheron + Windows), ver README.md, seção "Testar apps no S10" |
| Testes do adb no anvil | `bash anvil/adb/tests/test_install.sh; bash anvil/adb/tests/test_pack.sh; bash anvil/adb/tests/test_setup.sh; python3 -B anvil/adb/tests/test_gate.py; python3 -B anvil/adb/tests/test_proxy.py` |
| Instalar o wrapper (nomad) | `install -m755 nomad/s10 ~/.local/bin/s10; install -D -m600 nomad/s10.local.conf ~/.config/s10/config; install -m644 nomad/s10.desktop ~/.local/share/applications/` |

## Valores do site
IPs, MAC, SSID/BSSID, serial e usuário do Termux NÃO ficam no git: cada parte lê um arquivo local ignorado (`atheron/s10.local.env`, `nomad/s10.local.conf`, `termux/s10.local.conf`), com modelo fictício `*.example` ao lado (tabela no README, "Valores do site"). Os fatos reais da infraestrutura estão no `CLAUDE.local.md` (não versionado, carregado automaticamente). Os testes usam só valores de documentação (`192.0.2.x`, `100.64.0.x`, `02:00:00:00:00:xx`).

## Estrutura
- `atheron/`: `cerberus-s10` (serviço Python), `cerberus-s10.service`, `51-cerberus-s10.rules`, `user-step-s10.sh`, `tests/` (+ `fixtures/` com saídas reais de dumpsys).
- `termux/`: `bootstrap.sh` (roda dentro do Termux; grava `~/.s10.conf` a partir de `s10.local.conf`), `boot/10-sshd.sh`, `boot/20-guardian.sh` (vigia do celular), `tests/`, `authorized_keys.example`.
- `nomad/`: `s10` (wrapper scrcpy), `s10.desktop`, `tests/test_s10.sh` (ssh/adb/scrcpy falsos no PATH).
- VS Code Remote-SSH: chave `s10-dev` com `command=` (`termux/s10-dev-shell`) leva a sessão ao Debian do `proot-distro`; sem sshd no proot (o `chroot` da separação de privilégios falha) e sem porta nova. Reparo `phantom_procs` no guardião (limite de 32 processos fantasmas do Android 12).
- Testar apps a partir do atheron: conta `claude` no grupo `cerberus-s10` (`--dev-user`), `atheron/dev/` (adb de proteção que recusa kill-server/tcpip/-a etc., `ADB_SERVER_SOCKET`, `s10-tela-web` = noVNC em 127.0.0.1:6080 via `adb forward` 15900→5900, unit com `sg`); scrcpy do Windows por `s10tunnel` (porta local 15037). Senha do VNC só no `#` da URL.
- Conta de trabalho (`clubpetro`): NUNCA no grupo `cerberus-s10` (o firewall dela barra o adb de propósito). Usa o intermediário `atheron/s10-trabalho-adb` (Python stdlib; `decide()` puro com lista de permissões, `SyncFilter` só em `/data/local/tmp`, recusa `host:connect`, `reverse`, `input`, `dev:`, pacotes do guardião, forward para 5900/8022), unit só AF_UNIX, janela de 8 h (`s10-trabalho liga`, sudo só restart/stop para o `claude`) ou modo `--sempre` (drop-in `RuntimeMaxSec=infinity` + boot + `/etc/profile.d/s10-trabalho-adb.sh` exporta `ADB_SERVER_SOCKET` só para o grupo s10-trabalho; ver README). Toda mudança na política precisa de caso em `ALLOWED`/`ATTACKS` do teste. Risco aceito e documentado: APK instalado tem rede.
- Wake-on-LAN: `atheron/wol-atheron.sh` (regra udev `81-cerberus-wol.rules`, não mexe em `/etc/network/interfaces`, que é gerado pelo cerberus-ia/net) + `termux/acordar-atheron` (pacote mágico por `socat`, dash sem `\x`) + `s10 acordar-atheron` (fala direto com o Termux, nunca via atheron). Automático no `20-guardian.sh`: Wi-Fi de casa caído → de volta dispara `acordar-atheron` se o atheron não responde (`~/.acordar-atheron.off` desliga). Não dá para simular a queda pelo adb: o `cerberus-s10` religa o Wi-Fi em ≤30 s, antes do ciclo de 60 s do vigia.

- Resumo público: `public_summary()` publica `/run/cerberus-s10-publico/resumo.json` (0644) por LISTA PERMITIDA (sem IP/porta/serial); nunca copie/filtre o `estado.json` (privado, 0640) para ele. O formato é contrato do painel do Kindle (`versao: 1`).
- Guardião: `cerberus-s10` repara o celular (read-then-write) e publica `caminhos` em estado.json; segredo do droidVNC-NG só via `LoadCredential` + stdin do `adb shell`, nunca argv/log. Drills em `docs/testes-de-falha.md`.

- S10 no anvil (situação atual desde 12/2026; os itens do atheron acima descrevem o caminho antigo): `anvil/adb/install.sh` instala o `anvil-s10.service` (só o adb, socket unix) e os gates dos contêineres. A tela é scrcpy pelo `windows/s10-tela.ps1` (túnel SSH até o `127.0.0.1:5037` do contêiner pessoal). Não há mais VNC no anvil; não religue o droidVNC-NG. Ver `anvil/adb/README.md`.

## Convenções
- Branch padrão: `master`. Trabalhe em branches de feature.
- Código e comentários em inglês; docs e mensagens ao usuário em pt-BR. Instaladores no estilo cerberus: "Passo do USUÁRIO", `--check`/`--undo`, backup `*.antes-s10` uma vez, testes antes de instalar, idempotente.
- Parsing do dumpsys é puro (testado com fixtures); IO fica atrás de `run` injetável.

## Cuidados
- O adb server do atheron fica SÓ no socket unix `/run/cerberus-s10/adb.sock` (0660); não pode existir listener TCP :5037. Nunca usar `adb -a`/`adb tcpip`. Verifique: `ss -ltn 'sport = :5037'` vazio. O nomad entra pelo usuário restrito `s10tunnel` (chave com `restrict,...,command=`).
- Serviço roda como usuário `cerberus-s10` (grupo `cerberus-s10`, sem plugdev) com regra udev só para 04e8:6860; a chave adb fica em `/var/lib/cerberus-s10/.android`.
- scrcpy: `--power-off-on-close` só liga o comportamento (sem `=false`); por isso o wrapper não o passa. Túnel: socket local `$XDG_RUNTIME_DIR/s10-adb.sock` + `--force-adb-forward` por 127.0.0.1:27183; áudio desligado nesse caminho. Segredos do VNC: `/etc/credstore/atheron-s10.{vnc-access-key,vnc-password}` (root 0600, `LoadCredential`; F3 do cerberus, grupo g1b); nunca em argv/log. O leitor (`cerberus-s10`) tenta `$CREDENTIALS_DIRECTORY/<id>` e depois o credstore, sem terceiro caminho; o escritor (`user-step-s10.sh`) grava SÓ o credstore (temporário dentro dele, `sync`, rename) e RECUSA enquanto o segredo estiver só em `/etc/cerberus-s10/` como arquivo comum (rode antes `bash reorg/user-step-reorg-credstore.sh --apply --grupo g1b` no checkout do cerberus, `/opt/atheron/src`). `/etc/cerberus-s10/vnc-*` é link de compatibilidade (7 dias) e nunca deve ser escrito. Sem chave: VNC fica desligado (o fallback por UI, sem senha, só com `S10_ALLOW_UNPROTECTED_VNC=1`); VNC exposto sem senha é derrubado. `s10tunnel` tem como shell o `cerberus-s10-estado` (Tailscale SSH ignora authorized_keys); permitopen de socket unix exige colchetes `[/caminho]:*`. Consentimento de MediaProjection nunca é tocado.
- Chaves públicas reais não entram no git (só `authorized_keys.example`).
- Validado no aparelho real em 16/11/2026 (três caminhos + drills de falha; tempos em `docs/testes-de-falha.md`). Ainda sem teste real: VNC pela intent com chave e senha (depende de `--vnc-key`).
