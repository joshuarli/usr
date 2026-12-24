#!/bin/sh
set -eu

usr_url=https://github.com/joshuarli/usr

die() { printf 'setup: %s\n' "$*" >&2; exit 1; }
say() { printf 'setup: %s\n' "$*"; }

PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH

os=$(uname -s)
os_id=unknown
os_version=
if [ -r /etc/os-release ]; then
    os_id=$(awk -F= '$1 == "ID" { gsub(/^"/, "", $2); gsub(/"$/, "", $2); print $2; exit }' /etc/os-release)
    os_version=$(awk -F= '$1 == "VERSION_ID" { gsub(/^"/, "", $2); gsub(/"$/, "", $2); print $2; exit }' /etc/os-release)
fi
[ -n "$os_id" ] || os_id=unknown

case $os in
Linux) ;;
*) die "unsupported OS $os; this bootstrap supports only Alpine Linux" ;;
esac

as_root() {
    if [ "$(id -u)" -eq 0 ]; then
        "$@"
    elif command -v doas >/dev/null 2>&1; then
        doas "$@"
    elif command -v sudo >/dev/null 2>&1; then
        sudo "$@"
    else
        die 'run as root or install doas or sudo'
    fi
}

as_setup_user() {
    if [ "$(id -u)" -eq "$setup_uid" ]; then
        sh -c "$1"
    elif [ -n "${GH_TOKEN:-}" ]; then
        printf '%s\n' "$GH_TOKEN" | su -l -s /bin/sh "$setup_user" -c "IFS= read -r GH_TOKEN; export GH_TOKEN; $1"
    else
        su -l -s /bin/sh "$setup_user" -c "$1"
    fi
}

github_login() {
    if auth_status=$(as_setup_user "\$HOME/.local/bin/gh auth status --hostname github.com 2>&1"); then
        :
    else
        if [ ! -r /dev/tty ] || [ ! -t 2 ]; then
            say 'GitHub is not authenticated. Run: gh auth login --hostname github.com --git-protocol https --web --skip-ssh-key --scopes admin:public_key'
            say 'then rerun setup.sh'
            return 1
        fi
        say 'log in to GitHub and approve public-key access'
        as_setup_user "\$HOME/.local/bin/gh auth login --hostname github.com --git-protocol https --web --skip-ssh-key --scopes admin:public_key" </dev/tty ||
            die 'GitHub login failed'
        auth_status=$(as_setup_user "\$HOME/.local/bin/gh auth status --hostname github.com 2>&1") ||
            die 'GitHub login did not complete'
    fi

    case $auth_status in
        *admin:public_key*) ;;
        *)
            if [ ! -r /dev/tty ] || [ ! -t 2 ]; then
                say 'GitHub login needs admin:public_key. Run: gh auth refresh --hostname github.com --scopes admin:public_key'
                say 'then rerun setup.sh'
                return 1
            fi
            say 'refresh GitHub access to allow SSH-key upload'
            as_setup_user "\$HOME/.local/bin/gh auth refresh --hostname github.com --scopes admin:public_key" </dev/tty ||
                die 'could not grant GitHub public-key access'
            auth_status=$(as_setup_user "\$HOME/.local/bin/gh auth status --hostname github.com 2>&1") ||
                die 'GitHub authentication is unavailable'
            case $auth_status in
                *admin:public_key*) ;;
                *) die 'GitHub login lacks admin:public_key access' ;;
            esac
            ;;
    esac

    return 0
}

installed_mode() { cat /etc/home/install-mode; }

setup_github_ssh_key() {
    setup_user=${USER_NAME:-josh}
    setup_entry=$(getent passwd "$setup_user") || die "no such user: $setup_user"
    setup_uid=$(printf '%s\n' "$setup_entry" | cut -d: -f3)
    setup_home=$(printf '%s\n' "$setup_entry" | cut -d: -f6)
    github_key=$setup_home/.ssh/github.pub
    [ -x "$setup_home/.local/bin/gh" ] || die 'gh is not installed for the setup user'
    [ -f "$github_key" ] && [ ! -L "$github_key" ] || die "missing public key: $github_key"
    [ -n "$(find "$github_key" -prune -user "$setup_uid")" ] || die "$github_key is not owned by $setup_user"

    if [ "$(id -u)" -ne 0 ] && [ "$(id -u)" -ne "$setup_uid" ]; then
        [ -z "${GH_TOKEN:-}" ] || die "GH_TOKEN is set but the key upload must run as $setup_user; run setup.sh from that account"
        say "GitHub login and key upload must run as $setup_user; run setup.sh from that account"
        return 0
    fi

    if [ -n "${GH_TOKEN:-}" ]; then
        as_setup_user "\$HOME/.local/bin/gh auth status --hostname github.com" >/dev/null 2>&1 ||
            die 'GitHub rejected GH_TOKEN'
    else
        github_login || return 0
    fi

    as_setup_user "\$HOME/.local/bin/gh ssh-key add \$HOME/.ssh/github.pub --title \"\$(hostname) Alpine\" --type authentication" ||
        die 'could not upload the GitHub SSH key'
    say 'GitHub SSH key is registered'
}

