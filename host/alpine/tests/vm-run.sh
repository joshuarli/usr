#!/bin/sh
# Alpine VM journey: run the XSH supervisor (host/alpine/tests/vm.xsh).
# Requires qemu-system-<arch>, qemu-img, curl, UEFI firmware, and a clean
# checkout (the journey provisions HEAD). VM_ARCH selects the guest arch.
set -eu
cd "$(dirname "$0")/.."
here=$PWD
root=$(CDPATH='' cd -- "$here/../.." && pwd)
case "$(uname -sm)" in
	Darwin\ arm64) triple=aarch64-apple-darwin ;;
	Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
	Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
	*) printf 'vm: no pinned XSH runtime for %s\n' "$(uname -sm)" >&2; exit 2 ;;
esac
mkdir -p "$root/.work/tmp"
XSH_MODULE_PATH="$here/tests" exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/tests/vm.xsh"
