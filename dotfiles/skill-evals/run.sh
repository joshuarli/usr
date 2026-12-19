#!/bin/sh
set -eu
self=$0
while [ -L "$self" ]; do
    link=$(readlink "$self")
    case "$link" in
        /*) self=$link ;;
        *) parent=$(dirname -- "$self"); self=$parent/$link ;;
    esac
done
parent=$(dirname -- "$self")
root=$(CDPATH='' cd -- "$parent/../.." && pwd -P)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'skill-evals run: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
cd "$root"
XSH_MODULE_PATH=$root/dotfiles
export XSH_MODULE_PATH
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" \
    "$root/dotfiles/skill-evals/run.xsh" "$@"
