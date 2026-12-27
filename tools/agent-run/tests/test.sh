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
    *) printf 'agent-run test: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
mkdir -p "${TMPDIR:-$root/.work/tmp}"
TMPDIR=$(CDPATH='' cd -- "${TMPDIR:-$root/.work/tmp}" && pwd -P)
XSH_PREPARED_CACHE=$TMPDIR/agent-run-prepared
SYNC_XSH_CACHE=${SYNC_XSH_CACHE:-$TMPDIR/agent-run-runtime}
export TMPDIR XSH_PREPARED_CACHE SYNC_XSH_CACHE
status=0
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/test.xsh" "$root" "$root/dotfiles/base/.local/bin/agent-run" || status=$?
sh "$here/xfx_workflow.sh" || status=$?
exit "$status"
