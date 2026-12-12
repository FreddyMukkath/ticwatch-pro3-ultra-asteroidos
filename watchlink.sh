# Reach the watch over USB (adb) or Wi-Fi (ssh). Source it, then:
#   wl_target <target>         pick the watch: sets WL_MODE (adb|ssh)
#   wl_sh <command>            run a root shell command on the watch (exit status is kept over ssh)
#   wl_push <local> <remote>   copy a file to the watch
#   wl_pull <remote> <local>   copy a file from the watch
#   wl_ok                      is it reachable?
# <target>:
#   an adb serial                              USB (empty: WATCH_SERIAL from private/local.conf)
#   an address with a dot, [:port] optional   Wi-Fi, e.g. 192.168.1.50 (also ssh:<host>[:port])
#   wifi                                       the address wifi-debug.sh last found
# The ssh login uses the key and the pinned host key that "wifi-debug.sh setup" made over USB
# (private/ssh/), so another device on the network can't pose as the watch.
# Settings come from the environment (if non-empty), or else from private/local.conf (never published):
#   WATCH_SERIAL=<adb serial of the watch>          default target
#   PROTECTED_SERIALS="<serial> ..."                devices never to touch (e.g. your own phone)

WL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WL_SSHDIR="$WL_DIR/private/ssh"
WL_ALIAS="ticwatch-rubyfish"      # host key alias: the key is pinned whatever the address
WL_CONF="$WL_DIR/private/local.conf"
wl_conf() { [ -f "$WL_CONF" ] && sed -n "s/^$1=//p" "$WL_CONF" | tail -n 1 | tr -d "\"'" ; true; }
: "${WATCH_SERIAL:=$(wl_conf WATCH_SERIAL)}"
: "${PROTECTED_SERIALS:=$(wl_conf PROTECTED_SERIALS)}"

wl_protected() {  # is $1 one of PROTECTED_SERIALS?
    local s
    for s in $PROTECTED_SERIALS; do [ "$1" = "$s" ] && return 0; done
    return 1
}

wl_target() {
    WL_T="${1:-$WATCH_SERIAL}"
    [ -n "$WL_T" ] || { echo "no watch given (and no WATCH_SERIAL in private/local.conf)" >&2; return 1; }
    ! wl_protected "$WL_T" || { echo "refusing: $WL_T is in PROTECTED_SERIALS" >&2; return 1; }
    if [ "$WL_T" = wifi ]; then
        WL_T="$(cat "$WL_SSHDIR/address" 2>/dev/null)" || { echo "no saved address: run wifi-debug.sh find" >&2; return 1; }
    fi
    case "$WL_T" in
        ssh:*) WL_MODE=ssh; WL_T="${WL_T#ssh:}" ;;
        *.*|*:*) WL_MODE=ssh ;;
        *) WL_MODE=adb ;;
    esac
    WL_HOST="$WL_T"; WL_PORT=22
    if [ "$WL_MODE" = ssh ] && [[ "$WL_T" == *:* ]]; then
        WL_HOST="${WL_T%:*}"; WL_PORT="${WL_T##*:}"
    fi
    if [ "$WL_MODE" = ssh ] && [ ! -f "$WL_SSHDIR/id_ed25519" ]; then
        echo "no ssh key yet: run wifi-debug.sh setup with the watch on USB" >&2; return 1
    fi
}

wl_ssh() {
    ssh -i "$WL_SSHDIR/id_ed25519" -o IdentitiesOnly=yes -o BatchMode=yes -p "$WL_PORT" \
        -o HostKeyAlias="$WL_ALIAS" -o UserKnownHostsFile="$WL_SSHDIR/known_hosts" -o StrictHostKeyChecking=yes \
        -o ConnectTimeout=8 -o ServerAliveInterval=5 -o ServerAliveCountMax=3 -o LogLevel=ERROR \
        "${WL_USER:-root}@$WL_HOST" "$@"
}

wl_sh() {
    if [ "$WL_MODE" = ssh ]; then wl_ssh "$*"; else adb -s "$WL_T" shell "$*"; fi
}

wl_push() {
    if [ "$WL_MODE" = ssh ]; then wl_ssh "cat > '$2'" < "$1"; else adb -s "$WL_T" push "$1" "$2" >/dev/null; fi
}

wl_pull() {
    if [ "$WL_MODE" = ssh ]; then wl_ssh "cat '$1'" > "$2"; else adb -s "$WL_T" pull "$1" "$2" >/dev/null; fi
}

wl_ok() {
    if [ "$WL_MODE" = ssh ]; then wl_ssh true 2>/dev/null; else [ "$(adb -s "$WL_T" get-state 2>/dev/null)" = device ]; fi
}
