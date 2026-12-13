#!/bin/sh
set -eu
[ "$#" -ge 1 ] || { printf 'usage: test.sh GROUP [CASE...]\n' >&2; exit 2; }
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
group=$1
shift
case "$group" in
    ''|*[!a-z_]*) printf 'pi test: invalid group: %s\n' "$group" >&2; exit 2 ;;
esac
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'pi test: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
mkdir -p "${TMPDIR:-$root/.work/tmp}"
TMPDIR=$(CDPATH='' cd -- "${TMPDIR:-$root/.work/tmp}" && pwd -P)
library=$(sh "$root/bootstrap/xsh-library-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/bootstrap/xsh-library.lock" "$root/tools/code-mode/src/library_path.xsh")
XSH_MODULE_PATH=$library:$root/dotfiles:$root/tools/sync:$here
export TMPDIR XSH_MODULE_PATH
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/test_$group.xsh" "$root" "$@"
