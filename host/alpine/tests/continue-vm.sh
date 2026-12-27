#!/bin/sh
# Single-invocation Alpine provisioning in QEMU: from the ISO and a stable ext4 install, kexec denied and permitted.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
exec sh "$here/../vm/module.sh" run "$here/continue-vm.xsh" "$@"
