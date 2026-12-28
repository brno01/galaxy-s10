# S10 por adb dentro dos contêineres do anvil

O `install.sh` instala o servidor adb do S10 no anvil (`anvil-s10.service`, USB, só no socket
`/run/anvil-s10/adb.sock`) e as portas dos contêineres. O usuário de sistema `anvil-s10` precisa existir.

## Tela no Windows (scrcpy)

A tela é o scrcpy, pelo adb do contêiner pessoal e pelo mesmo SSH do VS Code, sem porta nova na rede:

```
nomad: scrcpy ── ssh -L 15037 e 27183 ──> anvil-dev-personal 127.0.0.1:5037 ──> gate ──> adb do anvil ──USB──> S10
```

Uma vez, no PowerShell do nomad:

```powershell
winget install --id Genymobile.scrcpy -e
New-Item -ItemType Directory -Force "$env:LOCALAPPDATA\s10" | Out-Null
curl.exe -fsSL -o "$env:LOCALAPPDATA\s10\s10-tela.ps1" https://raw.githubusercontent.com/brno01/galaxy-s10/master/windows/s10-tela.ps1
powershell -ExecutionPolicy Bypass -File "$env:LOCALAPPDATA\s10\s10-tela.ps1" -Atalhos
```

O `-Atalhos` cria "S10 tela" na área de trabalho e no menu Iniciar (Ctrl+Alt+S). `-Rapido` serve para rede ruim e
`-Maquina <apelido>` para outro apelido SSH.

Para só acender a tela, sem janela: `s10-acordar` no contêiner pessoal (o clubpetro não pode: a política dele recusa
`input`). Instale uma vez, a partir do checkout: `install -m 755 atheron/dev/s10-acordar ~/.local/bin/`.

O VNC (droidVNC-NG no celular, noVNC e `tailscale serve` no anvil) foi desligado em 2026-12-28. Ele tinha dois
problemas: o adb rodava dentro do serviço da tela e caía junto quando o VNC voltava sem senha, e o app voltava sem
senha a cada reinício do celular. O que se perdeu: a tela no navegador, e a tela quando o USB ou o anvil estão fora.

## Como funciona

```
contêiner (adb, Flutter, IDE)          host anvil
  127.0.0.1:5037                       <gateway da ponte>:15037|15038
  anvil-s10-adb-proxy  ─── ponte ───>  anvil-s10-gate  ──> /run/anvil-s10/adb.sock ──USB──> S10
  (abre os `adb forward` aqui)         (quem pode e o quê)
```

- **Sem configuração no IDE**: o repasse ocupa a porta padrão do adb no contêiner. Não defina `ADB_SERVER_SOCKET`.
- **`adb forward`**: num servidor remoto a porta abriria no host e o Flutter não a alcançaria. O repasse responde o
  `forward` ele mesmo, abre a porta no contêiner e leva cada conexão como um fluxo `tcp:N` do aparelho. Não precisa
  de `--host-vmservice-port` nem de outra porta no firewall.
- **Barreiras** (o adb não tem autenticação): nftables (ponte + IP + MAC), `IPAddressAllow` da unit e a checagem de
  origem no próprio gate. Sem `adb -a` (ele abriria os forwards em todas as interfaces do host, LAN inclusa).

| Contêiner | Porta | Pode | Não pode |
|---|---|---|---|
| personal | 15037 | o aparelho inteiro (shell, install, sync, portas) | `connect`, `pair`, `reverse`, forward no host, `kill-server`, `tcpip`, `usb` |
| clubpetro | 15038 | a lista do intermediário (`atheron/s10-trabalho-adb`) | todo o resto, e as portas 5555, 5900 e 8022 do aparelho |

O que o personal não pode é o que faria o servidor **no host** abrir conexão ou porta (um `reverse` alcançaria o
`localhost` do anvil) ou derrubaria o servidor adb.

## Passo 50 do bootstrap: precisa mudar

A tabela `anvil_host` termina a chain `input` com `drop` para as pontes. No nftables um `accept` em outra tabela não
desfaz esse `drop`, e uma regra inserida à mão faria o `anvil-isolation-test` fechar a rede dos contêineres. Por isso
`dotfiles-step50-host-access.patch` (branch `feat/anvil-bootstrap-base` do dotfiles) faz o passo 50 ler
`/etc/anvil/host-access.d/*.conf`, uma linha `PAPEL,PORTA`. Os endereços continuam vindo do `--dev-container`. O arquivo
do S10 é próprio (`anvil-s10-adb.conf`) e sobrevive a qualquer reaplicação. **Commite o patch no dotfiles**: recopiar o
bootstrap sem ele fecha as portas de novo (falha fechado).

