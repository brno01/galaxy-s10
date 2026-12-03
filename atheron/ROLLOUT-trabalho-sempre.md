# Rollout: S10 sempre disponível na conta de trabalho

Root no atheron, a partir de um checkout com este código (branch mesclada). Nada aqui toca `/home/clubpetro`.

```
cd <checkout>/galaxy-s10
bash atheron/user-step-s10-trabalho.sh --check          # estado atual; esperado: modo JANELA, sem FALTA
bash atheron/user-step-s10-trabalho.sh                  # atualiza o código instalado (roda os testes antes)
bash atheron/user-step-s10-trabalho.sh --sempre         # drop-in + boot + /etc/profile.d, reinicia o intermediário
bash atheron/user-step-s10-trabalho.sh --check          # esperado: modo SEMPRE, tudo ok
systemctl show -p RuntimeMaxUSec,Restart,Requires,Wants s10-trabalho-adb.service   # infinity / on-failure / sem cerberus-s10 em Requires
ls -l /etc/systemd/system/multi-user.target.wants/s10-trabalho-adb.service
```

Verificação como a conta de trabalho (login novo, para pegar grupo e profile.d):

```
runuser -u clubpetro -- bash -lc 'env | grep ADB; adb devices; adb shell getprop ro.product.model'
runuser -u clubpetro -- bash -lc 'p=$(adb forward tcp:0 tcp:43999); echo "forward na porta $p"; adb forward --list; adb forward --remove tcp:$p'
runuser -u clubpetro -- bash -lc 'adb shell nc 192.0.2.1 22; adb connect 192.0.2.1:5555'   # esperado: recusado
runuser -u clubpetro -- bash -lc 'id -nG | tr " " "\n" | grep -x cerberus-s10 || echo "fora do cerberus-s10: ok"'
journalctl -u s10-trabalho-adb.service -n 20 --no-pager -o short-iso                       # OK / RECUSADO
```

Esperado: `ADB_SERVER_SOCKET=localfilesystem:/run/s10-trabalho/adb.sock`, o S10 em `adb devices`, o modelo do aparelho, a porta
do `forward` entre 32768 e 60999 e o `--remove` aceito, os dois últimos recusados com "recusado".

Reinício e boot: `systemctl restart cerberus-s10` e confira `s10-trabalho status` (SEMPRE ligado) e o `adb devices` da conta de
trabalho de novo; num reboot, `systemctl is-active s10-trabalho-adb` deve dar `active` sozinho.

VS Code (Windows): "Remote-SSH: Kill VS Code Server on Host" em `atheron-trabalho`, reconectar, `flutter devices` no terminal
integrado. Se o Flutter pedir algo recusado, `s10-trabalho log 40` na conta pessoal mostra o motivo.

Desfazer: `bash atheron/user-step-s10-trabalho.sh --sempre-undo` (volta à janela de 8 h e fecha a atual).
