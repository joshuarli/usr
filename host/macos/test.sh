#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../.." && pwd -P)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'macos test: unsupported XSH host: %s\n' "$(uname -sm)" >&2; exit 2 ;;
esac
entry=$1
shift
mkdir -p "${TMPDIR:-$root/.work/tmp}"
TMPDIR=$(CDPATH='' cd -- "${TMPDIR:-$root/.work/tmp}" && pwd -P)
scratch=$(mktemp -d "$TMPDIR/macos-test.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM
XSH_MODULE_PATH=$here:$root/tools/sync
export TMPDIR XSH_MODULE_PATH
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/$entry" "$root" "$scratch" "$@"
