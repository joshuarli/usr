#!/bin/sh
set -eu
entry=$(realpath "$0")
here=${entry%/*}
root=$(CDPATH='' cd -- "$here/../.." && pwd -P)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'fx-d6 test: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
# run.sh refuses a namespace outside this directory, so a TMPDIR from the caller cannot be used.
mkdir -p "$root/.work/tmp"
TMPDIR=$(CDPATH='' cd -- "$root/.work/tmp" && pwd -P)
export TMPDIR
if [ -n "${XFX_D6_RUNTIME_CACHE:-}" ]; then
    cache=$XFX_D6_RUNTIME_CACHE
elif [ -n "${SYNC_XSH_CACHE:-}" ]; then
    cache=$SYNC_XSH_CACHE
else
    cache=${XDG_CACHE_HOME:-${HOME:?}/.cache}/usr-xsh
fi
XFX_D6_RUNTIME_CACHE=$cache
SYNC_XSH_CACHE=$cache
XSH_MODULE_PATH=$root/dotfiles:$root/tools/xfx-adoption-d6
XSH_PREPARED_CACHE=${XSH_PREPARED_CACHE:-$TMPDIR/xfx-d6-prepared}
export XFX_D6_RUNTIME_CACHE SYNC_XSH_CACHE XSH_MODULE_PATH XSH_PREPARED_CACHE
cd "$root"
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/test.xsh" -- "$root"
