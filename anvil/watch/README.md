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

No Termux, aponte o vigia para a conta em `~/.config/cerberus/vigia-atheron.conf` e reinicie-o:

```
VIGIA_USER=anvil-s10-watch
```

## Alertas

Sem `VIGIA_NTFY_URL` nesse mesmo arquivo, o alerta fica só no log do S10
(`~/.local/state/cerberus/vigia-atheron.log`). A notificação na tela depende do aplicativo Termux:API. O endereço do
ntfy é segredo: não vai para o git.

## Testes

```
bash anvil/watch/tests/test_watch.sh
```
