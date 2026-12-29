#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd -P)
case "$(uname -sm)" in
    'Linux x86_64') target=x86_64-unknown-linux-musl ;;
    'Linux aarch64'|'Linux arm64') target=aarch64-unknown-linux-musl ;;
    'Darwin arm64') target=aarch64-apple-darwin ;;
    *) printf '%s\n' 'work tests: unsupported host' >&2; exit 2 ;;
esac
digest=''
while read -r row_target _ _ row_digest _; do
    if [ "$row_target" = "$target" ]; then digest=$row_digest; fi
done < "$root/bootstrap/xsh-runtime.lock"
[ -n "$digest" ] || { printf '%s\n' 'work tests: runtime pin missing' >&2; exit 2; }
sh "$root/bootstrap/xsh-run" "$target" "$root/bootstrap/xsh-runtime.lock" --startup
WORK_XSH=${SYNC_XSH_CACHE:-${XDG_CACHE_HOME:-${HOME:?}/.cache}/usr-xsh}/$digest
INTAKE_SCRIPT=$root/tools/work/intake.xsh
export WORK_XSH INTAKE_SCRIPT XSH_PREPARED_CACHE=off
cd "$root/tools/work"
exec sh "$root/dotfiles/base/.local/bin/xsht" test intake_test.xsh
