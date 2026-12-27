#!/bin/sh
# Build a bootable disk of an Alpine host in the control-plane mode, or the lock of packages it is built from.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
exec sh "$here/vm/module.sh" run "$here/vm/disk.xsh" "$@"
