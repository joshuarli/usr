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
    *) printf 'xfx-adoption-witness-mcp test: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
xd=${XD_SRC:-${HOME:-}/repos/laputa-systems/xd}
if [ ! -f "$xd/xd.xsh" ] || [ ! -f "$xd/xd/runtime.xsh" ]; then
    printf 'skip xfx-adoption-witness-mcp: the XD checkout is required (looked at %s; set XD_SRC)\n' "$xd" >&2
    exit 0
fi
XD_SRC=$(CDPATH='' cd -- "$xd" && pwd -P)
export XD_SRC
if [ -z "${XFX_EXEC:-}" ]; then
    if [ -n "${XFX_REAL_ARTIFACT:-}" ] && [ -f "$XFX_REAL_ARTIFACT" ]; then
        :
    elif command -v xfx >/dev/null 2>&1; then
        :
    else
        printf 'skip xfx-adoption-witness-mcp: no XFX executable (set XFX_EXEC, XFX_REAL_ARTIFACT, or put xfx on PATH)\n' >&2
        exit 0
    fi
fi
mkdir -p "$root/.work/tmp"
TMPDIR=$(CDPATH='' cd -- "$root/.work/tmp" && pwd -P)
export TMPDIR
if [ -n "${XFX_XD_RUNTIME_CACHE:-}" ]; then
    cache=$XFX_XD_RUNTIME_CACHE
elif [ -n "${SYNC_XSH_CACHE:-}" ]; then
    cache=$SYNC_XSH_CACHE
else
    cache=${XDG_CACHE_HOME:-${HOME:?}/.cache}/usr-xsh
fi
SYNC_XSH_CACHE=$cache
XSH_MODULE_PATH=$root/dotfiles:$root/tools/session
XSH_PREPARED_CACHE=${XSH_PREPARED_CACHE:-$TMPDIR/xfx-adoption-witness-mcp-prepared}
export SYNC_XSH_CACHE XSH_MODULE_PATH XSH_PREPARED_CACHE
cd "$root"
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/test.xsh" -- "$root"
