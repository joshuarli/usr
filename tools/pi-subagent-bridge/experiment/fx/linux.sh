#!/bin/sh
set -eu

arch=${1-}
case $arch in
  arm64) node_target=linux-arm64-musl ;;
  amd64) node_target=linux-x64-musl ;;
  *) echo "usage: linux.sh arm64|amd64" >&2; exit 2 ;;
esac

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo=$(CDPATH='' cd -- "$here/../../../.." && pwd)
pins=$(sh "$here/run-xsh.sh" node-mirror.xsh "$node_target")
{
    IFS= read -r node_asset
    IFS= read -r node_url
    IFS= read -r node_sha
} <<EOF
$pins
EOF

set -- docker run --rm --platform "linux/$arch" \
  -e NODE_ASSET="$node_asset" -e NODE_URL="$node_url" -e NODE_SHA="$node_sha" \
  -v "$repo:/usr-repo" --tmpfs /usr-repo/.work/tmp:rw,exec -w /usr-repo/tools/pi-subagent-bridge
if [ -f "$repo/.git" ]; then
    common=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)
    set -- "$@" -v "$repo:$repo" -v "$common:$common"
fi
"$@" alpine:3.22 sh -euc '
    apk add --no-cache git python3 bash xz curl ca-certificates libgcc libstdc++ libatomic >/dev/null
    mkdir -p /opt/node && cd /opt/node
    curl -fsSL -o "$NODE_ASSET" "$NODE_URL"
    echo "$NODE_SHA  $NODE_ASSET" | sha256sum -c - >/dev/null
    tar -xJf "$NODE_ASSET"
    export PATH="/opt/node/bin:$PATH"
    git config --global --add safe.directory "*"
    git config --global user.name fixture; git config --global user.email fixture@example.com
    cd /usr-repo/tools/pi-subagent-bridge
    uname -m; node --version; ldd --version 2>&1 | head -1 || true
    node experiment/fx/spike.mjs --setup
    node experiment/fx/spike.mjs --local-acp
  '
