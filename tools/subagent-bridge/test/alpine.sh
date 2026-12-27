#!/bin/sh
# Runs the bridge's suites on Alpine without a JavaScript runtime. Start it in a fresh container with the checkout mounted read-only:
#   docker run --rm --init -v "$PWD:/checkout:ro" IMAGE sh /checkout/tools/subagent-bridge/test/alpine.sh
set -eu
user=$(id -u)
if [ "$user" = 0 ]; then
    apk add --no-cache bash ca-certificates curl git ripgrep >/dev/null
    adduser -D worker
    exec su worker -c "sh $0"
fi
for name in node nodejs bun bunx npm npx deno tsx tsrs; do
    if command -v "$name" >/dev/null 2>&1; then
        printf 'alpine: %s is installed\n' "$name" >&2
        exit 1
    fi
done
cp -r /checkout "$HOME/usr"
cd "$HOME/usr"
mkdir -p .work/tmp
TMPDIR=$PWD/.work/tmp
export TMPDIR
release=$(cat /etc/alpine-release)
machine=$(uname -m)
printf 'alpine: %s, %s\n' "$release" "$machine"
failed=
for name in bridge-native bridge-worker bridge-routes bridge-effects bridge-sessions bridge-cli bridge-mcp bridge-stores bridge-scope-check codex-worker fx-worker fx-supervisors pi-worker pi-host; do
    if ! sh dotfiles/xsh-test.sh "$name"; then failed="$failed $name"; fi
done
case "$machine" in
    x86_64) target=linux-x64 ;;
    aarch64) target=linux-arm64 ;;
    *) printf 'alpine: no FX release for %s\n' "$machine" >&2; exit 1 ;;
esac
FX_BINARY=$TMPDIR/fx-spike/$target/installed-home/.local/bin/fx
export FX_BINARY
if ! sh tools/subagent-bridge/experiment/fx/run-xsh.sh setup.xsh "$target" || ! sh dotfiles/xsh-test.sh bridge-fx; then failed="$failed bridge-fx"; fi
[ -z "$failed" ] || { printf 'alpine: failed:%s\n' "$failed" >&2; exit 1; }
