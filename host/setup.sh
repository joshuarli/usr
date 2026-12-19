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

bootstrap_git() {
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"
}

converted=false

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
    say "installing Alpine edge on $disk (XFS root, reflinks)"
    if [ -n "${SETUP_ALPINE_FILE:-}" ]; then
        as_root env \
            ROOTFS=xfs \
            MKFS_OPTS_ROOT='-m reflink=1' \
            APKREPOSOPTS='https://dl-cdn.alpinelinux.org/alpine/edge/main https://dl-cdn.alpinelinux.org/alpine/edge/community' \
            DISKOPTS="-m sys -k stable $disk" \
            ERASE_DISKS="$disk" \
            setup-alpine -f "$SETUP_ALPINE_FILE" </dev/tty
    else
        as_root env \
            ROOTFS=xfs \
            MKFS_OPTS_ROOT='-m reflink=1' \
            APKREPOSOPTS='https://dl-cdn.alpinelinux.org/alpine/edge/main https://dl-cdn.alpinelinux.org/alpine/edge/community' \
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
    '
    converted=true
    say 'converted to edge'
}

## The filesystem type mounted at /; the live ISO mounts tmpfs there.
rootfs_type() {
    if [ -n "${SETUP_ROOTFS_TYPE:-}" ]; then
        printf '%s\n' "$SETUP_ROOTFS_TYPE"
    else
        awk '$2 == "/" { print $3; exit }' /proc/mounts 2>/dev/null
    fi
}

## Refuse a non-XFS root before any package or repository change. A live ISO
## (tmpfs root) is not an installed system; it takes the install path instead.
require_xfs_root() {
    found=$(rootfs_type)
    [ "$found" = xfs ] && return 0
    die "root filesystem is not xfs (${found:-unknown}); reinstall Alpine with an XFS root: ROOTFS=xfs MKFS_OPTS_ROOT='-m reflink=1' (see host/alpine/README.md)"
}

setup_alpine() {
    require_xfs_root
    ensure_edge
    if [ "$converted" = true ]; then
        say 'reboot into Alpine edge, then rerun setup.sh to provision'
        return 0
    fi

    command -v git >/dev/null 2>&1 || {
        say 'installing git'
        as_root apk add --interactive=no git
    }

    if [ -f ./host/alpine/install.sh ] && [ -f ./sync ]; then
        dest=$PWD
        say "using checkout at $dest"
    else
        [ -n "${HOME:-}" ] || die 'HOME is not set; run from the usr checkout or set HOME'
        if [ -f "$HOME/usr/host/alpine/install.sh" ]; then
            dest=$HOME/usr
            say "using existing checkout at $dest"
        elif [ -e "$HOME/usr" ]; then
            die "$HOME/usr exists but is not a usr checkout; move it aside"
        else
            say "cloning $usr_url to $HOME/usr"
            bootstrap_git clone "$usr_url" "$HOME/usr"
            dest=$HOME/usr
        fi
    fi
    # Advance the checkout before provisioning. A normal checkout with an
    # upstream fast-forwards; a detached-HEAD bundle clone (the VM journey's
    # fixture) has no upstream, so refresh its refs instead. Run as the setup
    # user when root so git metadata stays user-owned.
    fetch_user=${USER_NAME:-josh}
    update_checkout() {
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$dest" \
            rev-parse --abbrev-ref --verify HEAD >/dev/null 2>&1 || return 1
        return 0
    }
    if [ "$(id -u)" -eq 0 ] && [ "$(id -u "$fetch_user" 2>/dev/null || echo 1)" != 0 ]; then
        su -l -s /bin/sh "$fetch_user" -c "cd '$dest' && GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 sh -ec '
            if git rev-parse --abbrev-ref --verify HEAD >/dev/null 2>&1; then
                git pull --ff-only
            else
                git fetch --all --tags --prune
            fi'" ||
            die "could not update $dest; pull it by hand"
    else
        if update_checkout; then
            bootstrap_git -C "$dest" pull --ff-only || die "could not update $dest; pull it by hand"
        else
            bootstrap_git -C "$dest" fetch --all --tags --prune || die "could not update $dest; pull it by hand"
        fi
    fi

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
    setup_github_ssh_key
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
