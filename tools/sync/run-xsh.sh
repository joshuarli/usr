#!/bin/sh
# Run tools/sync/MODULE.xsh on the pinned XSH runtime with the pinned buildlib modules on XSH_MODULE_PATH.
# Usage: sh tools/sync/run-xsh.sh MODULE [ARG...]
# SYNC_LINKS_XSH and SYNC_LINKS_XSH_BUILDLIB together name another runtime and module directory.
set -eu
usage() { printf 'usage: sh tools/sync/run-xsh.sh MODULE [ARG...]\n' >&2; exit 2; }
[ "$#" -ge 1 ] || usage
module=$1
shift
case "$module" in
    ''|*[!a-z0-9_]*) usage ;;
esac
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../.." && pwd -P)
entry=$here/$module.xsh
[ -f "$entry" ] || { printf 'run-xsh: no %s\n' "$entry" >&2; exit 2; }
cd "$root"
# These override a test's scratch home, so a test would write into the real one. The sh shim in
# ~/.local/bin sets them again, so the runner below is started with /bin/sh.
case "$module" in
    test_*) unset XDG_DATA_HOME XDG_STATE_HOME ;;
esac
xsh=${SYNC_LINKS_XSH:-}
buildlib=${SYNC_LINKS_XSH_BUILDLIB:-}
if [ -n "$xsh$buildlib" ]; then
    case "$xsh:$buildlib" in
        /?*:/?*) ;;
        *) printf 'run-xsh: set SYNC_LINKS_XSH to an absolute xsh executable and SYNC_LINKS_XSH_BUILDLIB to a buildlib XSH module directory, or neither\n' >&2; exit 2 ;;
    esac
    [ -x "$xsh" ] && [ -f "$buildlib/install.xsh" ] || { printf 'run-xsh: %s is not an executable or %s lacks install.xsh\n' "$xsh" "$buildlib" >&2; exit 2; }
    XSH_MODULE_PATH=$buildlib
    export XSH_MODULE_PATH
    exec "$xsh" "$entry" "$@"
fi
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'run-xsh: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
exec /bin/sh "$root/bootstrap/xsh-library-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/bootstrap/xsh-library.lock" "$entry" "$@"
