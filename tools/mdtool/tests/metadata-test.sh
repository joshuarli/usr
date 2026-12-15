#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'mdtool metadata test: unsupported XSH host\n' >&2; exit 2 ;;
esac
export XSH_MODULE_PATH="$root/tools/mdtool"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/metadata-test.xsh"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/anchors-test.xsh"
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/rst-test.xsh"
