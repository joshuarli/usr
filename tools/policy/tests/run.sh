#!/bin/sh
set -eu
entry=$(realpath "$0")
here=${entry%/*}
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
[ "$#" -ge 1 ] || { printf 'usage: run.sh NAME [CASE...]\n' >&2; exit 2; }
name=$1
shift
case "$name" in
    generate|toggle|pins|render) ;;
    *) printf 'policy tests: unknown test: %s\n' "$name" >&2; exit 2 ;;
esac
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'policy tests: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
mkdir -p "${TMPDIR:-$root/.work/tmp}"
TMPDIR=$(CDPATH='' cd -- "${TMPDIR:-$root/.work/tmp}" && pwd -P)
export TMPDIR
cd "$root"
XSH_MODULE_PATH=$root/dotfiles:$root/tools/policy:$root/tools/sync
export XSH_MODULE_PATH
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/$name.xsh" -- "$@"
