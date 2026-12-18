#!/bin/sh
# Test and build the macOS usr-hook release binary for TARGET; the notices must be current.
# Cargo runs from tools/usr-hook so rustup selects that directory's rust-toolchain.toml.
set -eu
: "${TARGET:?TARGET must name the Rust target triple}"
root=$(pwd)
sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock tools/usr-hook/notices.xsh --check
cd tools/usr-hook
cargo test --locked --release --target-dir "$root/target"
cargo build --locked --release --bin usr-hook --target-dir "$root/target" --target "$TARGET"
"$root/target/$TARGET/release/usr-hook" --version | grep -q '^usr-hook [0-9]'