## Bloco do dono

Antes, no contêiner personal, com o checkout no `master` atualizado: `bash ~/development/galaxy-s10/anvil/adb/pack.sh`. Revise o que vai rodar
como root (o sha256 só garante que o arquivo chegou igual, não quem o escreveu).

No host, como root. Ajuste `B` e a configuração se o seu bootstrap estiver em outro lugar:

```bash
bash -e <<'BLOCK'
B=/root/anvil-bootstrap          # cópia root do bootstrap (tem steps/ e anvil-bootstrap.sh)
CONF=/root/anvil.conf            # o --config que você usa no bootstrap
d=/root/anvil-s10-adb
rm -rf "$d"; install -d -m 700 "$d"
incus file pull --project personal anvil-dev-personal/home/claude/.cache/anvil-tmp/anvil-s10-adb.tar.gz "$d/pkg.tar.gz"
echo "23e3a2172927124b9ec5e6fd1d285d763011dbce93bf28fd1cbacaea6717befd  $d/pkg.tar.gz" | sha256sum -c
tar -xzf "$d/pkg.tar.gz" -C "$d" --no-same-owner

# 1. passo 50: patch na cópia root
grep -q host-access.d "$B/steps/50-nftables.sh" \
  || (cd "$B" && GIT_CEILING_DIRECTORIES=$(dirname "$B") git apply -p2 "$d/anvil/adb/dotfiles-step50-host-access.patch")
grep -q host-access.d "$B/steps/50-nftables.sh"

# 2. gate
"$d/anvil/adb/install.sh" --check || [ $? = 10 ]
"$d/anvil/adb/install.sh"

# 3. firewall: confira o que vai mudar antes de aplicar
"$B/anvil-bootstrap.sh" --check --step 50 --config "$CONF"
"$B/anvil-bootstrap.sh" --step 50 --config "$CONF"
"$d/anvil/adb/install.sh" --check

# 4. script do contêiner clubpetro (o personal já tem o repositório)
incus file push -r --create-dirs --project clubpetro "$d/anvil/adb/container" anvil-dev-clubpetro/var/tmp/anvil-s10-adb/
BLOCK
```

No terminal de cada contêiner, como o usuário de desenvolvimento (precisa de `adb`: platform-tools do Android SDK ou
`apt install adb`, este como root):

```bash
# personal
bash ~/development/galaxy-s10/anvil/adb/container/setup.sh --role personal
# clubpetro
bash /var/tmp/anvil-s10-adb/setup.sh --role clubpetro    # o push põe os arquivos direto nesta pasta
# nos dois
bash <caminho>/setup.sh --role <papel> --check && adb devices -l
```

Pacotes de trabalho (opcional, restringe `clear`, `uninstall` e afins), no host:
`echo 'S10_TRABALHO_PACOTES=com.exemplo' > /etc/anvil/s10-adb-clubpetro.local` e
`systemctl restart anvil-s10-adb-clubpetro`.

O contêiner do trabalho nega a saída por padrão: depois do passo 50, rode também o passo 60 do bootstrap, que libera a
15038 na ACL `anvil-clubpetro-egress` a partir da mesma declaração.

## Desfazer

No contêiner: `setup.sh --undo`. No host: `install.sh --undo` e depois o passo 50 de novo (tira as regras). O patch pode
ficar: sem arquivo em `host-access.d`, as regras são as de antes.

## Limites

- `adb reverse` não funciona (recusado). App no celular que precisa de um backend do contêiner usa outro caminho
  (tailnet, por exemplo).
- Os forwards somem se o repasse reiniciar.
- Todo processo do contêiner (inclusive agentes e contêineres aninhados) alcança o aparelho com o papel dele.
- Os dois papéis usam o mesmo celular: o clubpetro lê `logcat` e tira captura de tela do que estiver aberto, e um app
  instalado é um programa real, com rede.
- A tela depende do USB e do anvil. Sem eles resta o sshd do Termux, sem tela.
- Reaplicar o `install.sh` com a unit do adb mudada reinicia o adb: derruba o scrcpy e o `flutter run` abertos.

## Testes

```bash
cd anvil/adb/tests
python3 -B test_gate.py && python3 -B test_proxy.py
ANVIL_ADB=/caminho/platform-tools/adb python3 -B test_real_adb.py   # cliente adb real; sem a variável, pula
bash test_install.sh && bash test_setup.sh && bash test_pack.sh
bash test_step50_patch.sh        # usa ANVIL_BOOTSTRAP_SRC ou o worktree dotfiles-anvil-base
python3 -B ../../../atheron/tests/test_s10_trabalho_adb.py
```
