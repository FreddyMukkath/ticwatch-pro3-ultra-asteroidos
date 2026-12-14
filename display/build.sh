#!/bin/sh
# Build AsteroidOS's hwcomposer display plugin (qt6-qpa-hwcomposer-plugin) for the TicWatch Pro 3 Ultra.
#   ./build.sh stock    -> build-stock/libhwcomposer.stripped.so: the plugin as AsteroidOS ships it (a control)
#   ./build.sh doze     -> build-doze/libhwcomposer.stripped.so:  plus this repo's always-on changes
# Sources (put into src/qpa-hwcomposer on the first run):
#   mer-hybris/qt5-qpa-hwcomposer-plugin at 998956a (meta-asteroid's SRCREV)
#   + meta-asteroid's 5 patches (patches/0001-0007, meta-asteroid c50709eef5)  = branch asteroid
#   + this repo's patches/0008-0011                                            = branch doze
#   UPSTREAM=<git url or folder> clones from somewhere else.
# Needs:
#   the AsteroidOS SDK (SDK=<folder>, default ~/asteroidos-sdk)
#   android-headers/include/  Android 9 headers: extract include/ from AsteroidOS's hybris-p-msm8909w.tar.gz
#                             (see README.md for the link and its SHA-256)
#   watch-libs/               the watch's own libhybris libraries, because the SDK's libhwc2.so is an
#                             empty stub: ./build.sh pull-libs copies them from the watch (WATCH= as in
#                             ../watchlink.sh)
# Compiler flags follow Yocto's defaults, so the stock build matches the watch's plugin.
set -eu
P=$(cd "$(dirname "$0")" && pwd)
SRC="$P/src/qpa-hwcomposer"
LIBS="libhardware.so.2.0.0 libhwc2.so.1.0.0 libhybris-common.so.1.0.0 libhybris-hwcomposerwindow.so.1.0.0 libsync.so.2.0.0"

case "${1:-}" in
pull-libs)
    . "$P/../watchlink.sh"
    wl_target "${WATCH:-}"
    mkdir -p "$P/watch-libs"
    for f in $LIBS; do wl_pull "/usr/lib/$f" "$P/watch-libs/$f"; done
    ls -l "$P/watch-libs"
    exit 0 ;;
stock) BR=asteroid ;;
doze)  BR=doze ;;
*) sed -n 2,17p "$0"; exit 2 ;;
esac

[ -d "$P/android-headers/include/hardware" ] || { echo "missing android-headers/include (see README.md)" >&2; exit 1; }
for f in $LIBS; do
    [ -f "$P/watch-libs/$f" ] || { echo "missing watch-libs/$f: run ./build.sh pull-libs" >&2; exit 1; }
    ln -sf "$f" "$P/watch-libs/${f%%.so.*}.so"
done

if [ ! -d "$SRC/.git" ]; then
    git clone -q "${UPSTREAM:-https://github.com/mer-hybris/qt5-qpa-hwcomposer-plugin}" "$SRC"
    G() { git -C "$SRC" -c user.name=build -c user.email=build@localhost "$@"; }
    G checkout -q -B asteroid 998956aebe21ac7ba6e7315d1c12e6e11c93d742
    for p in "$P"/patches/000[1-7]-*.patch; do G apply "$p"; done
    G commit -q -a -m "meta-asteroid patches 0001 0003 0005 0006 0007"
    G checkout -q -B doze
    for p in "$P"/patches/0008-*.patch "$P"/patches/0009-*.patch "$P"/patches/001[01]-*.patch; do G am -q "$p"; done
    G checkout -q asteroid
fi

SDK=${SDK:-$HOME/asteroidos-sdk}
. "$SDK"/environment-setup-armv7vehf-neon-oe-linux-gnueabi >/dev/null
# pkg-config puts the SDK sysroot in front of -I paths, so climb back out of it
mkdir -p "$P/pkgconfig"
up=$(printf %s "$SDKTARGETSYSROOT" | tr -cd / | wc -c)
climb=$(printf '../%.0s' $(seq "$up"))
cat > "$P/pkgconfig/android-headers.pc" <<EOF
Name: android-headers
Description: Android 9 headers from hybris-p-msm8909w.tar.gz
Version: 9.0.0
Cflags: -I/${climb%/}$P/android-headers/include
EOF
export PKG_CONFIG_PATH="$P/pkgconfig:$PKG_CONFIG_PATH"
SEC="-fstack-protector-strong -D_FORTIFY_SOURCE=2 -Wformat -Wformat-security -Werror=format-security"
export OE_QMAKE_CFLAGS="-O2 -pipe -g -feliminate-unused-debug-types $SEC"
export OE_QMAKE_CXXFLAGS="$OE_QMAKE_CFLAGS -fvisibility-inlines-hidden"
export OE_QMAKE_LDFLAGS="-Wl,-O1 -Wl,--hash-style=gnu -Wl,--as-needed -fstack-protector-strong -Wl,-z,relro,-z,now"

git -C "$SRC" checkout -q "$BR"
B="$P/build-$1"; rm -rf "$B"; mkdir -p "$B"; cd "$B"
qmake6 "$SRC/hwcomposer/hwcomposer.pro" "QMAKE_LFLAGS+=-L$P/watch-libs" > qmake.log 2>&1
grep -q "Checking for hwcomposer2... yes" qmake.log || { echo "hwcomposer2 test failed, see $B/config.log" >&2; exit 1; }
make -j4 > make.log 2>&1 || { grep -E "error" make.log | head -n 20 >&2; exit 1; }
$STRIP -o libhwcomposer.stripped.so libhwcomposer.so
git -C "$SRC" checkout -q asteroid
ls -l "$B/libhwcomposer.stripped.so"
