# Vigia externo do anvil (o S10 pergunta, o anvil responde)

O S10 roda o `30-vigia-atheron.sh` no Termux e, a cada 60 s, pergunta por SSH se o `anvil` está bem. Depois de 3 falhas
seguidas ele gera um alerta. Esta pasta é a parte do `anvil`: uma conta que só devolve essa resposta.

| Resposta | Saída | O que o S10 entende |
|---|---|---|
| `{"ok":true,"idade_s":0,"estado":"ok"}` | 0 | o `anvil` responde e o Incus está ativo |
| `{"ok":false,"idade_s":0,"estado":"incus_parado"}` | 2 | falha |
| sem resposta em nenhum dos caminhos (tailnet, cabo, Wi-Fi) | - | falha |

A conta `anvil-s10-watch` não tem senha nem pasta própria. A chave só vale das origens informadas, com um comando fixo,
sem terminal e sem túnel. O comando só lê: não encerra nem reinicia nada.

## Instalar (root no anvil)

Copie esta pasta como root para `/root` e rode com a chave **pública** do S10 (`~/.ssh/vigia_atheron.pub` no Termux):

```
bash install.sh s10.pub <ip-do-s10-na-tailnet>,<rede-local>
bash install.sh --check     # 0 = instalado, 10 = falta algo
bash install.sh --undo
```

O `sshd` só é recarregado, e só depois de `sshd -t` aprovar a configuração.

## Instalar (Termux, no S10)

O script é o [`termux/boot/30-vigia-atheron.sh`](../../termux/boot/30-vigia-atheron.sh); o `bootstrap.sh` não o instala.
Ele precisa de três coisas que não ficam no git:

- `~/.ssh/vigia_atheron`: a chave dele, criada no próprio Termux (`ssh-keygen -t ed25519 -N '' -C s10-vigia -f ~/.ssh/vigia_atheron`);
- `~/.ssh/known_hosts_atheron`: a chave de cada endereço do `anvil`, conferida com a do servidor;
- `~/.config/cerberus/vigia-atheron.conf` (0600): endereços e ntfy; modelo em `termux/vigia-atheron.conf.example`.

```
cp 30-vigia-atheron.sh ~/.termux/boot/ && chmod 700 ~/.termux/boot/30-vigia-atheron.sh
kill "$(cat ~/.local/state/cerberus/vigia-atheron.pid)"      # se já estava rodando
(sh ~/.termux/boot/30-vigia-atheron.sh > /dev/null 2>&1 &)
tail ~/.local/state/cerberus/vigia-atheron.log               # espera "ok host=..."
```

## Alertas

Sem `VIGIA_NTFY_URL` nesse mesmo arquivo, o alerta fica só no log do S10
(`~/.local/state/cerberus/vigia-atheron.log`). A notificação na tela depende do aplicativo Termux:API. O endereço do
ntfy é segredo: não vai para o git.

## Testes

```
bash anvil/watch/tests/test_watch.sh   # a resposta e o instalador do anvil
bash termux/tests/test_vigia.sh        # o script do S10
```
