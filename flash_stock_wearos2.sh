#!/usr/bin/env bash
# Restore stock Wear OS 2 (PMRB.220703.001) on a TicWatch Pro 3 Ultra GPS (rubyfish).
# A vetted replacement for Kali's flash_all.sh: see BOOTLOADER-RESEARCH.md, section 4.
#
#   flash_stock_wearos2.sh <serial> <extracted-dir> [--from <partition>] [--dry-run]
#
# <extracted-dir> holds images/ and SHA256SUMS-images.txt (written at extraction).
#
# What it does differently from flash_all.sh:
#   - every command uses -s <serial>; refuses PROTECTED_SERIALS; checks product=rubyfish and unlocked=yes
#   - verifies the image checksums before writing anything
#   - stops at the first error and prints how to resume (--from <partition>)
#   - also flashes tz/tzbak (as the reported successful downgrades did)
#   - writes every ...bak partition from its MAIN image (the zip's abootbak etc. are a 2020 build)
#   - flashes apdp under its right name (flash_all.sh has 'adpdp')
#   - NEVER flashes devinfo (unlock flag), sec (fuse settings), mdtp*, userdata, persist, modemst*, fsg
#   - large partitions first (they double as a link test), the boot chain last, backups before primaries
#   - never reboots: rebooting is a separate, deliberate step
#
# Note: fastboot sends each image (or sparse chunk) into the watch's RAM first and writes it
# afterwards, so a USB drop mostly means "this partition was not written yet". Do NOT reboot
# until every line has succeeded; reconnect and resume with --from instead.

set -euo pipefail

# Serials never to touch (your own phones): $PROTECTED_SERIALS or private/local.conf (never published)
CONF="$(cd "$(dirname "$0")" && pwd)/private/local.conf"
: "${PROTECTED_SERIALS:=$( [ -f "$CONF" ] && sed -n 's/^PROTECTED_SERIALS=//p' "$CONF" | tail -n 1 | tr -d "\"'" )}"

SERIAL="${1:-}"; DIR="${2:-}"; shift 2 || true
FROM=""; DRY=0
while [ $# -gt 0 ]; do
    case "$1" in
        --from) FROM="$2"; shift 2 ;;
        --dry-run) DRY=1; shift ;;
        *) echo "unknown option $1"; exit 2 ;;
    esac
done
[ -n "$SERIAL" ] && [ -d "$DIR/images" ] || { sed -n '5,7p' "$0"; exit 2; }
for p in $PROTECTED_SERIALS; do [ "$SERIAL" != "$p" ] || { echo "refusing: $SERIAL is in PROTECTED_SERIALS"; exit 1; }; done

# partition:file, in flashing order
PLAN=(
  # phase 1: big / non-boot-chain (a failure here is harmless: re-flash)
  system:system.img vendor:vendor.img modem:modem.img dsp:dsp.img dspbak:dsp.img
  boot:boot.img recovery:recovery.img dtbo:dtbo.img dtbobak:dtbo.img
  vbmeta:vbmeta.img vbmetabak:vbmeta.img splash:splash.img mcfg:mcfg.img
  btlver:btlver.img fsc:fsc.img misc:misc.img keystore:keystore.img config:config.img
  limits:limits.img dip:dip.img dpo:dpo.img msadp:msadp.img apdp:apdp.img
  # phase 2: boot chain, backup copies first (each written from its MAIN image: the zip's
  # abootbak/dtbobak/vbmetabak/dspbak are an older 2020 build; user decision 2026-12-12)
  tzbak:tz.img rpmbak:rpm.img devcfgbak:devcfg.img cmnlibbak:cmnlib.img
  cmnlib64bak:cmnlib64.img keymasterbak:keymaster.img sbl1bak:sbl1.img abootbak:aboot.img
  tz:tz.img rpm:rpm.img devcfg:devcfg.img cmnlib:cmnlib.img cmnlib64:cmnlib64.img
  keymaster:keymaster.img sbl1:sbl1.img aboot:aboot.img
)

LOGDIR="$(cd "$(dirname "$0")" && pwd)/private/logs"
mkdir -p "$LOGDIR"; chmod 700 "$(dirname "$LOGDIR")"
LOG="$LOGDIR/$(date +%Y%m%d-%H%M%S)-flash-stock.log"
exec > >(tee -a "$LOG") 2>&1
echo "log: $LOG"

fb() { fastboot -s "$SERIAL" "$@"; }
getvar() { fb getvar "$1" 2>&1 | sed -n "s/^$1: *//p" | head -1; }

echo "== pre-flight"
grep -q "^$SERIAL[[:space:]]*fastboot" <<< "$(fastboot devices)" || { echo "$SERIAL is not in fastboot mode"; exit 1; }
product="$(getvar product)"; unlocked="$(getvar unlocked)"
echo "product=$product unlocked=$unlocked bootloader=$(getvar version-bootloader)"
[ "$product" = "rubyfish" ] || { echo "product is not rubyfish"; exit 1; }
[ "$unlocked" = "yes" ] || { echo "bootloader is not unlocked (unlocking is a separate step)"; exit 1; }

echo "== checksums"
( cd "$DIR" && sha256sum -c --quiet SHA256SUMS-images.txt ) || { echo "checksum mismatch"; exit 1; }
for e in "${PLAN[@]}"; do
    f="$DIR/images/${e#*:}"; [ -s "$f" ] || { echo "missing image $f"; exit 1; }
done
echo "all ${#PLAN[@]} images present and verified"

started=1
if [ -n "$FROM" ]; then
    started=0
    grep -q "^$FROM:" <<< "$(printf '%s\n' "${PLAN[@]}")" || { echo "--from $FROM is not in the plan"; exit 1; }
fi

echo "== plan"
for e in "${PLAN[@]}"; do echo "  ${e%%:*} <- images/${e#*:}"; done
[ -n "$FROM" ] && echo "  (resuming from $FROM)"
if [ $DRY -eq 1 ]; then echo "dry run: nothing written"; exit 0; fi

read -r -p "Type 'FLASH rubyfish' to write these partitions to $SERIAL: " answer
[ "$answer" = "FLASH rubyfish" ] || { echo "aborted, nothing written"; exit 1; }

for e in "${PLAN[@]}"; do
    part="${e%%:*}"; img="$DIR/images/${e#*:}"
    if [ $started -eq 0 ]; then [ "$part" = "$FROM" ] && started=1 || continue; fi
    echo "== flash $part"
    if ! fb flash "$part" "$img"; then
        echo
        echo "FAILED at $part. Do NOT reboot. Reconnect, then resume with:"
        echo "  $0 $SERIAL $DIR --from $part"
        exit 1
    fi
done

echo
echo "== all partitions written. Not rebooting."
echo "Next (separately): fastboot -s $SERIAL reboot, and accept 'format data' on the watch if asked."
