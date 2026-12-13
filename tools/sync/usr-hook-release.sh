#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'usr-hook-release: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
entry=$here/usr_hook_release_cli.xsh
if [ "${1:-}" = --test ]; then
    shift
    entry=$here/test_usr_hook_release.xsh
fi
bootstrap=$root/bootstrap
exec sh "$bootstrap/xsh-library-run" "$triple" "$bootstrap/xsh-runtime.lock" "$bootstrap/xsh-library.lock" "$entry" -- "$root" "$@"
