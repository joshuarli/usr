#!/bin/sh
# OMP needs its own config and the native-parent marker consumed by usr's bridge.
set -eu
export USR_NATIVE_PARENT=omp
export USR_DELEGATION=native
unset PI_CODING_AGENT_DIR PI_PROFILE PI_SMOL_MODEL PI_SLOW_MODEL PI_PLAN_MODEL
case "$0" in
    /*) self=$0 ;;
    *) self=$(command -v "$0") ;;
esac
target=$(readlink "$self") || target=$self
case "$target" in
    /*) ;;
    *) target=${self%/*}/$target ;;
esac
dir=${target%/*}
export PI_CONFIG_FILES="$dir/config.yml"
exec "$dir/omp" "$@"
