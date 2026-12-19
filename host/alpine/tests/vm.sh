#!/bin/sh
# Alpine VM journey: run the XSH supervisor (host/alpine/tests/vm.xsh).
# Requires qemu-system-<arch>, qemu-img, curl, UEFI firmware, and a clean
# checkout (the journey provisions HEAD). VM_ARCH selects the guest arch.
# Buildlib's vm module comes from the release pinned in tests/vm-module.lock.
set -eu
cd "$(dirname "$0")/.."
here=$PWD
exec sh "$here/tests/vm-module.sh" run "$here/tests/vm.xsh" "$@"
