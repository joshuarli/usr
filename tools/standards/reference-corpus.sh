#!/bin/sh
set -eu
script_dir=$(dirname "$0")
here=$(CDPATH='' cd "$script_dir" && pwd -P)
root=${here%/tools/standards}
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'standards corpus: unsupported XSH host\n' >&2; exit 2 ;;
esac
TMPDIR=$root/.work/tmp
SYNC_XSH_CACHE=${SYNC_XSH_CACHE:-$TMPDIR/standards-xsh-cache}
digest=$(awk -v target="$triple" '$1 == target {print $4}' "$root/bootstrap/xsh-runtime.lock")
STANDARDS_XSH=$SYNC_XSH_CACHE/$digest
export TMPDIR SYNC_XSH_CACHE STANDARDS_XSH
mkdir -p "$TMPDIR"
cd "$root"
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/reference-corpus.xsh" "$@"
