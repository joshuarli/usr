#!/bin/sh
# Close and open the lid of an emulated laptop that suspends to memory. Needs x86_64 Linux with KVM, iasl, the zzz that sync
# installs, and the network.
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
for tool in qemu-system-x86_64 qemu-img curl unzip iasl; do
	command -v "$tool" >/dev/null || { printf 'lid-vm: missing %s\n' "$tool" >&2; exit 2; }
done
[ -r "$HOME/.local/bin/zzz" ] || { echo 'lid-vm: missing ~/.local/bin/zzz; run sh sync tools zzz' >&2; exit 2; }
exec sh "$here/../vm/module.sh" run "$here/lid-vm.xsh" "$@"
