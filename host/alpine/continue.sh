#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH='' cd -- "$here/../.." && pwd)
case "$(uname -sm)" in
	Darwin\ arm64) triple=aarch64-apple-darwin ;;
	Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
	Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
	*) printf 'continue: no pinned XSH runtime for %s\n' "$(uname -sm)" >&2; exit 2 ;;
esac
XSH_MODULE_PATH=$here:$root/tools/sync
export XSH_MODULE_PATH
if [ "${1:-}" = --test ]; then
	exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/continue-test.xsh"
fi
command -v curl >/dev/null || apk add --quiet curl
command -v git >/dev/null || apk add --quiet git
[ -n "${HOME:-}" ] || HOME=/root
export HOME
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/continue.xsh" "$@"
