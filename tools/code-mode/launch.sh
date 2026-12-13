#!/bin/sh
set -eu
[ "$#" -ge 1 ] || { printf 'code-mode: usage: launch.sh TOOL [ARGS...]\n' >&2; exit 2; }
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../.." && pwd -P)
tool=$1
shift
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'code-mode: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
XSH_MODULE_PATH=$root/tools/sync:$here/src
export XSH_MODULE_PATH
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/src/${tool}_cli.xsh" "$root" "$@"
