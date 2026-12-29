#!/bin/sh
set -eu
[ "$#" -ge 1 ] || { printf 'usage: xsh-test.sh NAME [CASE...]\n' >&2; exit 2; }
parent=$(dirname -- "$0")
root=$(CDPATH='' cd -- "$parent/.." && pwd -P)
name=$1
shift
case "$name" in
    ''|*[!a-z0-9-]*) printf 'xsh-test: invalid test name: %s\n' "$name" >&2; exit 2 ;;
esac
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'xsh-test: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
cd "$root"
bootstrap=$root/bootstrap
if [ "$name" = su-exec ]; then
    exec sh "$bootstrap/xsh-library-run" "$triple" "$bootstrap/xsh-runtime.lock" \
        "$bootstrap/xsh-library.lock" "$root/dotfiles/$name-test.xsh" "$@"
fi
exec sh "$bootstrap/xsh-run" "$triple" "$bootstrap/xsh-runtime.lock" \
    "$root/dotfiles/$name-test.xsh" "$@"
