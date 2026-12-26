#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$here/../../../../../..
bootstrap=$root/bootstrap
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'repo-files: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
exec sh "$bootstrap/xsh-run" "$triple" "$bootstrap/xsh-runtime.lock" "$here/repo-files.xsh" "$@"
