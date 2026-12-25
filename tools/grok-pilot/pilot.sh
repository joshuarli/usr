#!/bin/sh
# Run the Grok Build pilot (main.xsh) on the pinned XSH runtime from the repository root.
set -eu
entry=$(realpath "$0")
here=${entry%/*}
root=$(CDPATH='' cd -- "$here/../.." && pwd -P)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'grok-pilot: unsupported host: %s\n' "$(uname -sm)" >&2; exit 2 ;;
esac
mkdir -p "${TMPDIR:-$root/.work/tmp}"
TMPDIR=$(CDPATH='' cd -- "${TMPDIR:-$root/.work/tmp}" && pwd -P)
XSH_MODULE_PATH=$here
export TMPDIR XSH_MODULE_PATH
cd "$root"
exec sh bootstrap/xsh-run "$triple" bootstrap/xsh-runtime.lock "${GROK_PILOT_ENTRY:-$here/main.xsh}" "$@"
