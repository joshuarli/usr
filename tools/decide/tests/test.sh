#!/bin/sh
set -eu
entry=$(realpath "$0")
here=${entry%/*}
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'decide test: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
mkdir -p "${TMPDIR:-$root/.work/tmp}"
TMPDIR=$(CDPATH='' cd -- "${TMPDIR:-$root/.work/tmp}" && pwd -P)
scratch=$(mktemp -d "$TMPDIR/decide-test.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM
XSH_PREPARED_CACHE=${XSH_PREPARED_CACHE:-$TMPDIR/decide-prepared}
SYNC_XSH_CACHE=${SYNC_XSH_CACHE:-$TMPDIR/decide-runtime}
XSH_MODULE_PATH=$root/tools/sync:$root/tools/decide/src
export TMPDIR XSH_PREPARED_CACHE SYNC_XSH_CACHE XSH_MODULE_PATH
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/test.xsh" "$root" "$scratch"
