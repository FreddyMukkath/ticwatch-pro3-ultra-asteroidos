#!/bin/bash
# Install the panel idle guard on the watch as a root service (see panel-idle-guard.c for what it does).
#   WATCH=wifi ./install.sh install    build (if needed), push, enable and start
#   WATCH=wifi ./install.sh remove     stop, disable and delete both files
#   WATCH=wifi ./install.sh status     service state, last log lines, panel power mode
set -eu
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/../../watchlink.sh"
wl_target "${WATCH:-wifi}" >/dev/null
BIN=/usr/sbin/panel-idle-guard
UNIT=/etc/systemd/system/panel-idle-guard.service
case "${1:-}" in
install)
    if [ ! -f "$HERE/panel-idle-guard" ] || [ "$HERE/panel-idle-guard.c" -nt "$HERE/panel-idle-guard" ]; then
        ( . ~/asteroidos-sdk/environment-setup-armv7vehf-neon-oe-linux-gnueabi >/dev/null 2>&1
          cd "$HERE" && $CC $CFLAGS -O2 -Wall -Wextra $LDFLAGS -o panel-idle-guard panel-idle-guard.c && $STRIP panel-idle-guard )
    fi
    wl_push "$HERE/panel-idle-guard" /tmp/wb-panel-idle-guard >/dev/null
    wl_push "$HERE/panel-idle-guard.service" /tmp/wb-panel-idle-guard.service >/dev/null
    wl_sh "systemctl stop panel-idle-guard 2>/dev/null; systemctl reset-failed panel-idle-guard 2>/dev/null
        cp /tmp/wb-panel-idle-guard $BIN && chown root:root $BIN && chmod 755 $BIN
        cp /tmp/wb-panel-idle-guard.service $UNIT && chown root:root $UNIT && chmod 644 $UNIT
        rm -f /tmp/wb-panel-idle-guard /tmp/wb-panel-idle-guard.service
        systemctl daemon-reload && systemctl enable --now panel-idle-guard 2>&1 | grep -v '^Created symlink' || true
        md5sum $BIN; systemctl is-enabled panel-idle-guard; systemctl is-active panel-idle-guard" | tr -d '\r'
    md5sum "$HERE/panel-idle-guard"
    ;;
remove)
    wl_sh "systemctl disable --now panel-idle-guard; rm -f $BIN $UNIT; systemctl daemon-reload; echo removed" | tr -d '\r'
    ;;
status)
    wl_sh "systemctl is-enabled panel-idle-guard; systemctl is-active panel-idle-guard; dmesg | grep panel-idle-guard | tail -n 5
        M=/sys/kernel/debug/mdp; echo '0a 1' > \$M/panel_off && echo \"power mode \$(cat \$M/panel_reg | cut -d' ' -f2) (0x9c normal, 0xdc idle), state \$(cut -d= -f2 /sys/class/graphics/fb0/show_blank_event)\"" | tr -d '\r'
    ;;
*) sed -n 2,5p "$0"; exit 2 ;;
esac
