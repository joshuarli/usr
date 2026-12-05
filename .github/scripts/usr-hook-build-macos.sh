#!/bin/sh
# Test and build the macOS usr-hook release binary for TARGET; the notices must be current.
set -eu
: "${TARGET:?TARGET must name the Rust target triple}"
python3 -I tools/usr-hook/notices.py --check
cargo test --locked --release --manifest-path tools/usr-hook/Cargo.toml --target-dir target
cargo build --locked --release --bin usr-hook --manifest-path tools/usr-hook/Cargo.toml --target-dir target --target "$TARGET"
"target/$TARGET/release/usr-hook" --version | grep -q '^usr-hook [0-9]'
