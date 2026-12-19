#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd)
shim="$repo_root/dotfiles/base/.local/bin/sh"
config_src="$repo_root/dotfiles/base/.config/sh/config.sh"

work_root="$repo_root/.work/tmp"
mkdir -p "$work_root"
scratch=$(mktemp -d "$work_root/sh-shim.XXXXXX")
trap 'rm -rf "$scratch"' 0
trap 'exit 1' HUP INT TERM

home="$scratch/home"
cfg="$scratch/cfg"
shimbin="$scratch/shimbin"
mkdir -p "$home" "$cfg/sh" "$shimbin"
cp "$config_src" "$cfg/sh/config.sh"
ln -s "$shim" "$shimbin/sh"

nfailed=0
sysbin=/usr/bin:/bin
expect() {
    description=$1 wanted=$2 got=$3
    if [ "$got" = "$wanted" ]; then
        printf 'ok: %s\n' "$description"
    else
        printf 'FAIL: %s (wanted [%s], got [%s])\n' "$description" "$wanted" "$got"
        nfailed=$((nfailed + 1))
    fi
}

show='printf "%s|%s|%s" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME" "$XDG_DATA_HOME"'

got=$(env PATH="$sysbin" HOME="$home" XDG_CONFIG_HOME="$cfg" XDG_CACHE_HOME="$scratch/cache" XDG_DATA_HOME="$scratch/data" \
    "$shim" -c "$show" 2>&1)
expect 'preset XDG directories survive a shim-invoked child' "$cfg|$scratch/cache|$scratch/data" "$got"

got=$(env -u XDG_CACHE_HOME -u XDG_DATA_HOME PATH="$sysbin" HOME="$home" XDG_CONFIG_HOME="$cfg" \
    "$shim" -c "$show" 2>&1)
expect 'unset XDG directories default beneath HOME' "$cfg|$home/.cache|$home/.local/share" "$got"

got=$(env -u XDG_CONFIG_HOME PATH="$sysbin" HOME="$scratch/cfg-home" "$shim" -c "printf x" 2>&1 >/dev/null)
expect 'a missing shared config still reports itself as a note' \
    "sh: note: $scratch/cfg-home/.config/sh/config.sh not readable; continuing without shared environment" "$got"

got=$(env -u XDG_CONFIG_HOME PATH="$sysbin" HOME=/root "$shim" -c "printf x" 2>&1 >/dev/null)
expect 'a privileged HOME does not warn about the user config' '' "$got"

got=$(env -i "$shim" -c 'printf ok' 2>&1)
expect 'env -i through the shim prints only the command output' ok "$got"

got=$(env -i "$shim" -c 'printf ok' 2>&1 >/dev/null)
expect 'env -i stderr is empty' '' "$got"

mkdir -p "$scratch/copya" "$scratch/copyb"
cp "$shim" "$scratch/copya/sh"
cp "$shim" "$scratch/copyb/sh"
chmod +x "$scratch/copya/sh" "$scratch/copyb/sh"
two_copy() {
    env PATH="$scratch/copya:$scratch/copyb:/usr/bin:/bin" HOME="$home" XDG_CONFIG_HOME="$cfg" "$@"
}
if command -v timeout >/dev/null 2>&1; then
    got=$(two_copy timeout 10 "$scratch/copya/sh" -c 'printf ok' 2>&1)
else
    got=$(two_copy "$scratch/copya/sh" -c 'printf ok' 2>&1)
fi
expect 'two shim copies on PATH with a foreign HOME reach the system shell' ok "$got"

if got=$(env PATH="$shimbin:/usr/bin:/bin" HOME="$home" XDG_CONFIG_HOME="$cfg" \
    /bin/sh "$script_dir/dsh-launcher-test.sh" 2>&1); then
    expect 'dsh-launcher-test passes with the shim first on PATH' ok ok
else
    expect 'dsh-launcher-test passes with the shim first on PATH' ok "$got"
fi

if [ "$nfailed" -ne 0 ]; then
    printf '%s sh shim check(s) failed\n' "$nfailed" >&2
    exit 1
fi
