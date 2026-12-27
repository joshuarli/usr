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
        checkout_git() { :; }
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

prompted_args() {
    (
        cd "$root/.."
        unset USER_NAME INSTALL_MODE TS_AUTHKEY SETUP_SKIP
        for assignment in "$@"; do export "${assignment?}"; done
        uname() { printf 'Linux\n'; }
        . "$tmp/setup-lib.sh"
        have_tty() { return 0; }
        rootfs_type() { printf '%s\n' xfs; }
        ensure_edge() { :; }
        checkout_git() { :; }
        installed_mode() { printf '%s\n' "${RECORDED_MODE:-${INSTALL_MODE:-server}}"; }
        read_recorded_skips() { printf '%s' "${RECORDED_SKIPS:-}"; }
        setup_github_ssh_key() { printf 'github-key-step\n'; }
        tty_prompt() {
            printf '%s\n' "$1" >>"$tmp/prompt.log"
            case $1 in
            'user name'*) printf '%s\n' "${TTY_USER:-}" ;;
            'install type'*) printf '%s\n' "${TTY_MODE:-}" ;;
            tailscale:*) printf '%s\n' "${TTY_TAILSCALE:-}" ;;
            github:*) printf '%s\n' "${TTY_GITHUB:-}" ;;
            containers:*) printf '%s\n' "${TTY_CONTAINERS:-}" ;;
            tools:*) printf '%s\n' "${TTY_TOOLS:-}" ;;
            esac
        }
        as_root() { printf '%s\n' "$@"; }
        setup_alpine
    ) </dev/null 2>&1
}

rootfs_gate() {
    gate_type=$1
    (
        uname() { printf 'Linux\n'; }
        . "$tmp/setup-lib.sh"
        rootfs_type() { printf '%s\n' "$gate_type"; }
        root_device() { printf '/dev/vda3\n'; }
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

FAKE_REV=0123456789abcdef0123456789abcdef01234567

mkdir -p "$tmp/target/etc"
user_password() {
    (
        printf '%s\n' "josh:$1:1::" >"$tmp/target/etc/shadow"
        uname() { printf 'Linux\n'; }
        . "$tmp/setup-lib.sh"
        # shellcheck disable=SC2034 # setup.sh reads both
        resolved_user=josh resolved_mode=$2
        chroot() {
            printf '%s\n' "$*" >>"$tmp/chroot.log"
            [ "$2" != chpasswd ] || cat >>"$tmp/chroot.log"
            [ "$2" != passwd ] || return "${PASSWD_STATUS:-0}"
        }
        : >"$tmp/chroot.log"
        status=0
        set_user_password "$tmp/target" </dev/null >/dev/null 2>&1 || status=$?
        printf '%s %s' "$status" "$(tr '\n' ' ' <"$tmp/chroot.log")"
    )
}
want="0 $tmp/target chpasswd -e josh:* "
[ "$(user_password '!' control-plane)" = "$want" ] || fail "a locked control-plane user was not limited to SSH keys: $(user_password '!' control-plane)"
[ "$(user_password "\$6\$hash" desktop)" = '0 ' ] || fail "a usable password was changed"
if (: </dev/tty) 2>/dev/null; then
    [ "$(user_password '!' desktop)" = "0 $tmp/target passwd josh " ] || fail "a locked desktop user was not asked for a password"
    case $(PASSWD_STATUS=1 user_password '!' server) in
    '1 '*) ;;
    *) fail "a refused password was accepted" ;;
    esac
fi
printf 'setup-test: the installer gives a locked user a way in\n' >&2

