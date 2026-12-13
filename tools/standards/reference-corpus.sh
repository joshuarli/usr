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
export TMPDIR SYNC_XSH_CACHE
mkdir -p "$TMPDIR"
cd "$root"
exec /bin/sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/reference-corpus.xsh" "$@"
