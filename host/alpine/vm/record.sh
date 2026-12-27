#!/bin/sh
# Run by vm/resolve.xsh as root of an Alpine root of the guest's architecture, with
# SYNC_XSH_RECORD_URLS set: run sync as provisioning runs it, for the server and then
# the desktop profile, so that everything sync fetches is recorded for the guest. A command
# that fails is reported and the rest still run: the guest meets the same refusals, and
# an answer nothing recorded fails there naming its URL.
# Usage: record.sh TRIPLE. SYNC_XSH_ASSET and SYNC_XSH_LIBRARY_ASSET seed the runtime.
set -eu
[ "$#" -eq 1 ] || { echo 'usage: record.sh TRIPLE' >&2; exit 2; }
usr=$HOME/usr
sh "$usr/bootstrap/xsh-library-run" "$1" "$usr/bootstrap/xsh-runtime.lock" "$usr/bootstrap/xsh-library.lock" --startup
unset SYNC_XSH_ASSET SYNC_XSH_LIBRARY_ASSET
rustup-init -y --no-modify-path --default-toolchain none >/dev/null
cd "$usr"
failed=
for profile in server desktop; do
	for command in links tools bridge; do
		echo "record: DL_PROFILE=$profile sh sync $command"
		DL_PROFILE=$profile sh sync "$command" || failed="$failed $profile:$command"
	done
done
[ -z "$failed" ] || echo "record: incomplete:$failed"
