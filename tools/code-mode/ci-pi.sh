#!/bin/sh
# Pi Code Mode qualification gate for CI: install the pinned Pi runtime, then run
# `probe.py check --pi` against it.
#
#   sh tools/code-mode/ci-pi.sh host                   # this host: macOS arm64, or Linux musl
#   sh tools/code-mode/ci-pi.sh linux/amd64|linux/arm64  # a pinned Alpine container (needs docker)
#
# `host` installs Node from tools/sync/tools.lock.json (buildlib, digest-verified) and
# the Pi runtime from tools/pi/runtime.pin.json (pi_release.install, digest-verified),
# then runs the probe with python3 and that Node. It needs sh, curl, tar with xz, git, bash (Pi's bash tool),
# python3 3.11+, procps (the tests call ps -A -o pid=,ppid=), and on Linux musl >= 1.2.5
# (bootstrap/buildlib-run's requirement).
#
# The container form exists because GitHub's JavaScript actions need glibc: checkout happens on
# the glibc host, and the musl builds the pin ships run in a pinned Alpine image with the
# checkout mounted read-only. Nothing is written to the host.
#
# CI_PI_WORK moves the scratch directory (default .work/ci-pi in the checkout).
set -eu

# Alpine 3.24.2, the multi-arch index digest (covers linux/amd64 and linux/arm64).
IMAGE=alpine:3.24.2@sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6

fail() { printf 'ci-pi: %s\n' "$*" >&2; exit 1; }
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH='' cd -- "$here/../.." && pwd)

host() {
    case "$(uname -s):$(uname -m)" in
        Darwin:arm64) target=darwin-arm64 ;;
        Linux:x86_64) target=linux-x64 ;;
        Linux:aarch64|Linux:arm64) target=linux-arm64 ;;
        *) fail "unsupported host: $(uname -s) $(uname -m)" ;;
    esac
    work=${CI_PI_WORK:-$root/.work/ci-pi}
    mkdir -p "$work/tmp"
    # Each helper prints exactly one line on stdout: a directory.
    bindir=$(sh "$root/bootstrap/buildlib-run" -- -m buildlib tools install node --lock "$root/tools/sync/tools.lock.json" --cache "$work/tools")
    PATH="$bindir:$PATH"; export PATH
    node_path=$(command -v node)
    [ "$node_path" = "$bindir/node" ] || fail "node resolves to $node_path, not the locked build in $bindir"
    runtime=$(sh "$root/bootstrap/buildlib-run" -- -P -s "$here/ci_pi_install.py" "$work/pi-runtime" "$target" "$work/pi-cache")
    printf 'ci-pi: target %s\nci-pi: node %s (%s)\nci-pi: %s\nci-pi: runtime %s\n' "$target" "$(node --version)" "$node_path" "$(python3 --version)" "$runtime"
    TMPDIR="$work/tmp" USR_PI_RUNTIME_DIR="$runtime" exec python3 -I "$here/probe.py" check --pi
}

in_container() {
    apk add --no-cache bash ca-certificates curl git grep procps-ng python3 tar xz >/dev/null
    CI_PI_WORK=${CI_PI_WORK:-/tmp/ci-pi}; export CI_PI_WORK
    host
}

case "${1:-}" in
    host) host ;;
    in-container) in_container ;;
    linux/amd64|linux/arm64)
        docker pull --quiet --platform "$1" "$IMAGE" >/dev/null
        exec docker run --rm --platform "$1" -v "$root:/usr-repo:ro" -w /usr-repo "$IMAGE" sh tools/code-mode/ci-pi.sh in-container ;;
    *) fail 'usage: ci-pi.sh host | linux/amd64 | linux/arm64' ;;
esac
