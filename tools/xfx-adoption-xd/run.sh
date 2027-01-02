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
    *) printf 'fx-xd: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
xfx=${XFX_SRC:-${HOME:-}/repos/xfx}
xd=${XD_SRC:-${HOME:-}/repos/laputa-systems/xd}
if [ ! -f "$xfx/integrations/xd/src/xd_driver.xsh" ] || [ ! -f "$xd/xd/runtime.xsh" ]; then
    printf 'fx-xd: the XFX and XD checkouts are required (set XFX_SRC and XD_SRC)\n' >&2
    exit 2
fi
XFX_SRC=$(CDPATH='' cd -- "$xfx" && pwd -P)
XD_SRC=$(CDPATH='' cd -- "$xd" && pwd -P)
if [ -z "${XFX_MODULES:-}" ]; then
    for candidate in "$XFX_SRC/modules" "$XFX_SRC"/.work/tmp/x3-modules-cache/buildlib-xsh/buildlib-* "$HOME"/.local/share/buildlib/cache/xfx/*/modules; do
        if [ -f "$candidate/mcp.xsh" ]; then
            XFX_MODULES=$candidate
            break
        fi
    done
fi
if [ -n "${XFX_MODULES:-}" ]; then
    XFX_MODULES=$(CDPATH='' cd -- "$XFX_MODULES" && pwd -P)
    export XFX_MODULES
fi
export XFX_SRC XD_SRC
namespace=''
mode=''
while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help)
            printf 'usage: %s [NAMESPACE] [MODE]\n' "$0" >&2
            exit 0
            ;;
        *)
            if [ -z "$namespace" ]; then
                namespace=$1
            elif [ -z "$mode" ]; then
                mode=$1
            else
                printf 'fx-xd: unexpected argument: %s\n' "$1" >&2
                exit 2
            fi
            shift
            ;;
    esac
done
mkdir -p "$root/.work/tmp"
TMPDIR=$(CDPATH='' cd -- "$root/.work/tmp" && pwd -P)
export TMPDIR
if [ -z "$namespace" ]; then
    namespace=$(mktemp -d "$TMPDIR/xfx-adoption-xd.XXXXXX")
fi
case "$namespace" in
    "$TMPDIR"/*) ;;
    *) printf 'fx-xd: namespace must be under %s/\n' "$TMPDIR" >&2; exit 2 ;;
esac
if [ ! -e "$namespace" ]; then
    mkdir -p "$namespace"
    chmod 700 "$namespace"
fi
if [ -n "${XFX_XD_RUNTIME_CACHE:-}" ]; then
    cache=$XFX_XD_RUNTIME_CACHE
elif [ -n "${SYNC_XSH_CACHE:-}" ]; then
    cache=$SYNC_XSH_CACHE
else
    cache=${XDG_CACHE_HOME:-${HOME:?}/.cache}/usr-xsh
fi
XFX_XD_RUNTIME_CACHE=$cache
SYNC_XSH_CACHE=$cache
XSH_MODULE_PATH=$root/dotfiles:$root/tools/xfx-adoption-xd
XSH_PREPARED_CACHE=${XSH_PREPARED_CACHE:-$TMPDIR/xfx-xd-prepared}
export XFX_XD_RUNTIME_CACHE SYNC_XSH_CACHE XSH_MODULE_PATH XSH_PREPARED_CACHE
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/fixture.xsh" -- "$root" "$namespace" "$mode"