convert_root() {
    type=$1
    shift
    (
        cd "$root/.."
        unset SETUP_SKIP SETUP_CONTINUING SETUP_CONTINUING_PHASE TS_AUTHKEY GH_TOKEN
        for assignment in "$@"; do export "${assignment?}"; done
        uname() { printf 'Linux\n'; }
        . "$tmp/setup-lib.sh"
        root_device() { printf '/dev/vda3\n'; }
        ensure_edge() { printf 'edge-step\n'; }
        checkout_git() {
            case $* in
            *rev-parse*) printf '%s\n' "$FAKE_REV" ;;
            esac
        }
        as_root() { printf '%s\n' "$*"; }
        installed_mode() { printf 'control-plane\n'; }
        rootfs_type() { printf '%s\n' "$type"; }
        setup_alpine
    ) </dev/null 2>&1
}
status=0
out=$(CONVERT_ROOT=/dev/vda convert_root ext4) || status=$?
[ "$status" -ne 0 ] || fail "an ext4 root was converted under another device's name: $out"
case $out in
*xfs-root.sh*) fail "a wrong CONVERT_ROOT reached the conversion: $out" ;;
*'/dev/vda is not the root device /dev/vda3'*) ;;
*) fail "a wrong CONVERT_ROOT was refused for the wrong reason: $out" ;;
esac
out=$(CONVERT_ROOT=/dev/vda3 convert_root ext4) || fail "the conversion of a named ext4 root failed: $out"
case $out in
*edge-step* | *install.sh*) fail "setup went on after preparing the conversion: $out" ;;
*xfs-root.sh*stage*) ;;
*) fail "a named ext4 root was not prepared for conversion: $out" ;;
esac
for want in "USER_NAME=josh" "INSTALL_MODE=control-plane" "SETUP_SKIP=" "SETUP_CHECKOUT=" "SETUP_REVISION=$FAKE_REV"; do
    case $out in
    *"$want"*) ;;
    *) fail "the conversion boundary dropped $want: $out" ;;
    esac
done
status=0
out=$(CONVERT_ROOT=/dev/vda3 convert_root btrfs) || status=$?
[ "$status" -ne 0 ] || fail "CONVERT_ROOT accepted a btrfs root: $out"
out=$(convert_root xfs) || fail "setup on an XFS root failed: $out"
case $out in
*'xfs-root.sh finish'*install.sh*) ;;
*) fail "setup on an XFS root did not finish a conversion before provisioning: $out" ;;
esac

# A stable install moves to edge once, whole. $edge/state holds one file per fact that the stand-in apk changes.
edge=$tmp/edge
mkdir -p "$edge/bin" "$edge/etc/apk" "$edge/state"
sed "s#/etc/apk/#$edge/etc/apk/#g; s#/etc/home/#$edge/etc/home/#g" "$tmp/setup-lib.sh" >"$edge/setup-lib.sh"
cat >"$edge/bin/apk" <<'EOF'
#!/bin/sh
set -eu
repositories=$EDGE_BOX/etc/apk/repositories
if [ "$1" = --repositories-file ]; then repositories=$2; shift 2; fi
command=$1
[ "$command" != info ] || { [ -e "$EDGE_BOX/state/$3" ]; exit; }
for name in "$@"; do :; done
printf 'apk %s %s\n' "$command" "$name" >>"$EDGE_BOX/log"
[ "${FAIL_AT:-}" != "$command $name" ] || exit 1
if grep -v /edge/ "$repositories" >>"$EDGE_BOX/log"; then exit 1; fi
case $command in
add) : >"$EDGE_BOX/state/$name" ;;
del) rm -f "$EDGE_BOX/state/$name" ;;
esac
EOF
cat >"$edge/bin/fsfreeze" <<'EOF'
#!/bin/sh
printf 'fsfreeze %s\n' "$1" >>"$EDGE_BOX/log"
[ "${FAIL_AT:-}" != "fsfreeze $1" ]
EOF
chmod +x "$edge/bin/apk" "$edge/bin/fsfreeze"
mkdir -p "$edge/host/alpine"
cat >"$edge/host/alpine/continue.sh" <<'EOF'
set -eu
printf '%s %s %s\n' "$1" "$USER_NAME" "$INSTALL_MODE" >>"$EDGE_BOX/log"
[ "${FAIL_AT:-}" != "$1" ]
EOF
ensure_edge_run() {
    (
        : >"$edge/log"
        uname() { printf 'Linux\n'; }
        . "$edge/setup-lib.sh"
        PATH=$edge/bin:$PATH
        EDGE_BOX=$edge
        export PATH EDGE_BOX
        # shellcheck disable=SC2034 # setup.sh reads it
        os_version=$1
        as_root() { "$@"; }
        resolved_user=ada resolved_mode=server dest=$edge ensure_edge
        printf 'converted=%s\n' "$converted"
    ) 2>&1
}
whole='apk update --quiet
apk upgrade --interactive=no
apk add linux-stable
apk del linux-lts
prepare-boot ada server
apk add util-linux-misc
fsfreeze -f
fsfreeze -u
apk del .setup-fsfreeze'
stable_box() {
    rm -rf "${edge:?}/state" "${edge:?}/etc"
    mkdir -p "$edge/state" "$edge/etc/apk"
    : >"$edge/state/linux-lts"
    printf 'https://mirror.test/alpine/v3.24/%s\n' main community >"$edge/etc/apk/repositories"
}
edge_box() {
    stable_box
    printf 'https://mirror.test/alpine/edge/%s\n' main community >"$edge/etc/apk/repositories"
}
for step in 'update --quiet' 'upgrade --interactive=no' 'add linux-stable' 'del linux-lts' prepare-boot 'add util-linux-misc' 'fsfreeze -f' 'fsfreeze -u' 'del .setup-fsfreeze'; do
    stable_box
    cp "$edge/etc/apk/repositories" "$edge/before"
    status=0
    out=$(FAIL_AT=$step ensure_edge_run 3.24.2) || status=$?
    [ "$status" -ne 0 ] || fail "an upgrade that failed at '$step' passed: $out"
    cmp -s "$edge/before" "$edge/etc/apk/repositories" || fail "an upgrade that failed at '$step' already counts as edge"
    # The stopped run may have replaced the release file and the kernel.
    out=$(ensure_edge_run 3.26.0_alpha20261225) || fail "the upgrade that stopped at '$step' did not finish: $out"
    case $out in *converted=true*) ;; *) fail "the upgrade that stopped at '$step' was skipped: $out" ;; esac
    grep -q '^apk upgrade' "$edge/log" && grep -q '^fsfreeze -u' "$edge/log" || fail "the upgrade that stopped at '$step' was not repeated: $(cat "$edge/log")"
    [ -e "$edge/state/linux-stable" ] && [ ! -e "$edge/state/linux-lts" ] || fail "the upgrade that stopped at '$step' kept the old kernel"
    out=$(ensure_edge_run 3.26.0_alpha20261225) || fail "a finished upgrade failed: $out"
    [ "$out" = converted=false ] && [ ! -s "$edge/log" ] || fail "a finished upgrade ran again: $out"
