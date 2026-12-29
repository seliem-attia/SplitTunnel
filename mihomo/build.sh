#!/bin/bash
# Builds the mihomo core used by SplitTunnel: upstream mihomo at the tag in
# mihomo/VERSION (which must be the commit in mihomo/COMMIT) plus the patches in mihomo/patches. Output: build/mihomo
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
# A tag can be moved; the reviewed commit cannot.
COMMIT="$(tr -d '[:space:]' < "$HERE/COMMIT")"
[ "$(git -C "$SRC" rev-parse "$VERSION^{commit}")" = "$COMMIT" ] || { echo "mihomo $VERSION is not commit $COMMIT, stopping."; exit 1; }
git -C "$SRC" reset --quiet --hard "$COMMIT"
git -C "$SRC" clean -qfd
for p in "$HERE"/patches/*.patch; do
  git -C "$SRC" apply --whitespace=nowarn "$p"
  echo "applied $(basename "$p")"
done
cd "$SRC"
go test ./tunnel -run UDPSession
CGO_ENABLED=1 GOOS=darwin go build -trimpath -tags with_gvisor \
  -ldflags "-s -w -buildid= -X github.com/metacubex/mihomo/constant.Version=${VERSION}-splittunnel" \
  -o "$OUT" .
"$OUT" -v
cat "$HERE/COMMIT" "$HERE/build.sh" "$HERE"/patches/*.patch | shasum -a 256 > "$ROOT/build/mihomo.stamp"
