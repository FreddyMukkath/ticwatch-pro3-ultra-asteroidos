#!/usr/bin/env bash
# Work on the watch over Wi-Fi (ssh) instead of the dock's USB.
#   wifi-debug.sh setup [serial]          over USB, once: key login for root and ceres, password
#                                         logins off, host key pinned; then shows the Wi-Fi state
#   wifi-debug.sh find [serial]           the watch's Wi-Fi address (over USB if connected, else
#                                         looked up on the LAN by its MAC); saved as target "wifi"
#   wifi-debug.sh status [target]         network, address, Bluetooth mode, ssh reachability
#   wifi-debug.sh shell [target] [user]   interactive ssh (root by default)
#   wifi-debug.sh awake [target] [min|off]  keep the watch from suspending (Wi-Fi sleeps with it);
#                                         default 30 min, expires by itself
#   wifi-debug.sh undo [serial]           over USB: remove the keys and the sshd drop-in (stock ssh)
# Targets: see watchlink.sh (adb serial, address, or "wifi"). Default: WATCH_SERIAL for USB
# commands, "wifi" for the others.
# Joining a Wi-Fi network is done on the watch: Settings > Wi-Fi.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=watchlink.sh
. "$HERE/watchlink.sh"
USB_SERIAL="$WATCH_SERIAL"   # from the environment or private/local.conf (watchlink.sh)
DROPIN=/etc/ssh/sshd_config.d/10-workbench.conf
KEY="$WL_SSHDIR/id_ed25519"

need_usb() {
    wl_target "${1:-$USB_SERIAL}"
    [ "$WL_MODE" = adb ] || { echo "this needs the watch on USB (an adb serial)"; exit 1; }
    wl_ok || { echo "$WL_T is not connected over USB"; exit 1; }
}

wifi_info() {  # prints: <state> <address or -> <network name or ->
    wl_sh 'a=$(ip -4 -o addr show wlan0 2>/dev/null | awk "{print \$4}" | cut -d/ -f1 | head -n 1)
           n=$(connmanctl services 2>/dev/null | awk "/^\*.[OR]/ {print \$2; exit}")
           echo "$( [ -n "$a" ] && echo connected || echo not-connected ) ${a:--} ${n:--}"' | tr -d '\r'
}

case "${1:-}" in
setup)
    need_usb "${2:-}"
    mkdir -p "$WL_SSHDIR"; chmod 700 "$WL_DIR/private" "$WL_SSHDIR"
    if [ ! -f "$KEY" ]; then
        ssh-keygen -q -t ed25519 -N "" -C "workbench-ticwatch" -f "$KEY"
        echo "made key $KEY"
    fi
    PUB="$(cat "$KEY.pub")"
    # Pin the watch's host key, read over USB
    HOSTKEY="$(wl_sh cat /etc/ssh/ssh_host_ecdsa_key.pub | tr -d '\r' | awk '{print $1, $2}')"
    [ -n "$HOSTKEY" ] || { echo "could not read the watch's host key"; exit 1; }
    echo "$WL_ALIAS $HOSTKEY" > "$WL_SSHDIR/known_hosts"
    wl_sh "cat /sys/class/net/wlan0/address" | tr -d '\r' > "$WL_SSHDIR/mac"
    # Authorise the key for root and ceres (only our line is added)
    wl_sh "for h in /root:root /home/ceres:ceres; do d=\${h%%:*}/.ssh; u=\${h##*:};
             mkdir -p \$d; touch \$d/authorized_keys; grep -qxF '$PUB' \$d/authorized_keys || echo '$PUB' >> \$d/authorized_keys;
             chown -R \$u:\$u \$d; chmod 700 \$d; chmod 600 \$d/authorized_keys; done"
    # Key logins only. sshd takes the first value it reads, and sshd_config includes the
    # drop-ins before its own "PermitEmptyPasswords yes", so this file wins.
    wl_sh "cat > $DROPIN.tmp <<'EOF'
# Added by the workbench (wifi-debug.sh setup): key logins only. Stock AsteroidOS lets ceres log
# in with an empty password (and sudo to root with it) from any network the watch joins.
# Delete this file to go back to that (wifi-debug.sh undo).
PasswordAuthentication no
PermitEmptyPasswords no
KbdInteractiveAuthentication no
PermitRootLogin prohibit-password
EOF
chmod 644 $DROPIN.tmp && mv $DROPIN.tmp $DROPIN"
    EFFECTIVE="$(wl_sh "sshd -T 2>&1 | grep -iE '^(passwordauthentication|permitemptypasswords|kbdinteractiveauthentication|permitrootlogin) '" | tr -d '\r')"
    echo "$EFFECTIVE"
    grep -qx "permitemptypasswords no" <<< "$EFFECTIVE" && grep -qx "passwordauthentication no" <<< "$EFFECTIVE" \
        || { echo "sshd did not take the settings: check $DROPIN"; exit 1; }
    read -r STATE ADDR NET <<< "$(wifi_info)"
    if [ "$STATE" = connected ]; then
        echo "$ADDR" > "$WL_SSHDIR/address"
        echo "Wi-Fi: $NET, $ADDR (saved as target \"wifi\")"
    else
        echo "Wi-Fi: not connected. Join a network on the watch (Settings > Wi-Fi), then run: $0 find"
    fi
    ;;
