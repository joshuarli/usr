#!/bin/sh
set -eu
parent=$(dirname -- "$0")
root=$(CDPATH='' cd -- "$parent/.." && pwd -P)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'campaign-closeout test: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
cd "$root"
bootstrap=$root/bootstrap
exec sh "$bootstrap/xsh-run" "$triple" "$bootstrap/xsh-runtime.lock" \
    "$root/dotfiles/codex-campaign-closeout-test.xsh" "$@"
