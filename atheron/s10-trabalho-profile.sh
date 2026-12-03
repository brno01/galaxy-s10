# galaxy-s10 atheron/user-step-s10-trabalho.sh --sempre -> /etc/profile.d/s10-trabalho-adb.sh
# For members of the group s10-trabalho only (the work account): plain `adb` (and Flutter/Android tooling that runs the
# adb binary) talks to the S10 through the filtering broker instead of starting its own adb server. Set even when the
# socket is absent (broker stopped): adb then fails with "cannot connect to daemon" instead of silently listing nothing.
# ADB_SERVER_SOCKET wins over ANDROID_ADB_SERVER_PORT/ADDRESS in the adb client (tested), so an own-profile
# ANDROID_ADB_SERVER_PORT does not break this. Opt out: S10_TRABALHO_OFF=1 in the environment or the file
# ~/.config/s10-trabalho.off. The group is the gate: nobody else gets anything, and raw access still needs cerberus-s10.
if [ -z "${S10_TRABALHO_OFF:-}" ] && [ -z "${ADB_SERVER_SOCKET:-}" ] && [ -n "${HOME:-}" ] \
    && [ ! -e "$HOME/.config/s10-trabalho.off" ]; then
    case " $(id -Gn 2>/dev/null) " in
    *" s10-trabalho "*) ADB_SERVER_SOCKET=localfilesystem:${S10_TRABALHO_SOCKET:-/run/s10-trabalho/adb.sock}; export ADB_SERVER_SOCKET ;;
    esac
fi