done
stable_box
out=$(ensure_edge_run 3.24.2) || fail "the upgrade to edge failed: $out"
[ "$(cat "$edge/log")" = "$whole" ] || fail "the upgrade to edge ran other steps: $(cat "$edge/log")"
[ "$(cat "$edge/etc/apk/repositories")" = 'https://dl-cdn.alpinelinux.org/alpine/edge/main
https://dl-cdn.alpinelinux.org/alpine/edge/community' ] || fail "the upgrade recorded other repositories: $(cat "$edge/etc/apk/repositories")"
[ "$(ls "$edge/etc/apk")" = repositories ] || fail "the upgrade left files behind: $(ls "$edge/etc/apk")"

# Hosts where an earlier version stopped halfway have the edge repositories already.
for version in 3.24.2 3.26.0_alpha20261225; do
    edge_box
    cp "$edge/etc/apk/repositories" "$edge/before"
    out=$(ensure_edge_run "$version") || fail "an unfinished upgrade on $version failed: $out"
    [ "$(cat "$edge/log")" = "$whole" ] || fail "an unfinished upgrade on $version was not repeated: $(cat "$edge/log")"
    cmp -s "$edge/before" "$edge/etc/apk/repositories" || fail "repeating an upgrade changed the mirror"
done
edge_box
rm "$edge/state/linux-lts"
mkdir -p "$edge/etc/home"
printf 'server\n' >"$edge/etc/home/install-mode"
out=$(ensure_edge_run 3.24.2) || fail "a provisioned host between releases failed: $out"
case $out in *converted=true*) ;; *) fail "a provisioned host with stable packages was skipped: $out" ;; esac
for version in 3.25.0 3.26.0_alpha20261225; do
    edge_box
    rm "$edge/state/linux-lts"
    out=$(ensure_edge_run "$version") || fail "an edge host on $version failed: $out"
    [ "$out" = converted=false ] || fail "an edge host on $version was upgraded again: $out"
    edge_box
    mkdir -p "$edge/etc/home"
    printf 'server\n' >"$edge/etc/home/install-mode"
    out=$(ensure_edge_run "$version") || fail "a provisioned server with linux-lts on $version failed: $out"
    [ "$out" = converted=false ] || fail "a provisioned server on $version lost linux-lts: $out"
done
printf 'setup-test: an upgrade to edge that stops halfway is repeated whole\n' >&2

