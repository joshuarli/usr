#!/bin/sh
# Convert ext4 installs to XFS in QEMU. Needs what vm.sh needs, the network, and a clean checkout.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
exec sh "$here/../vm/module.sh" run "$here/xfs-root-vm.xsh" "$@"
