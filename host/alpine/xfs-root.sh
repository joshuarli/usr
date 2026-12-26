#!/bin/sh
# Convert the ext4 root of a fresh Alpine install to XFS: stage before the reboot, finish after it.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH='' cd -- "$here/../.." && pwd)
case "$(uname -sm)" in
	Darwin\ arm64) triple=aarch64-apple-darwin ;;
	Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
	Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
	*) printf 'xfs-root: no pinned XSH runtime for %s\n' "$(uname -sm)" >&2; exit 2 ;;
esac
XSH_MODULE_PATH=$here:$root/tools/sync
export XSH_MODULE_PATH
if [ "${1:-}" = --test ]; then
	exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/xfs-root-test.xsh"
fi
command -v curl >/dev/null || apk add --quiet curl
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/xfs-root.xsh" "$@"
