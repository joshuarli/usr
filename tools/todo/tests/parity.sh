#!/bin/sh
set -eu
entry=$(realpath "$0")
here=${entry%/*}
root=$(CDPATH='' cd -- "$here/../../.." && pwd)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'todo parity: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
TMPDIR=$(CDPATH='' cd -- "${TMPDIR:-$root/.work/tmp}" && pwd -P)
XSH_PREPARED_CACHE=$TMPDIR/todo-prepared
SYNC_XSH_CACHE=${SYNC_XSH_CACHE:-$TMPDIR/todo-runtime}
export TMPDIR XSH_PREPARED_CACHE SYNC_XSH_CACHE
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/parity.xsh" "$root" "$root/dotfiles/base/.local/bin/todo"
