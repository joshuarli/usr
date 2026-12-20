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
        rootfs_type() { printf '%s\n' "xfs"; }
        ensure_edge() { :; }
        bootstrap_git() { :; }
        installed_mode() { printf '%s\n' "${INSTALL_MODE:-server}"; }
        setup_github_ssh_key() { printf 'github-key-step\n'; }
        as_root() {
            printf '%s\n' "$@"
            IFS= read -r _k || true
            if [ -n "${_k:-}" ]; then printf 'stdin-key-present\n'; fi
        }
        setup_alpine
    ) </dev/null 2>/dev/null
}

rootfs_gate() {
    gate_type=$1
    (
        uname() { printf 'Linux\n'; }
        . "$tmp/setup-lib.sh"
        rootfs_type() { printf '%s\n' "$gate_type"; }
        require_xfs_root
    )
}

expect_rootfs_refusal() {
    status=0
    out=$(rootfs_gate "$1" 2>&1) || status=$?
    [ "$status" -ne 0 ] || fail "require_xfs_root accepted a $1 root"
    case $out in
    *"root filesystem is not xfs"*) ;;
    *) fail "require_xfs_root refused a $1 root without the XFS message: $out" ;;
    esac
}
expect_rootfs_refusal ext4
expect_rootfs_refusal btrfs
expect_rootfs_refusal tmpfs
expect_rootfs_refusal ""
status=0
rootfs_gate xfs >/dev/null 2>&1 || fail "require_xfs_root refused an xfs root"

live_iso() {
    (
        uname() { printf 'Linux\n'; }
        . "$tmp/setup-lib.sh"
        rootfs_type() { printf 'tmpfs\n'; }
        as_root() {
            printf 'setup-alpine:%s\n' "$*" >>"$tmp/live-iso.log"
            return 0
        }
        tty_prompt() {
            case $1 in
            *disk*) printf '%s\n' "$LIVE_DISK" ;;
            *Install*) printf '%s\n' "$LIVE_ANSWER" ;;
            esac
        }
        setup_from_live_iso
    )
}

: >"$tmp/live-iso.log"
decline_disk=/dev/vda
for candidate in /dev/disk0 /dev/sda /dev/nvme0n1; do
    [ -b "$candidate" ] && { decline_disk=$candidate; break; }
done
status=0
out=$(LIVE_ANSWER=NO LIVE_DISK=$decline_disk live_iso 2>&1) || status=$?
[ "$status" -ne 0 ] || fail "live ISO install proceeded without confirmation"
case $out in
*"installation not confirmed"*) ;;
*) fail "live ISO install declined without the confirmation message: $out" ;;
esac
[ ! -s "$tmp/live-iso.log" ] || fail "live ISO install ran setup-alpine without confirmation"

status=0
out=$(LIVE_ANSWER=CONFIRM LIVE_DISK=relative/path live_iso 2>&1) || status=$?
[ "$status" -ne 0 ] || fail "live ISO install accepted a relative INSTALL_DISK"
case $out in
*"must be an absolute block device path"*) ;;
*) fail "live ISO install refused a relative disk for the wrong reason: $out" ;;
esac
[ ! -s "$tmp/live-iso.log" ] || fail "live ISO install ran setup-alpine for a relative disk"

status=0
out=$(LIVE_ANSWER=CONFIRM LIVE_DISK=/dev/not-a-block-device live_iso 2>&1) || status=$?
[ "$status" -ne 0 ] || fail "live ISO install accepted a non-block INSTALL_DISK"
case $out in
*"is not a block device"*) ;;
*) fail "live ISO install refused a non-block disk for the wrong reason: $out" ;;
esac
[ ! -s "$tmp/live-iso.log" ] || fail "live ISO install ran setup-alpine for a non-block disk"

args=$(provision_args INSTALL_MODE= USER_NAME=)
case $args in
*USER_NAME=* | *INSTALL_MODE=* | *TS_AUTHKEY=*) fail "bootstrap exported an unset or empty value: $args" ;;
esac
case $args in
*install.sh*) ;;
*) fail "bootstrap did not reach install.sh: $args" ;;
esac
args=$(provision_args USER_NAME=ada INSTALL_MODE=server TS_AUTHKEY=tskey-test)
for want in USER_NAME=ada INSTALL_MODE=server; do
    case $args in
    *"$want"*) ;;
    *) fail "bootstrap dropped $want: $args" ;;
    esac
