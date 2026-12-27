#!/bin/sh
set -eu
script_dir=$(dirname "$0")
root=$(CDPATH='' cd "$script_dir/../.." && pwd -P)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'policy: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
cd "$root"
export XSH_MODULE_PATH="$root/tools/sync"
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/policy/policy.xsh" -- "$@"