find)
    MAC="$(cat "$WL_SSHDIR/mac" 2>/dev/null || true)"
    ADDR=""
    if wl_target "${2:-$USB_SERIAL}" 2>/dev/null && [ "$WL_MODE" = adb ] && wl_ok; then
        read -r STATE ADDR NET <<< "$(wifi_info)"
        [ "$STATE" = connected ] || { echo "the watch is not on Wi-Fi (Settings > Wi-Fi)"; exit 1; }
        echo "over USB: $NET, $ADDR"
    else
        [ -n "$MAC" ] || { echo "MAC unknown: run setup over USB first"; exit 1; }
        find_mac() { ip neigh | awk -v m="$MAC" 'tolower($5) == tolower(m) && $1 ~ /\./ {print $1; exit}'; }
        ADDR="$(find_mac)"
        if [ -z "$ADDR" ]; then
            for NETW in $(ip -4 -o addr show scope global | awk '{print $4}'); do
                echo "scanning $NETW for $MAC…"
                nmap -sn -n "$NETW" >/dev/null 2>&1 || true
            done
            ADDR="$(find_mac)"
        fi
        [ -n "$ADDR" ] || { echo "not found on the LAN (asleep, or not on this network?)"; exit 1; }
        echo "on the LAN: $ADDR ($MAC)"
    fi
    echo "$ADDR" > "$WL_SSHDIR/address"
    ;;
status)
    wl_target "${2:-wifi}"
    if ! wl_ok; then echo "$WL_T: not reachable over $WL_MODE"; exit 1; fi
    echo "reachable over $WL_MODE ($WL_T)"
    read -r STATE ADDR NET <<< "$(wifi_info)"
    echo "Wi-Fi: $STATE, $NET, $ADDR"
    wl_sh 'printf "Bluetooth: %s, powered %s\n" "$(awk -F"= *" "/^ControllerMode/ {print \$2}" /etc/bluetooth/main.conf)" "$(busctl get-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Powered 2>/dev/null | cut -d" " -f2)";
           printf "battery: %s%% %s\n" "$(cat /sys/class/power_supply/battery/capacity)" "$(cat /sys/class/power_supply/battery/status)";
           printf "ssh drop-in: %s\n" "$(test -f '"$DROPIN"' && echo key-only || echo MISSING, stock password-less logins)"' | tr -d '\r'
    ;;
shell)
    wl_target "${2:-wifi}"
    [ "$WL_MODE" = ssh ] || { echo "for USB use: adb -s $WL_T shell"; exit 1; }
    WL_USER="${3:-root}"
    exec ssh -i "$KEY" -o IdentitiesOnly=yes -p "$WL_PORT" -o HostKeyAlias="$WL_ALIAS" \
        -o UserKnownHostsFile="$WL_SSHDIR/known_hosts" -o StrictHostKeyChecking=yes -o ServerAliveInterval=15 \
        "$WL_USER@$WL_HOST"
    ;;
awake)
    wl_target "${2:-wifi}"
    MIN="${3:-30}"
    if [ "$MIN" = off ]; then
        wl_sh "echo wbdebug > /sys/power/wake_unlock" && echo "released"
    else
        [[ "$MIN" =~ ^[0-9]+$ ]] && [ "$MIN" -ge 1 ] && [ "$MIN" -le 240 ] || { echo "minutes: 1-240 or off"; exit 1; }
        wl_sh "echo 'wbdebug $((MIN * 60))000000000' > /sys/power/wake_lock" && echo "kept awake for $MIN min (wake lock 'wbdebug')"
    fi
    ;;
undo)
    need_usb "${2:-}"
    PUB="$(cat "$KEY.pub" 2>/dev/null || true)"
    wl_sh "rm -f $DROPIN"
    if [ -n "$PUB" ]; then
        wl_sh "for f in /root/.ssh/authorized_keys /home/ceres/.ssh/authorized_keys; do
                 [ -f \$f ] || continue
                 grep -vxF '$PUB' \$f > \$f.tmp || true
                 cat \$f.tmp > \$f; rm -f \$f.tmp
                 [ -s \$f ] || rm -f \$f
               done; rmdir /home/ceres/.ssh 2>/dev/null; true"
    fi
    echo "removed the drop-in and our key; the watch's ssh is back to stock (empty-password logins)"
    ;;
*)
    sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'
    exit 1
    ;;
esac
