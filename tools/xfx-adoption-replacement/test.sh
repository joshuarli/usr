#!/bin/sh
set -eu
entry=$(realpath "$0")
here=${entry%/*}
root=$(CDPATH='' cd -- "$here/../.." && pwd -P)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin; asset=xfx-darwin-arm64.tar.xz ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl; asset=xfx-linux-x64.tar.xz ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl; asset=xfx-linux-arm64.tar.xz ;;
    *) printf 'xfx-adoption-replacement test: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
xfx=${XFX_SRC:-${HOME:-}/repos/xfx}
xd=${XD_SRC:-${HOME:-}/repos/laputa-systems/xd}
if [ ! -f "$xfx/integrations/xd/src/xd_driver.xsh" ] || [ ! -f "$xd/xd/runtime.xsh" ]; then
    printf 'skip xfx-adoption-replacement: the XFX and XD checkouts are required (looked at %s and %s; set XFX_SRC and XD_SRC)\n' "$xfx" "$xd" >&2
    exit 0
fi
artifact=${XFX_REAL_ARTIFACT:-$xfx/out/$asset}
if [ ! -f "$artifact" ]; then
    printf 'skip xfx-adoption-replacement: the pinned XFX archive is required (looked at %s; set XFX_REAL_ARTIFACT)\n' "$artifact" >&2
    exit 0
fi
xfx=$(CDPATH='' cd -- "$xfx" && pwd -P)
xd=$(CDPATH='' cd -- "$xd" && pwd -P)
artifact=$(CDPATH='' cd -- "$(dirname -- "$artifact")" && pwd -P)/$(basename -- "$artifact")
XFX_SRC=$xfx
XD_SRC=$xd
XFX_REAL_ARTIFACT=$artifact
if [ -z "${XFX_MODULES:-}" ]; then
    for candidate in "$xfx/modules" "$xfx"/.work/tmp/x3-modules-cache/buildlib-xsh/buildlib-* "$HOME"/.local/share/buildlib/cache/xfx/*/modules; do
        if [ -f "$candidate/mcp.xsh" ]; then
            XFX_MODULES=$candidate
            break
        fi
    done
fi
if [ -n "${XFX_MODULES:-}" ]; then
    XFX_MODULES_ABS=$(CDPATH='' cd -- "$XFX_MODULES" && pwd -P)
    XFX_MODULES=$XFX_MODULES_ABS
    export XFX_MODULES
fi
export XFX_SRC XD_SRC XFX_REAL_ARTIFACT
mkdir -p "${TMPDIR:-$root/.work/tmp}"
TMPDIR=$(CDPATH='' cd -- "${TMPDIR:-$root/.work/tmp}" && pwd -P)
export TMPDIR
if [ -n "${XFX_XD_RUNTIME_CACHE:-}" ]; then
    cache=$XFX_XD_RUNTIME_CACHE
elif [ -n "${SYNC_XSH_CACHE:-}" ]; then
    cache=$SYNC_XSH_CACHE
else
    cache=${XDG_CACHE_HOME:-${HOME:?}/.cache}/usr-xsh
fi
XFX_XD_RUNTIME_CACHE=$cache
SYNC_XSH_CACHE=$cache
XSH_MODULE_PATH=$root/dotfiles:$root/tools/xfx-adoption-replacement
XSH_PREPARED_CACHE=${XSH_PREPARED_CACHE:-$TMPDIR/xfx-replacement-prepared}
export XFX_XD_RUNTIME_CACHE SYNC_XSH_CACHE XSH_MODULE_PATH XSH_PREPARED_CACHE
cd "$root"
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/test.xsh" -- "$root"
