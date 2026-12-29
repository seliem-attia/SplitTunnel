#!/bin/bash
# Builds the mihomo core used by SplitTunnel: upstream mihomo at the tag in
# mihomo/VERSION plus the patches in mihomo/patches. Output: build/mihomo
#   bash mihomo/build.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(dirname "$HERE")"
VERSION="$(tr -d '[:space:]' < "$HERE/VERSION")"
SRC="$ROOT/build/mihomo-src"
OUT="$ROOT/build/mihomo"

command -v go >/dev/null || { echo "Go is required (brew install go)"; exit 1; }
mkdir -p "$ROOT/build"
if [ ! -d "$SRC/.git" ] || [ "$(git -C "$SRC" describe --tags --abbrev=0 2>/dev/null)" != "$VERSION" ]; then
  rm -rf "$SRC"
  git -c advice.detachedHead=false clone --quiet --depth 1 --branch "$VERSION" \
    https://github.com/MetaCubeX/mihomo.git "$SRC"
fi
git -C "$SRC" reset --quiet --hard "$VERSION"
git -C "$SRC" clean -qfd
for p in "$HERE"/patches/*.patch; do
  git -C "$SRC" apply --whitespace=nowarn "$p"
  echo "applied $(basename "$p")"
done
cd "$SRC"
CGO_ENABLED=1 GOOS=darwin go build -trimpath -tags with_gvisor \
  -ldflags "-s -w -buildid= -X github.com/metacubex/mihomo/constant.Version=${VERSION}-splittunnel" \
  -o "$OUT" .
"$OUT" -v
