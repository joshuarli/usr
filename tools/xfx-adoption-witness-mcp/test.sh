#!/bin/sh
set -eu
entry=$(realpath "$0")
here=${entry%/*}
root=$(CDPATH='' cd -- "$here/../.." && pwd -P)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'xfx-adoption-witness-mcp test: unsupported XSH host: %s\n' "$(uname -sm)" >&2; exit 2 ;;
esac
XSH_MODULE_PATH=$root/dotfiles:$root/tools/session:$here
export XSH_MODULE_PATH
cd "$root"
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/test.xsh" -- "$root"
