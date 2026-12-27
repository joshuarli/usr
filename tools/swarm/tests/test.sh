#!/bin/sh
# Usage: sh tools/swarm/tests/test.sh            offline, with stand-ins for boxes and an agent without a model
#        sh tools/swarm/tests/test.sh attacks HOST   planted attacks and a swarm, in container environments on HOST ('' is this machine)
set -eu
entry=$(realpath "$0")
here=${entry%/*}
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'swarm test: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
mkdir -p "${TMPDIR:-$root/.work/tmp}"
TMPDIR=$(CDPATH='' cd -- "${TMPDIR:-$root/.work/tmp}" && pwd -P)
XSH_MODULE_PATH=$root/tools/swarm/src
export TMPDIR XSH_MODULE_PATH
if [ "$#" -eq 0 ]; then
    sh "$entry" untrusted
    set -- offline
fi
name=$1
shift
case $name in
    offline|untrusted|attacks) set -- "$root" "$@" ;;
    agent|model) ;;
    *) printf 'swarm test: unknown test %s\n' "$name" >&2; exit 2 ;;
esac
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/$name.xsh" -- "$@"
