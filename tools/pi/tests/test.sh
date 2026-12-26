#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
if [ "$#" -ge 1 ]; then
    group=$1
    shift
else
    group=offline
fi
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
library=$(sh "$root/bootstrap/xsh-library-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/bootstrap/xsh-library.lock" "$here/library_path.xsh")
XSH_MODULE_PATH=$library:$root/dotfiles:$root/tools/sync:$here:$root/tools/pi:$root/tools/api-launchers:$root/tools/subagent-bridge/src:$root/tools/policy
export TMPDIR XSH_MODULE_PATH
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/test_$group.xsh" "$root" "$@"
