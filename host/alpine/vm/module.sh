#!/bin/sh
# Resolve the Buildlib vm.xsh module pinned in module.lock and run an XSH
# entry with it on XSH_MODULE_PATH as vmlib.vm, beside the vm modules, the
# provisioner's and sync's.
# Usage: vm/module.sh run ENTRY [ARGS...]
set -eu
fail() { printf 'vm: %s\n' "$*" >&2; exit 1; }
[ "$#" -ge 2 ] || fail 'usage: vm/module.sh run ENTRY [ARGS...]'
[ "$1" = run ] || fail 'usage: vm/module.sh run ENTRY [ARGS...]'
shift
entry=$1
shift

here=$(CDPATH='' cd -- "$(dirname "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
lock=$here/module.lock
cache=$root/.work/tmp/vm-module
stage=

cleanup() { [ -z "$stage" ] || rm -rf "$stage"; }
trap cleanup 0
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

if command -v sha256sum >/dev/null 2>&1; then
    sha256() { sha256sum "$1" | cut -d ' ' -f 1; }
elif command -v shasum >/dev/null 2>&1; then
    sha256() { shasum -a 256 "$1" | cut -d ' ' -f 1; }
else
    fail 'need sha256sum or shasum'
fi

url='' size='' archive_sha='' module_sha=''
while read -r kind first second third _; do
    case "$kind/$first" in
        archive/*) url=$first size=$second archive_sha=$third ;;
        module/vm.xsh) module_sha=$second ;;
    esac
done < "$lock"
[ -n "$url" ] && [ -n "$size" ] && [ -n "$archive_sha" ] && [ -n "$module_sha" ] ||
    fail "invalid pin in $lock"

module_file=$cache/vmlib/vm.xsh
if [ ! -f "$module_file" ] || [ "$(sha256 "$module_file")" != "$module_sha" ]; then
    command -v curl >/dev/null 2>&1 || fail 'need curl'
    command -v unzip >/dev/null 2>&1 || fail 'need unzip'
    mkdir -p "$cache/vmlib"
    stage=$(mktemp -d "$cache/.stage.XXXXXXXX")
    archive=$stage/buildlib-xsh.zip
    curl -sS --fail --location --connect-timeout 10 --retry 3 --retry-connrefused \
        --max-time 300 --proto '=https' --proto-redir '=https' --output "$archive" "$url"
    actual=$(wc -c < "$archive" | tr -d ' ')
    [ "$actual" = "$size" ] || fail "$archive is $actual bytes; $lock pins $size"
    got=$(sha256 "$archive")
    [ "$got" = "$archive_sha" ] || fail "archive has SHA-256 $got; $lock pins $archive_sha"
    unzip -p "$archive" vm.xsh > "$stage/vm.xsh" || fail "$archive has no vm.xsh"
    got=$(sha256 "$stage/vm.xsh")
    [ "$got" = "$module_sha" ] || fail "vm.xsh has SHA-256 $got; $lock pins $module_sha"
    mv -f "$stage/vm.xsh" "$module_file"
    rm -rf "$stage"
    stage=
fi

case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) fail "no pinned XSH runtime for $(uname -sm)" ;;
esac
mkdir -p "$root/.work/tmp"
XSH_MODULE_PATH="$cache:$here:$root/host/alpine:$root/tools/sync" TMPDIR="$root/.work/tmp" exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$entry" "$@"
