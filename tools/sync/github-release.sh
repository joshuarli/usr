#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'github-release: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
bootstrap=$root/bootstrap
exec sh "$bootstrap/xsh-run" "$triple" "$bootstrap/xsh-runtime.lock" "$here/github_release.xsh" "$@"