done
case $args in
*"TS_AUTHKEY="*) fail "bootstrap put TS_AUTHKEY on the as_root argv: $args" ;;
esac
case $args in
*"stdin-key-present"*) ;;
*) fail "bootstrap did not deliver TS_AUTHKEY on stdin: $args" ;;
esac
case $args in
*install.sh*) ;;
*) fail "bootstrap did not reach install.sh: $args" ;;
esac

case $args in
*github-key-step*) ;;
*) fail "bootstrap skipped the GitHub key of a server: $args" ;;
esac
args=$(provision_args INSTALL_MODE=control-plane)
case $args in
*install.sh*github-key-step*) fail "bootstrap wants a GitHub key on a control-plane host: $args" ;;
*install.sh*) ;;
*) fail "bootstrap did not reach install.sh: $args" ;;
esac

mkdir -p "$tmp/ghhome/.local/bin" "$tmp/ghhome/.ssh"
: >"$tmp/ghhome/.ssh/github.pub"
cat >"$tmp/ghhome/.local/bin/gh" <<'GH'
#!/bin/sh
printf '%s token=%s\n' "$*" "${GH_TOKEN:-}" >>"$LOG"
case $1 in
auth | ssh-key) [ "${GH_TOKEN:-}" = good-token ] || exit 1 ;;
esac
GH
chmod +x "$tmp/ghhome/.local/bin/gh"

key_upload() {
    : >"$tmp/su.log"
    : >"$tmp/gh.log"
    (
        cd "$root/.."
        unset GH_TOKEN
        for assignment in "$@"; do eval "export $assignment"; done
        export USER_NAME=josh LOG="$tmp/gh.log" HOME="$tmp/ghhome"
        uname() { printf 'Linux\n'; }
        . "$tmp/setup-lib.sh"
        id() { if [ "${1:-}" = -u ]; then printf '%s\n' "$FAKE_UID"; else command id "$@"; fi; }
        getent() { printf 'josh:x:%s:%s::%s:/bin/sh\n' "$(command id -u)" "$(command id -g)" "$tmp/ghhome"; }
        su() {
            printf '%s\n' "$*" >>"$tmp/su.log"
            while [ "$1" != -c ]; do shift; done
            cat >"$tmp/su-stdin"
            HOME="$tmp/ghhome" LOG="$tmp/gh.log" sh -c "$2" <"$tmp/su-stdin"
        }
        setup_github_ssh_key
    ) </dev/null >"$tmp/key.out" 2>&1
}

uploaded() { grep -q '^ssh-key add .* token=good-token$' "$tmp/gh.log"; }

status=0
key_upload FAKE_UID=0 GH_TOKEN=good-token || status=$?
[ "$status" -eq 0 ] || fail "root run with GH_TOKEN failed: $(cat "$tmp/key.out")"
uploaded || fail "root run with GH_TOKEN did not register the key: $(cat "$tmp/gh.log")"
! grep -q good-token "$tmp/su.log" || fail "GH_TOKEN reached su argv: $(cat "$tmp/su.log")"

status=0
key_upload FAKE_UID="$(id -u)" GH_TOKEN=good-token || status=$?
[ "$status" -eq 0 ] && uploaded || fail "setup-user run with GH_TOKEN did not register the key"

status=0
key_upload FAKE_UID=0 GH_TOKEN=rejected || status=$?
[ "$status" -ne 0 ] || fail 'root run with a rejected GH_TOKEN exited 0'
! uploaded || fail 'a rejected GH_TOKEN registered the key'

status=0
key_upload FAKE_UID=0 || status=$?
[ "$status" -eq 0 ] || fail "unattended run without GH_TOKEN failed: $(cat "$tmp/key.out")"
! uploaded || fail 'a run without credentials registered the key'

status=0
key_upload FAKE_UID=1 GH_TOKEN=good-token || status=$?
[ "$status" -ne 0 ] || fail 'a skipped upload with GH_TOKEN set exited 0'
! uploaded || fail 'a foreign-account run registered the key'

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
