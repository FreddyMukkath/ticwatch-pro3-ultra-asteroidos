#!/usr/bin/env bash
# The display plugin patches still apply, in order, to the upstream version build.sh uses.
# Downloads the plugin's source (UPSTREAM=<git url or folder> to use another copy).
set -euo pipefail
D="$(cd "$(dirname "$0")/../display" && pwd)"
rev="$(grep -oE '\b[0-9a-f]{40}\b' "$D/build.sh" | head -n 1)"
W="$(mktemp -d)"; trap 'rm -rf "${W:?}"' EXIT
git clone -q "${UPSTREAM:-https://github.com/mer-hybris/qt5-qpa-hwcomposer-plugin}" "$W/src"
git -C "$W/src" checkout -q --detach "$rev"
n=0
for p in "$D"/patches/*.patch; do git -C "$W/src" apply "$p"; n=$((n + 1)); done
grep -q QPA_HWC2_DOZE_UPDATE_MODE "$W/src/hwcomposer/hwcomposer_backend_v20.cpp"
echo "patches: $n apply to ${rev:0:7}"
