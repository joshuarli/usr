#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo=$(CDPATH='' cd -- "$here/../../../.." && pwd)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf '%s\n' 'FX experiment: unsupported XSH host' >&2; exit 2 ;;
esac
entry=$1
shift
exec sh "$repo/bootstrap/xsh-run" "$triple" "$repo/bootstrap/xsh-runtime.lock" "$here/$entry" -- "$repo" "$@"
