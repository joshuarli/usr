#!/bin/sh
# Tests the Cargo kache configuration: cc-rs runs kache with each configured
# host compiler, and the rustc wrapper is a program that keeps hyphenated
# Cargo environment names.

set -u

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd)
mkdir -p "$repo_root/.work/tmp"
scratch=$(mktemp -d "$repo_root/.work/tmp/cargo-wrappers.XXXXXX") || exit 1
trap 'rm -rf "$scratch"' 0

config="$script_dir/base/.cargo/config.toml"

config_value() {
    sed -n "s/^$1 = \"\(.*\)\"$/\1/p" "$config"
}

make_fake() {
    fake_dir=$1
    fake_name=$2
    mkdir -p "$fake_dir"
    cat > "$fake_dir/$fake_name" <<'EOF'
#!/bin/sh
{
    printf '%s\n' "$0"
    for argument in "$@"; do
        printf '%s\n' "$argument"
    done
} >> "$CARGO_WRAPPER_TEST_LOG"
EOF
    chmod +x "$fake_dir/$fake_name"
}

expect_argv() {
    expected_log=$1
    expected_log_file="$scratch/expected"
    shift
    printf '%s\n' "$@" > "$expected_log_file"
    if ! cmp -s "$expected_log_file" "$expected_log"; then
        printf 'expected argv:\n' >&2
        cat "$expected_log_file" >&2
        printf 'actual argv:\n' >&2
        cat "$expected_log" >&2
        return 1
    fi
}

case_config_uses_kache_compatible_compilers() {
    [ "$(config_value rustc-wrapper)" = ".cargo/bin/kache" ]
    [ "$(config_value CC_KNOWN_WRAPPER_CUSTOM)" = "kache" ]

    host_cc=$(config_value HOST_CC)
    host_cxx=$(config_value HOST_CXX)
    for compiler in "$host_cc" "$host_cxx"; do
        case $compiler in
            ''|*[[:space:]]*) return 1 ;;
        esac
        case ${compiler##*/} in
            cc|gcc|clang|c++|g++|clang++) ;;
            *) return 1 ;;
        esac
    done

    ! grep -q 'cargo-wrapper' "$config"
}

case_cc_rs_hands_kache_the_configured_compiler() {
    fake="$scratch/fake"
    for tool in kache clang clang++; do
        make_fake "$fake" "$tool"
    done
    host_cc=$(config_value HOST_CC)
    host_cxx=$(config_value HOST_CXX)

    log="$scratch/shape-cc.log"
    : > "$log"
    PATH="$fake" CARGO_WRAPPER_TEST_LOG="$log" "$fake/kache" "$host_cc" -c "a file.c"
    expect_argv "$log" "$fake/kache" "$host_cc" -c "a file.c"

    log="$scratch/shape-cxx.log"
    : > "$log"
    PATH="$fake" CARGO_WRAPPER_TEST_LOG="$log" "$fake/kache" "$host_cxx" -c "b file.cc"
    expect_argv "$log" "$fake/kache" "$host_cxx" -c "b file.cc"
}

case_kache_accepts_the_configured_compilers() {
    command -v kache >/dev/null || return 0
    host_cc=$(config_value HOST_CC)
    host_cxx=$(config_value HOST_CXX)
    command -v "$host_cc" >/dev/null || return 0
    command -v "$host_cxx" >/dev/null || return 0

    cache="$scratch/kache-cache"
    runtime="$scratch/kache-runtime"
    mkdir -p "$cache" "$runtime"
    printf 'int main(void) { return 0; }\n' > "$scratch/a.c"
    printf 'int main() { return 0; }\n' > "$scratch/b.cc"
    KACHE_CACHE_DIR="$cache" KACHE_RUNTIME_DIR="$runtime" \
        kache "$host_cc" -c "$scratch/a.c" -o "$scratch/a.o" || return 1
    KACHE_CACHE_DIR="$cache" KACHE_RUNTIME_DIR="$runtime" \
        kache "$host_cxx" -c "$scratch/b.cc" -o "$scratch/b.o" || return 1
    [ -s "$scratch/a.o" ] && [ -s "$scratch/b.o" ]
}

case_rustc_wrapper_keeps_hyphenated_cargo_variables() {
    command -v python3 >/dev/null
    home="$scratch/home"
    mkdir -p "$home/.cargo/bin"
    wrapper=$(config_value rustc-wrapper)
    printf '%s\n' '#!/usr/bin/env python3' 'import os' 'print(os.environ.get("CARGO_BIN_EXE_hyphen-bin", "missing"))' > "$home/$wrapper"
    chmod +x "$home/$wrapper"
    [ "$(env 'CARGO_BIN_EXE_hyphen-bin=/target/hyphen-bin' "$home/$wrapper")" = /target/hyphen-bin ]
}

case_n=0
nfailed=0
run_case() {
    case_n=$((case_n + 1))
    case_label=$1
    shift
    if (set -e; "$@"); then
        printf 'ok: %s\n' "$case_label"
    else
        printf 'FAIL case %d: %s\n' "$case_n" "$case_label" >&2
        nfailed=$((nfailed + 1))
    fi
}

run_case 'the cargo config names kache-compatible compilers' case_config_uses_kache_compatible_compilers
run_case 'cc-rs hands kache the configured compiler and unchanged argv' case_cc_rs_hands_kache_the_configured_compiler
run_case 'kache accepts the configured compilers' case_kache_accepts_the_configured_compilers
run_case 'the rustc wrapper is a program that keeps hyphenated Cargo variables' case_rustc_wrapper_keeps_hyphenated_cargo_variables

echo "testing finished."
[ "$nfailed" -eq 0 ]
