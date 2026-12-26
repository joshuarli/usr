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
    *) printf 'fx-d6: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
scenario=end-turn
namespace=''
while [ "$#" -gt 0 ]; do
    case "$1" in
        --scenario)
            [ "$#" -ge 2 ] || { printf 'fx-d6: --scenario needs a value\n' >&2; exit 2; }
            scenario=$2
            shift 2
            ;;
        -h|--help)
            printf 'usage: %s [--scenario end-turn|cancel] [NAMESPACE]\n' "$0" >&2
            exit 0
            ;;
        *)
            [ -z "$namespace" ] || { printf 'fx-d6: unexpected argument: %s\n' "$1" >&2; exit 2; }
            namespace=$1
            shift
            ;;
    esac
done
mkdir -p "$root/.work/tmp"
TMPDIR=$(CDPATH='' cd -- "$root/.work/tmp" && pwd -P)
export TMPDIR
if [ -z "$namespace" ]; then
    namespace=$(mktemp -d "$TMPDIR/xfx-adoption-d6.XXXXXX")
fi
case "$namespace" in
    "$TMPDIR"/*) ;;
    *) printf 'fx-d6: namespace must be under %s/\n' "$TMPDIR" >&2; exit 2 ;;
esac
if [ ! -e "$namespace" ]; then
    mkdir -p "$namespace"
    chmod 700 "$namespace"
fi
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
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/fixture.xsh" -- "$root" "$namespace" "$scenario"
