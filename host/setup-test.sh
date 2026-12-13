#!/bin/sh
set -eu

root=$(cd "$(dirname "$0")" && pwd)

TMPDIR=${TMPDIR:-/tmp}
tmp=$(mktemp -d "$TMPDIR/setup-test.XXXXXX")
trap 'rm -rf "$tmp"' 0
trap 'exit 1' HUP INT TERM

fail() { printf 'setup-test: %s\n' "$*" >&2; exit 1; }

sed '/^case \$os_id in$/,$d' "$root/setup.sh" >"$tmp/setup-lib.sh"

provision_args() {
    (
        cd "$root/.."
        unset USER_NAME INSTALL_MODE TS_AUTHKEY
        for assignment in "$@"; do eval "export $assignment"; done
        uname() { printf 'Linux\n'; }
        . "$tmp/setup-lib.sh"
        ensure_edge() { :; }
        bootstrap_git() { :; }
        setup_github_ssh_key() { :; }
        as_root() { printf '%s\n' "$@"; }
        setup_alpine
    ) </dev/null 2>/dev/null
}

args=$(provision_args INSTALL_MODE= USER_NAME=)
case $args in
*USER_NAME=* | *INSTALL_MODE=* | *TS_AUTHKEY=*) fail "bootstrap exported an unset or empty value: $args" ;;
esac
case $args in
*install.sh*) ;;
*) fail "bootstrap did not reach install.sh: $args" ;;
esac
args=$(provision_args USER_NAME=ada INSTALL_MODE=server TS_AUTHKEY=tskey-test)
for want in USER_NAME=ada INSTALL_MODE=server TS_AUTHKEY=tskey-test; do
    case $args in
    *"$want"*) ;;
    *) fail "bootstrap dropped $want: $args" ;;
    esac
done

os_id=
if [ -r /etc/os-release ]; then
    os_id=$(awk -F= '$1 == "ID" { gsub(/^"/, "", $2); gsub(/"$/, "", $2); print $2; exit }' /etc/os-release)
fi
if [ "$(uname -s)" = Linux ] && [ "$os_id" = alpine ]; then
    printf 'setup-test: skipped on Alpine Linux (the bootstrap would provision)\n'
    exit 0
fi

status=0
output=$(HOME="$tmp" sh "$root/setup.sh" 2>&1) || status=$?
[ "$status" -ne 0 ] || { printf 'setup-test: expected setup.sh to refuse, got success\n' >&2; exit 1; }
case $output in
*Alpine*) ;;
*)
    printf 'setup-test: expected an Alpine-only refusal, got: %s\n' "$output" >&2
    exit 1
    ;;
esac
[ ! -e "$tmp/usr" ] || { printf 'setup-test: refused run created %s\n' "$tmp/usr" >&2; exit 1; }
printf 'setup-test: ok\n'