checkout_git() {
    checkout_command="export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1; $1"
    if [ -n "$checkout_user" ]; then
        su -l -s /bin/sh "$checkout_user" -c "$checkout_command"
    else
        sh -c "$checkout_command"
    fi
}

converted=false
converting=false

## The live Alpine ISO mounts a tmpfs root and has no installed system to
## provision. Install from it with the XFS-first path; the installed system
## is provisioned on the next run.
## Prompt on /dev/tty, not stdin: setup.sh is commonly piped (`wget -O - |
## sh`), so stdin is the script itself even on an interactive terminal.
tty_prompt() {
    [ -r /dev/tty ] || die "no controlling terminal; run setup.sh interactively or set INSTALL_DISK"
    printf '%s' "$1" >&2
    read -r answer </dev/tty || die "no answer to: $1"
    printf '%s\n' "$answer"
}

setup_from_live_iso() {
    if [ -n "${INSTALL_DISK:-}" ]; then
        disk=$INSTALL_DISK
    else
        disk=$(tty_prompt 'live Alpine ISO: disk to install to (erased): ') || die 'no disk chosen'
    fi
    case $disk in
    /*) ;;
    *) die "INSTALL_DISK must be an absolute block device path, not $disk" ;;
    esac
    [ -b "$disk" ] || die "INSTALL_DISK $disk is not a block device"
    answer=$(tty_prompt "Install Alpine to $disk with XFS and reflinks? This erases $disk. [y/N] ") || die 'no confirmation'
    case $answer in
    y|Y|yes|YES) ;;
    *) die 'installation not confirmed' ;;
    esac
    mirror=${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine}
    say "installing Alpine edge on $disk (XFS root, reflinks)"
    if [ -n "${SETUP_ALPINE_FILE:-}" ]; then
        as_root env \
            ROOTFS=xfs \
            MKFS_OPTS_ROOT='-m reflink=1' \
            APKREPOSOPTS="$mirror/edge/main $mirror/edge/community" \
            DISKOPTS="-m sys -k stable $disk" \
            ERASE_DISKS="$disk" \
            setup-alpine -f "$SETUP_ALPINE_FILE" </dev/tty
    else
        as_root env \
            ROOTFS=xfs \
            MKFS_OPTS_ROOT='-m reflink=1' \
            APKREPOSOPTS="$mirror/edge/main $mirror/edge/community" \
            DISKOPTS="-m sys -k stable $disk" \
            ERASE_DISKS="$disk" \
            setup-alpine </dev/tty
    fi
    say 'installation complete; reboot into the installed system, then rerun setup.sh to provision'
}

ensure_edge() {
    # Edge's VERSION_ID names the next release (3.25.0) right after a stable release, so the repositories decide.
    if awk '{ sub(/#.*/, "") } NF { n++; if ($1 !~ /\/edge\/(main|community)\/*$/) other = 1 }
            END { exit !(n && !other) }' /etc/apk/repositories 2>/dev/null; then
        return 0
    fi
    say "converting Alpine ${os_version:-unknown} to edge; this upgrades every package"
    as_root sh -ec '
        printf "%s\n" \
            https://dl-cdn.alpinelinux.org/alpine/edge/main \
            https://dl-cdn.alpinelinux.org/alpine/edge/community \
            >/etc/apk/repositories
        apk update --quiet
        apk upgrade --available --interactive=no
        if apk info -e linux-lts >/dev/null 2>&1; then
            apk add --interactive=no linux-stable
            apk del --interactive=no linux-lts
        fi
        # GRUB reads XFS without its log, and init now runs from replaced files, so
        # the shutdown cannot make the root read-only and write the log back. GRUB
        # would start the old kernel. Freezing the root empties the log.
        apk add --interactive=no --quiet --virtual .setup-fsfreeze util-linux-misc
        fsfreeze -f /; fsfreeze -u /
        apk del --interactive=no --quiet .setup-fsfreeze
    '
    converted=true
    say 'converted to edge'
}

## The filesystem type mounted at /; the live ISO mounts tmpfs there.
## Authoritative: no override, because this decides whether to enter a
## destructive install path.
rootfs_type() {
    awk '$2 == "/" { print $3; exit }' /proc/mounts 2>/dev/null
}

root_device() {
    awk '$2 == "/" { print $1; exit }' /proc/mounts 2>/dev/null
}

## Provisioning needs an XFS root. An ext4 root can become one when the operator
## names its device, in CONVERT_ROOT or at the prompt; anything else is refused
## before any package or repository change. A live ISO (tmpfs root) is not an
## installed system; it takes the install path instead.
require_xfs_root() {
    found=$(rootfs_type)
    [ "$found" = xfs ] && return 0
    reinstall="reinstall Alpine with an XFS root: ROOTFS=xfs MKFS_OPTS_ROOT='-m reflink=1' (see host/alpine/README.md)"
    [ "$found" = ext4 ] || die "root filesystem is not xfs (${found:-unknown}); $reinstall"
    device=$(root_device)
    named=${CONVERT_ROOT:-}
    if [ -z "$named" ] && [ -r /dev/tty ] && [ -t 2 ]; then
        say "the root filesystem is ext4 and provisioning needs XFS. $device can be converted at the next start"
        say 'use this only on a fresh install without data that you cannot lose'
        named=$(tty_prompt "Type $device to convert it, or press Enter to stop: ") || die 'no answer'
    fi
    [ -n "$named" ] || die "root filesystem is not xfs (ext4); on a fresh install set CONVERT_ROOT=$device to convert it, or $reinstall"
    [ "$named" = "$device" ] || die "$named is not the root device $device; nothing was changed"
    converting=true
}

## Set dest to a current checkout of this repository.
ensure_checkout() {
    command -v git >/dev/null 2>&1 || {
        say 'installing git'
        as_root apk add --interactive=no git
    }

    # When root, the checkout lives in the setup user's home and git runs as
    # that user: root's home is closed to them, and provisioning needs their checkout.
    checkout_user=
    checkout_home=${HOME:-}
    if [ "$(id -u)" -eq 0 ]; then
        checkout_user=${USER_NAME:-josh}
        checkout_entry=$(getent passwd "$checkout_user") ||
            die "user $checkout_user does not exist; create it with setup-user -a $checkout_user, or set USER_NAME"
        checkout_home=$(printf '%s\n' "$checkout_entry" | cut -d: -f6)
    fi

    if [ -f ./host/alpine/install.sh ] && [ -f ./sync ]; then
        dest=$PWD
        say "using checkout at $dest"
    else
        [ -n "$checkout_home" ] || die 'HOME is not set; run from the usr checkout or set HOME'
        dest=$checkout_home/usr
        if [ -f "$dest/host/alpine/install.sh" ]; then
            say "using existing checkout at $dest"
        elif [ -e "$dest" ]; then
            die "$dest exists but is not a usr checkout; move it aside"
        else
            say "cloning $usr_url to $dest"
            checkout_git "git clone '$usr_url' '$dest'" || die "could not clone $usr_url to $dest"
        fi
    fi
    checkout_git "cd '$dest' && git pull --ff-only" || die "could not update $dest; pull it by hand"
}

setup_alpine() {
    require_xfs_root
    if [ "$converting" = true ]; then
        ensure_checkout
        as_root sh "$dest/host/alpine/xfs-root.sh" stage </dev/null || die 'the root was not converted'
        say 'reboot to convert the root to XFS, then rerun setup.sh to provision'
        return 0
    fi
    ensure_edge
    if [ "$converted" = true ]; then
        say 'reboot into Alpine edge, then rerun setup.sh to provision'
        return 0
    fi

    ensure_checkout
    as_root sh "$dest/host/alpine/xfs-root.sh" finish </dev/null || die 'could not finish the conversion to XFS'

    say 'provisioning Alpine'
    if [ -z "${TS_AUTHKEY:-}" ] && [ -t 2 ]; then
        say 'if Tailscale needs authorization, open the device URL printed during provisioning'
    fi
    set --
    for name in USER_NAME INSTALL_MODE; do
        eval "value=\${$name:-}"
        [ -z "$value" ] || set -- "$@" "$name=$value"
    done
    if [ -n "${TS_AUTHKEY:-}" ]; then
        printf '%s\n' "$TS_AUTHKEY" | as_root env "$@" sh -c 'IFS= read -r TS_AUTHKEY; export TS_AUTHKEY; exec sh "$1" </dev/null' sh "$dest/host/alpine/install.sh"
    else
        as_root env "$@" sh "$dest/host/alpine/install.sh" </dev/null
    fi
    [ "$(installed_mode)" = control-plane ] || setup_github_ssh_key
    [ "$converted" = false ] || say 'reboot to finish the edge upgrade'
}

case $os_id in
alpine)
    if [ "$(rootfs_type)" = tmpfs ]; then
        setup_from_live_iso
    else
        setup_alpine
    fi
    ;;
*) die "unsupported distribution $os_id; this bootstrap supports only Alpine Linux" ;;
esac
