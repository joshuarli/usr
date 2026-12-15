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
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/rst-test.xsh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
mkdir -p "$scratch/root/child"
printf '# Guide\n' > "$scratch/root/child/guide.md"
printf '%s\n' 'outside' > "$scratch/outside.md"
printf 'a\000b' > "$scratch/root/binary.md"
: > "$scratch/root/empty.md"
dd if=/dev/zero of="$scratch/root/large.md" bs=1048576 count=3 2>/dev/null
ln -s child/guide.md "$scratch/root/alias.md"
ln -s child "$scratch/root/link-directory"
ln -s ../outside.md "$scratch/root/outside.md"
mkfifo "$scratch/root/pipe.md"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/source-test.xsh" -- "$scratch/root"
