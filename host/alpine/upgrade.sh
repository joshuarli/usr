#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH='' cd -- "$here/../.." && pwd)
case "$(uname -sm)" in
	Darwin\ arm64) triple=aarch64-apple-darwin ;;
	Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
	Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
	*) printf 'upgrade: no pinned XSH runtime for %s\n' "$(uname -sm)" >&2; exit 2 ;;
esac
XSH_MODULE_PATH=$here:$root/tools/sync
export XSH_MODULE_PATH
if [ "${1:-}" = --test ]; then
	mkdir -p "$root/.work/tmp"
	scratch=$(mktemp -d "$root/.work/tmp/ut.XXXXXX")
	cleanup() { rm -rf "$scratch"; }
	trap cleanup 0
	trap 'exit 130' INT
	trap 'exit 143' TERM
	exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/upgrade-test.xsh" "$here" "$root" "$scratch"
fi
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/upgrade-main.xsh" "$@"
