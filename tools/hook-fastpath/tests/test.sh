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
    *) printf 'hook-fastpath tests: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
scratch=${TMPDIR:-$root/.work/tmp}
mkdir -p "$scratch"
TMPDIR=$(CDPATH='' cd -- "$scratch" && pwd -P)
export TMPDIR
XSH_MODULE_PATH=$root/tools/hook-fastpath
export XSH_MODULE_PATH
cd "$root"
for test in test_replay.xsh test_real_disk.xsh test_shell.xsh; do
    /bin/sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/hook-fastpath/$test"
done
