#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../.." && pwd -P)
case "$(uname -sm)" in
    'Linux x86_64') target=x86_64-unknown-linux-musl ;;
    'Linux aarch64'|'Linux arm64') target=aarch64-unknown-linux-musl ;;
    'Darwin arm64') target=aarch64-apple-darwin ;;
    *) printf '%s\n' 'work tests: unsupported host' >&2; exit 2 ;;
esac
if [ "$#" -gt 0 ]; then
    exec sh "$root/bootstrap/xsh-run" "$target" "$root/bootstrap/xsh-runtime.lock" "$@"
fi
WORK_XSH=$root/tools/work/test.sh
INTAKE_SCRIPT=$root/tools/work/intake.xsh
export WORK_XSH INTAKE_SCRIPT XSH_PREPARED_CACHE=off
cd "$root/tools/work"
sh compact/check.sh
exec sh "$root/dotfiles/base/.local/bin/xsht" test intake_test.xsh
