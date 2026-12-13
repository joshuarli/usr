#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "${0%/*}" && pwd)
root=$(CDPATH='' cd -- "$here/../.." && pwd)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'workflow-lint checks: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/check.xsh" -- "$root" "$@"