boundary_setup() {
    (
        cd "$root/.."
        unset USER_NAME INSTALL_MODE SETUP_SKIP SETUP_CONTINUING SETUP_CONTINUING_PHASE TS_AUTHKEY GH_TOKEN
        for assignment in "$@"; do export "${assignment?}"; done
        uname() { printf 'Linux\n'; }
        . "$tmp/setup-lib.sh"
        rootfs_type() { printf 'xfs\n'; }
        # shellcheck disable=SC2034 # setup.sh reads it
        ensure_edge() { converted=true; printf 'edge-step\n'; }
        checkout_git() {
            case $* in
            *rev-parse*) printf '%s\n' "$FAKE_REV" ;;
            esac
        }
        as_root() { printf '%s\n' "$*"; }
        installed_mode() { printf 'server\n'; }
        setup_github_ssh_key() { printf 'github-key-step\n'; }
        setup_alpine
    ) </dev/null 2>&1
}
repo_root=$(cd "$root/.." && pwd)
out=$(boundary_setup) || fail "the edge boundary failed: $out"
for want in "USER_NAME=josh" "INSTALL_MODE=server" "SETUP_SKIP=" "SETUP_CHECKOUT=$repo_root" "SETUP_REVISION=$FAKE_REV" "continue.sh next edge /"; do
    case $out in
    *"$want"*) ;;
    *) fail "the edge boundary dropped $want: $out" ;;
    esac
done
case $out in
*github-key-step* | *install.sh* | *'reboot into Alpine edge'*) fail "setup went on after the edge boundary: $out" ;;
esac
status=0
out=$(boundary_setup SETUP_CONTINUING=1 SETUP_CONTINUING_PHASE=edge) || status=$?
[ "$status" -ne 0 ] || fail "the same edge boundary restarted twice: $out"
case $out in
*'the edge boundary already ran'*) ;;
*) fail "the same edge boundary was refused for the wrong reason: $out" ;;
esac
case $out in
*continue.sh* | *install.sh*) fail "the repeated edge boundary ran a command: $out" ;;
esac
out=$(boundary_setup TS_AUTHKEY=tskey-secret GH_TOKEN=secret-token 2>&1) || fail "the warned edge boundary failed: $out"
case $out in
*'TS_AUTHKEY cannot survive the restart; the Tailscale device login appears on the console instead'*) ;;
*) fail "the edge boundary did not warn about TS_AUTHKEY: $out" ;;
esac
case $out in
*'GH_TOKEN cannot survive the restart; the GitHub device login appears on the console instead'*) ;;
*) fail "the edge boundary did not warn about GH_TOKEN: $out" ;;
esac
[ "$(printf '%s\n' "$out" | grep -c 'cannot survive the restart')" -eq 2 ] || fail "the credential warning was not said once per credential: $out"
printf 'setup-test: the edge boundary records the checkout and restarts once\n' >&2

out=$(CONVERT_ROOT=/dev/vda3 convert_root ext4 TS_AUTHKEY=tskey-secret 2>&1) || fail "the warned conversion failed: $out"
[ "$(printf '%s\n' "$out" | grep -c 'TS_AUTHKEY cannot survive the restart')" -eq 1 ] || fail "the conversion boundary did not warn once about TS_AUTHKEY: $out"
printf 'setup-test: the conversion boundary warns about credentials that cannot survive the restart\n' >&2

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
case ${args#*provisioning Alpine} in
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

: >"$tmp/prompt.log"
out=$(prompted_args TTY_USER=ada TTY_MODE=s TTY_TAILSCALE=n TTY_GITHUB= TTY_CONTAINERS=n TTY_TOOLS=y) || fail "the prompted setup failed: $out"
for want in "USER_NAME=ada" "INSTALL_MODE=server" "SETUP_SKIP=tailscale containers"; do
    printf '%s\n' "$out" | grep -qx "$want" || fail "the prompted setup lacked $want: $out"
done
case $out in
*github-key-step*) ;;
*) fail "the prompted setup skipped the GitHub key: $out" ;;
esac
for want in 'user name [josh]: ' 'install type, server or desktop [server]: ' \
    'tailscale: register this host with Tailscale and enable Tailscale SSH [Y/n]: ' \
    'github: create ~/.ssh/github and log in to GitHub to upload its public key [Y/n]: ' \
    'containers: install and enable the ctrs container engine [Y/n]: ' \
    'tools: install the sync tool set [Y/n]: '; do
    grep -qF "$want" "$tmp/prompt.log" || fail "the prompt [$want] was not asked: $(cat "$tmp/prompt.log")"
done
printf 'setup-test: the prompts name each optional step\n' >&2

