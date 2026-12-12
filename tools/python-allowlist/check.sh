#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
if [ "$#" -gt 0 ]; then
    root=$1
else
    root=$(cd "$here/../.." && pwd)
fi
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'python-allowlist: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
bootstrap=$here/../../bootstrap
exec sh "$bootstrap/xsh-run" "$triple" "$bootstrap/xsh-runtime.lock" "$here/check.xsh" "$root"
