#!/bin/sh
# Set up an emulated ThinkPad X200 the way host/alpine/README.md tells a person to. On demand only: it takes hours, and needs
# qemu-system-x86_64, qemu-img, curl, ssh and the network.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
exec sh "$here/../vm/module.sh" run "$here/vm-x200.xsh" "$@"