: >"$tmp/prompt.log"
out=$(prompted_args RECORDED_MODE=control-plane TTY_USER=ada TTY_MODE= TTY_TAILSCALE=y) || fail "the prompted control-plane setup failed: $out"
for want in "USER_NAME=ada" "INSTALL_MODE=control-plane" "SETUP_SKIP="; do
    printf '%s\n' "$out" | grep -qx "$want" || fail "the prompted control-plane setup lacked $want: $out"
done
case $out in
*github-key-step*) fail "a control-plane host wanted a GitHub key: $out" ;;
esac
if grep -qE '^(github|containers|tools):' "$tmp/prompt.log"; then
    fail "a control-plane host asked an optional step it does not have: $(cat "$tmp/prompt.log")"
fi

: >"$tmp/prompt.log"
out=$(prompted_args RECORDED_SKIPS='tailscale' TTY_USER=ada TTY_MODE=s TTY_TAILSCALE= TTY_GITHUB= TTY_CONTAINERS= TTY_TOOLS=) || fail "the recorded default setup failed: $out"
printf '%s\n' "$out" | grep -qx "SETUP_SKIP=tailscale" || fail "the recorded skip was not the default: $out"
grep -qF 'tailscale: register this host with Tailscale and enable Tailscale SSH [y/N]: ' "$tmp/prompt.log" || fail "the recorded skip did not default to no: $(cat "$tmp/prompt.log")"
grep -qF 'github: create ~/.ssh/github and log in to GitHub to upload its public key [Y/n]: ' "$tmp/prompt.log" || fail "an unrecorded step did not default to yes: $(cat "$tmp/prompt.log")"
printf 'setup-test: the recorded skip is the default on a rerun\n' >&2

: >"$tmp/prompt.log"
out=$(prompted_args USER_NAME=ada INSTALL_MODE=server SETUP_SKIP="tailscale github" TTY_USER=ignored TTY_MODE=ignored) || fail "SETUP_SKIP setup failed: $out"
printf '%s\n' "$out" | grep -qx "SETUP_SKIP=tailscale github" || fail "SETUP_SKIP was not passed on: $out"
case $out in
*github-key-step*) fail "a skipped GitHub step still wanted a key: $out" ;;
esac
if [ -e "$tmp/prompt.log" ] && [ -s "$tmp/prompt.log" ]; then
    fail "SETUP_SKIP still asked a prompt: $(cat "$tmp/prompt.log")"
fi
out=$(prompted_args USER_NAME=ada INSTALL_MODE=server SETUP_SKIP=tailscale,github TTY_USER=ignored TTY_MODE=ignored) || fail "a comma-separated SETUP_SKIP failed: $out"
printf '%s\n' "$out" | grep -qx "SETUP_SKIP=tailscale github" || fail "a comma-separated SETUP_SKIP was not passed on: $out"
out=$(prompted_args USER_NAME=ada INSTALL_MODE=server SETUP_SKIP= TTY_USER=ignored TTY_MODE=ignored) || fail "an empty SETUP_SKIP setup failed: $out"
printf '%s\n' "$out" | grep -qx "SETUP_SKIP=" || fail "an empty SETUP_SKIP was not passed on: $out"
case $out in
*github-key-step*) ;;
*) fail "an empty SETUP_SKIP declined a step: $out" ;;
esac
status=0
out=$(prompted_args USER_NAME=ada INSTALL_MODE=server SETUP_SKIP="tailscale bogus" TTY_USER=ignored TTY_MODE=ignored) || status=$?
[ "$status" -ne 0 ] || fail "an unknown SETUP_SKIP step was accepted: $out"
case $out in
*"unknown optional step bogus"*) ;;
*) fail "an unknown SETUP_SKIP step was refused for the wrong reason: $out" ;;
esac
case $out in
*install.sh* | *github-key-step*) fail "an unknown SETUP_SKIP step reached a change: $out" ;;
esac
printf 'setup-test: SETUP_SKIP answers the steps without prompting and refuses an unknown name\n' >&2

mkdir -p "$tmp/clone/bin" "$tmp/clone/root" "$tmp/clone/ada"
cat >"$tmp/clone/bin/git" <<'GIT'
#!/bin/sh
printf '%s %s\n' "${AS_USER:-root}" "$*" >>"$GIT_LOG"
[ "$1" != clone ] || { mkdir -p "$3/host/alpine" && : >"$3/host/alpine/install.sh"; }
GIT
chmod +x "$tmp/clone/bin/git"

