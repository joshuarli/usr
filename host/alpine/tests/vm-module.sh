#!/bin/sh
# Resolve the Buildlib vm.xsh module pinned in vm-module.lock and run an XSH
# entry with it on XSH_MODULE_PATH as vmlib.vm.
# Usage: vm-module.sh run ENTRY [ARGS...]
# Set VM_MODULE_PATH to a directory containing vm.xsh (or that file itself) to
# use a local checkout instead of fetching the pinned release.
set -eu
fail() { printf 'vm-module: %s\n' "$*" >&2; exit 1; }
[ "$#" -ge 2 ] || fail 'usage: vm-module.sh run ENTRY [ARGS...]'
[ "$1" = run ] || fail 'usage: vm-module.sh run ENTRY [ARGS...]'
shift
entry=$1
shift

here=$(CDPATH='' cd -- "$(dirname "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
lock=$here/vm-module.lock
cache=$root/.work/tmp/vm-module
local_root=$root/.work/tmp/vm-module-local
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

is_sha() {
    [ "${#1}" -eq 64 ] || return 1
    case "$1" in
        *[!0-9a-f]*) return 1 ;;
        *[!0]*) return 0 ;;
        *) return 1 ;;
    esac
}

placeholder=0
case "$url" in *PLACEHOLDER*) placeholder=1 ;; esac
case "$size" in ''|0|*[!0-9]*) placeholder=1 ;; esac
is_sha "$archive_sha" || placeholder=1
is_sha "$module_sha" || placeholder=1

if [ -n "${VM_MODULE_PATH:-}" ]; then
    case "$VM_MODULE_PATH" in
        /*) ;;
        *)
            case "$VM_MODULE_PATH" in
                */*) module_dir=${VM_MODULE_PATH%/*} module_base=${VM_MODULE_PATH##*/} ;;
                *) module_dir=. module_base=$VM_MODULE_PATH ;;
            esac
            module_dir=$(CDPATH='' cd -- "$module_dir" 2>/dev/null && pwd -P) ||
                fail "VM_MODULE_PATH directory does not exist: $VM_MODULE_PATH"
            VM_MODULE_PATH=$module_dir/$module_base
            ;;
    esac
    if [ -f "$VM_MODULE_PATH/vm.xsh" ]; then
        module_file=$VM_MODULE_PATH/vm.xsh
    elif [ -f "$VM_MODULE_PATH" ] && [ "$(basename "$VM_MODULE_PATH")" = vm.xsh ]; then
        module_file=$VM_MODULE_PATH
    else
        fail "VM_MODULE_PATH has no vm.xsh: $VM_MODULE_PATH"
    fi
    if [ "$placeholder" -eq 0 ]; then
        got=$(sha256 "$module_file")
        [ "$got" = "$module_sha" ] || fail "local vm.xsh has SHA-256 $got; $lock pins $module_sha"
    fi
    module_root=$local_root
    mkdir -p "$module_root/vmlib"
    cp "$module_file" "$module_root/vmlib/vm.xsh"
else
    [ "$placeholder" -eq 0 ] ||
        fail "vm-module.lock is a placeholder; set the published pin or VM_MODULE_PATH to a local buildlib xsh directory"
    module_root=$cache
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
        unzip -p "$archive" vm.xsh > "$stage/vm.xsh" 2>/dev/null || fail "$archive has no vm.xsh"
        got=$(sha256 "$stage/vm.xsh")
        [ "$got" = "$module_sha" ] || fail "vm.xsh has SHA-256 $got; $lock pins $module_sha"
        mv -f "$stage/vm.xsh" "$module_file"
        rm -rf "$stage"
        stage=
    fi
fi

case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) fail "no pinned XSH runtime for $(uname -sm)" ;;
esac
mkdir -p "$root/.work/tmp"
XSH_MODULE_PATH="$module_root:$here" TMPDIR="$root/.work/tmp" exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$entry" "$@"
