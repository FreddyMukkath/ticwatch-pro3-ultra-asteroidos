#!/bin/bash
# Test a rebuilt hwcomposer QPA plugin on the watch, loaded by the launcher only (no system file changes).
#
#   WATCH=wifi ./qpa-test.sh install        push build-doze/libhwcomposer.stripped.so to ~ceres/.local/lib/workbench-qt/platforms/
#   WATCH=wifi ./qpa-test.sh use stock      launcher loads the rebuilt plugin, stock behaviour (control)
#   WATCH=wifi ./qpa-test.sh use doze       ... and updates always-on frames in DOZE (QPA_HWC2_DOZE_UPDATE_MODE=doze),
#                                           DOZE_BRIGHTNESS=nn scales the backlight to nn % in always-on
#                                           (default 0 = off; use 0 with idle-guard/, which fixes the brightness)
#   WATCH=wifi ./qpa-test.sh use off        UNDO: remove the drop-in, launcher loads the system plugin again
#   WATCH=wifi ./qpa-test.sh status         which plugin the running launcher has loaded, and its settings
#   WATCH=wifi ./qpa-test.sh measure [n]    always-on for n minute changes (default 2): panel idle switches,
#                                           frames sent to the panel (mdp stat 'play', read-only debugfs) and
#                                           failed updates
#
# The drop-in is ~ceres/.config/systemd/user/asteroid-launcher.service.d/workbench-qpa.conf. Deleting it and
# restarting the launcher (or rebooting) always returns to the stock plugin.
# QT_PLUGIN_PATH is used because its folders are searched before /usr/lib/plugins. (QT_QPA_PLATFORM_PLUGIN_PATH
# only adds a fallback folder in Qt 6: the system plugin of the same name still wins.)
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/../watchlink.sh"
wl_target "${WATCH:-wifi}" >/dev/null
E='export LANG=C.UTF-8 XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus'
QTP=/home/ceres/.local/lib/workbench-qt
LIB=$QTP/platforms
DROP=/home/ceres/.config/systemd/user/asteroid-launcher.service.d

status() {
    wl_sh "pid=\$(pidof asteroid-launcher); echo \"launcher pid \$pid\"; grep -o '/[^ ]*libhwcomposer.so' /proc/\$pid/maps | sort -u; tr '\0' '\n' < /proc/\$pid/environ | grep -E 'QPA_HWC2|QT_PLUGIN_PATH'; cat $DROP/workbench-qpa.conf 2>/dev/null | grep -v '^#'" | tr -d '\r'
}

case "${1:-}" in
install)
    f="$HERE/build-doze/libhwcomposer.stripped.so"
    [ -f "$f" ] || { echo "build first: ./build.sh doze" >&2; exit 1; }
    wl_push "$f" /tmp/wb-libhwcomposer.so >/dev/null
    wl_sh "chmod 644 /tmp/wb-libhwcomposer.so; su ceres -c 'mkdir -p $LIB && cp /tmp/wb-libhwcomposer.so $LIB/libhwcomposer.so && chmod 755 $LIB/libhwcomposer.so'; rm -f /tmp/wb-libhwcomposer.so; md5sum $LIB/libhwcomposer.so" | tr -d '\r'
    md5sum "$f"
    ;;
use)
    case "${2:-}" in
    stock) body="[Service]\nEnvironment=QT_PLUGIN_PATH=$QTP\n" ;;
    doze)  body="[Service]\nEnvironment=QT_PLUGIN_PATH=$QTP\nEnvironment=QPA_HWC2_DOZE_UPDATE_MODE=doze\nEnvironment=QPA_HWC2_DOZE_BRIGHTNESS=${DOZE_BRIGHTNESS:-0}\n" ;;
    off)   body="" ;;
    *) echo "use stock|doze|off" >&2; exit 2 ;;
    esac
    hdr="# workbench test (devices/ticwatch-pro3-ultra/display): the launcher loads a rebuilt hwcomposer plugin.\n# Undo: delete this file, systemctl --user daemon-reload, systemctl --user restart asteroid-launcher.\n"
    if [ -n "$body" ]; then
        wl_sh "su ceres -c '$E; mkdir -p $DROP && printf \"$hdr$body\" > $DROP/workbench-qpa.conf && systemctl --user daemon-reload && systemctl --user restart asteroid-launcher'" | tr -d '\r'
    else
        wl_sh "su ceres -c '$E; rm -f $DROP/workbench-qpa.conf; rmdir $DROP 2>/dev/null; systemctl --user daemon-reload; systemctl --user restart asteroid-launcher'" | tr -d '\r'
    fi
    sleep 8
    status
    ;;
status) status ;;
measure)
    n=${2:-2}
    wl_sh "echo 'wbmeasure $(( (n + 2) * 60 ))000000000' > /sys/power/wake_lock
        T=\$(date '+%Y-%m-%d %H:%M:%S'); mcetool --unblank-screen >/dev/null; sleep 1; mcetool --blank-screen >/dev/null; sleep 3
        st() { echo \"\$(date +%T) up \$(cut -d' ' -f1 /proc/uptime) \$(cat /sys/class/graphics/fb0/show_blank_event) | \$(grep -E 'intf' /sys/kernel/debug/mdp/stat | tr -s '\t\n ' ' ')\"; }
        st; k=\$(dmesg | wc -l)
        for i in \$(seq $n); do s=\$(date +%S); s=\${s#0}; sleep \$(( 60 - s + 4 )); st; done
        new=\$(dmesg | tail -n +\$((k + 1)))
        echo \"over $n minute change(s): idle off (1->0) \$(echo \"\$new\" | grep -c 'Idle (1->0)'), idle on (0->1) \$(echo \"\$new\" | grep -c 'Idle (0->1)'), stays idle (1->1) \$(echo \"\$new\" | grep -c 'Idle (1->1)')\"
        echo \"\$new\" | grep -E 'set_idle_mode|mdss|underrun|timeout|fail' | tail -n 8
        echo \"launcher messages since \$T:\"; journalctl --no-pager -o cat --since \"\$T\" _COMM=asteroid-launch | grep -iE 'validate|accept|present|hwc|doze|power|error|fail' | sort | uniq -c | head -n 10
        mcetool --unblank-screen >/dev/null; echo wbmeasure > /sys/power/wake_unlock" | tr -d '\r'
    ;;
*) sed -n 2,14p "$0"; exit 2 ;;
esac
