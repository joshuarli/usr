#!/bin/sh
set -eu
[ "$#" -ge 1 ] || { printf 'usage: test.sh GROUP [CASE...]\n' >&2; exit 2; }
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
group=$1
shift
case "$group" in
    inventory|qualify) ;;
    *) printf 'xfx-adoption test: unknown group: %s\n' "$group" >&2; exit 2 ;;
esac
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'xfx-adoption test: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
mkdir -p "${TMPDIR:-$root/.work/tmp}"
TMPDIR=$(CDPATH='' cd -- "${TMPDIR:-$root/.work/tmp}" && pwd -P)
export TMPDIR
cd "$root"
XSH_MODULE_PATH=$root/tools/xfx-adoption
export XSH_MODULE_PATH
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/test_$group.xsh" "$root" "$@"