root_bootstrap() {
    (
        cd "$tmp/clone/root"
        unset INSTALL_MODE TS_AUTHKEY
        export USER_NAME=ada GIT_LOG="$tmp/clone/git.log"
        uname() { printf 'Linux\n'; }
        . "$tmp/setup-lib.sh"
        PATH=$tmp/clone/bin:$PATH
        HOME=$tmp/clone/root
        rootfs_type() { printf 'xfs\n'; }
        ensure_edge() { :; }
        installed_mode() { printf 'control-plane\n'; }
        id() { if [ "$*" = -u ]; then printf '0\n'; else printf '1000\n'; fi; }
        getent() { [ "$FAKE_ACCOUNT" = present ] && printf 'ada:x:1000:1000::%s:/bin/sh\n' "$tmp/clone/ada"; }
        su() {
            while [ "$1" != -c ]; do shift; done
            HOME="$tmp/clone/ada" AS_USER=ada sh -c "$2"
        }
        as_root() { printf '%s\n' "$*"; }
        setup_alpine
    ) </dev/null 2>&1
}

for run in first second; do
    : >"$tmp/clone/git.log"
    out=$(FAKE_ACCOUNT=present root_bootstrap) || fail "$run root bootstrap failed: $out"
    case $out in
    *"$tmp/clone/ada/usr/host/alpine/install.sh"*) ;;
    *) fail "$run root bootstrap did not provision from the user's checkout: $out" ;;
    esac
    [ ! -e "$tmp/clone/root/usr" ] || fail "$run root bootstrap left a checkout in root's home"
    ! grep -q '^root ' "$tmp/clone/git.log" || fail "$run root bootstrap ran git as root: $(cat "$tmp/clone/git.log")"
    grep -q '^ada pull --ff-only$' "$tmp/clone/git.log" || fail "$run root bootstrap did not update the checkout"
done

status=0
out=$(FAKE_ACCOUNT=missing root_bootstrap) || status=$?
[ "$status" -ne 0 ] || fail "root bootstrap accepted a missing user: $out"
case $out in
*"user ada does not exist"*) ;;
*) fail "root bootstrap refused a missing user for the wrong reason: $out" ;;
esac

: >"$tmp/clone/git.log"
out=$(FAKE_ACCOUNT=present SETUP_CONTINUING=1 root_bootstrap) || fail "the continuing root bootstrap failed: $out"
case $out in
*"$tmp/clone/ada/usr/host/alpine/install.sh"*) ;;
*) fail "the continuing root bootstrap did not provision from the user's checkout: $out" ;;
esac
! grep -q 'pull' "$tmp/clone/git.log" || fail "the continuing root bootstrap pulled: $(cat "$tmp/clone/git.log")"
printf 'setup-test: a continuing run uses the checkout without pulling\n' >&2

mkdir -p "$tmp/ghhome/.local/bin" "$tmp/ghhome/.ssh"
: >"$tmp/ghhome/.ssh/github.pub"
cat >"$tmp/ghhome/.local/bin/gh" <<'GH'
#!/bin/sh
printf '%s token=%s\n' "$*" "${GH_TOKEN:-}" >>"$LOG"
case "$*" in
"auth status --hostname github.com --json hosts --jq "*) printf '%s\n' "${FAKE_ACCESS:-}"; exit 0 ;;
esac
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
        PATH=$tmp/packages:$PATH
        have_tty() { [ "${FAKE_TTY:-}" = 1 ]; }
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

key_upload FAKE_UID=0 FAKE_ACCESS=refresh || fail 'missing scope stopped setup'
grep -q 'auth refresh' "$tmp/key.out" || fail 'missing scope did not offer refresh'

status=0
key_upload FAKE_UID=0 FAKE_TTY=1 || status=$?
[ "$status" -eq 0 ] || fail "a login that did not finish stopped setup: $(cat "$tmp/key.out")"
grep -q 'continuing without the GitHub SSH key' "$tmp/key.out" || fail "an unfinished login was not reported: $(cat "$tmp/key.out")"
! uploaded || fail 'an unfinished login registered the key'

status=0
key_upload FAKE_UID=1 GH_TOKEN=good-token || status=$?
[ "$status" -ne 0 ] || fail 'a skipped upload with GH_TOKEN set exited 0'
! uploaded || fail 'a foreign-account run registered the key'

mkdir "$tmp/packages"
mv "$tmp/ghhome/.local/bin/gh" "$tmp/packages/gh"
status=0
key_upload FAKE_UID=0 GH_TOKEN=good-token || status=$?
[ "$status" -eq 0 ] && uploaded || fail "a host with Alpine's gh did not register the key: $(cat "$tmp/key.out")"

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
