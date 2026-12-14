#!/bin/bash
# Essential-mode test (TicWatch Pro 3 Ultra / rubyfish, AsteroidOS): run AsteroidOS's own lcd-tools steps
# for Mobvoi's "band mode" (sync time, step counter on, prepare-timepiece), save what the MCU logs, then
# power off through logind the way Settings -> Power does. The watch must be off the charger.
#   ./essential-test.sh prepare     run the lcd-tools steps as ceres (sync time and step counter work;
#                                   prepare-timepiece fails there: it needs root) and save the log
#   ./essential-test.sh run         prepare-timepiece as root, then power off (the real test)
#   ./essential-test.sh poweroff    power the watch off
#   ./essential-test.sh after       after the next boot: save what the MCU and AsteroidOS logged
# Nothing here writes to nanohub sysfs; all MCU commands go through Mobvoi's libmcutool via lcd-tools.
set -euo pipefail
cd "$(dirname "$0")/.."
. ./watchlink.sh
wl_target "${WATCH:-wifi}"
mkdir -p mcu/logs
log=mcu/logs/essential-$(date +%Y%m%d-%H%M%S)-${1:-}.log
E='export LANG=C.UTF-8 XDG_RUNTIME_DIR=/run/user/1000 DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus'

case "${1:-}" in
prepare)
    wl_sh "set -e
        on=\$(cat /sys/class/power_supply/pc_port/online /sys/class/power_supply/usb/online /sys/class/power_supply/dc/online | tr -d '\n')
        [ \"\$on\" = 000 ] || { echo 'REFUSED: the watch is on the charger'; exit 1; }
        echo \"== \$(date '+%F %T') battery \$(cat /sys/class/power_supply/battery/capacity) %\"
        n=\$(dmesg | wc -l)
        for step in --sync-time --enable-stepcounter --prepare-timepiece; do
            echo \"== lcd-tools \$step\"
            su ceres -c '$E; lcd-tools '\$step 2>&1 | grep -v -i locale || true
            sleep 2
        done
        sleep 3
        echo '== kernel log since the first step (nanohub, display)'
        dmesg | tail -n +\$((n + 1)) | grep -E 'nanohub|mdss|panel|lcd|LCD' | grep -vE 'acc client|Reporting timer|\\[FG\\]' | cut -c1-160 | tail -n 80" \
        2>&1 | tr -d '\r' | tee "$log"
    ;;
run)
    # As root (approved 2026-12-13): prepare-timepiece needs root to write lcd_mutex 1/0, the AMOLED load
    # switch (0 = panel power off until reboot) and nanohub `mode` = 1 (BAND). The kernel re-sends BAND at
    # shutdown and NORMAL at the next boot. Runs detached and logs to the persistent journal (tag
    # essential-test), because the screen goes dark and the watch powers off right after.
    wl_sh "on=\$(cat /sys/class/power_supply/pc_port/online /sys/class/power_supply/usb/online /sys/class/power_supply/dc/online | tr -d '\n')
        [ \"\$on\" = 000 ] || { echo 'REFUSED: the watch is on the charger'; exit 1; }
        echo \"\$(date '+%F %T') battery \$(cat /sys/class/power_supply/battery/capacity) %, lcd_mutex \$(cat /sys/class/nanohub/nanohub/lcd_mutex)\"
        nohup sh -c 'logger -t essential-test start; lcd-tools --prepare-timepiece 2>&1 | logger -t essential-test; logger -t essential-test \"lcd_mutex now \$(cat /sys/class/nanohub/nanohub/lcd_mutex)\"; dmesg | tail -n 15 | logger -t essential-test; sleep 3; logger -t essential-test poweroff; busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager PowerOff b false' >/dev/null 2>&1 &
        echo started" 2>&1 | tr -d '\r' | tee "$log"
    ;;
poweroff)
    echo "$(date '+%F %T') powering off via logind" | tee "$log"
    wl_sh "su ceres -c '$E; busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager PowerOff b false'" 2>&1 | tr -d '\r' | tee -a "$log" || true
    ;;
after)
    wl_sh "echo \"== up since \$(uptime -s), battery \$(cat /sys/class/power_supply/battery/capacity) %\"
        echo '== previous boot: last lines'; journalctl --no-pager -o short-precise -b -1 | tail -n 25 | cut -c1-160
        echo '== this boot: nanohub'; dmesg | grep -E 'nanohub' | grep -iE 'band|mode|step|lcd|screen|err|fail' | head -n 40 | cut -c1-160
        echo '== this boot: failed units'; systemctl --failed --no-legend; su ceres -c '$E; systemctl --user --failed --no-legend'" \
        2>&1 | tr -d '\r' | tee "$log"
    ;;
*) sed -n 2,10p "$0"; exit 2 ;;
esac
echo "log: $log"
