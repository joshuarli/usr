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
    if auth_status=$(as_setup_user "'$gh' auth status --hostname github.com 2>&1"); then
        :
    else
        if [ ! -r /dev/tty ] || [ ! -t 2 ]; then
            say 'GitHub is not authenticated. Run: gh auth login --hostname github.com --git-protocol https --web --skip-ssh-key --scopes admin:public_key'
            say 'then rerun setup.sh'
            return 1
        fi
        say 'log in to GitHub and approve public-key access'
        as_setup_user "'$gh' auth login --hostname github.com --git-protocol https --web --skip-ssh-key --scopes admin:public_key" </dev/tty ||
            die 'GitHub login failed'
        auth_status=$(as_setup_user "'$gh' auth status --hostname github.com 2>&1") ||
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
            as_setup_user "'$gh' auth refresh --hostname github.com --scopes admin:public_key" </dev/tty ||
                die 'could not grant GitHub public-key access'
            auth_status=$(as_setup_user "'$gh' auth status --hostname github.com 2>&1") ||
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

STEPS='tailscale github containers tools'

have_tty() { [ -r /dev/tty ] && [ -t 2 ]; }

mode_steps() {
    case $1 in
    control-plane) printf 'tailscale\n' ;;
    *) printf 'tailscale\ngithub\ncontainers\ntools\n' ;;
    esac
}

step_description() {
    case $1 in
    tailscale) printf 'register this host with Tailscale and enable Tailscale SSH' ;;
    github) printf 'create ~/.ssh/github and log in to GitHub to upload its public key' ;;
    containers) printf 'install and enable the ctrs container engine' ;;
    tools) printf 'install the sync tool set' ;;
    esac
}

## Print the step names in $1, which spaces or commas separate, or refuse an unknown one.
setup_skip_steps() {
    names=$(printf '%s' "$1" | tr ',' ' ')
    for name in $names; do
        case " $STEPS " in
        *" $name "*) ;;
        *) die "unknown optional step $name; SETUP_SKIP chooses from: $STEPS" ;;
        esac
    done
    printf '%s\n' "$names"
}

read_recorded_skips() {
    if [ -r /etc/home/skip ]; then tr '\n' ' ' </etc/home/skip; fi
}

in_skip() {
    case " ${resolved_skip:-} " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
    esac
}

ask_yes_no() {
    default=$3
    if [ "$default" = y ]; then hint='[Y/n]'; else hint='[y/N]'; fi
    while :; do
        answer=$(tty_prompt "$1: $2 $hint: ") || die "no answer for $1"
        case $answer in
        '') printf '%s\n' "$default"; return 0 ;;
        y | Y | yes | YES) printf 'y\n'; return 0 ;;
        n | N | no | NO) printf 'n\n'; return 0 ;;
        *) printf 'setup: answer y or n for %s\n' "$1" >&2 ;;
        esac
    done
}

## Resolve the user name once: USER_NAME when set, otherwise the answer on a
## terminal, otherwise josh. Only an answer or a set value is passed on.
resolve_user() {
    resolved_user=${USER_NAME:-}
    pass_user=false
    if [ -n "$resolved_user" ]; then
        pass_user=true
    elif have_tty; then
        resolved_user=$(tty_prompt 'user name [josh]: ') || die 'no answer'
        if [ -n "$resolved_user" ]; then pass_user=true; else resolved_user=josh; fi
    else
        resolved_user=josh
    fi
}

## Resolve the install type once: INSTALL_MODE when set, otherwise the answer on
## a terminal, otherwise the recorded mode or server.
resolve_mode() {
    resolved_mode=${INSTALL_MODE:-}
    pass_mode=false
    if [ -n "$resolved_mode" ]; then
        case $resolved_mode in
        server | desktop | control-plane) ;;
        *) die "INSTALL_MODE must be server, desktop or control-plane, not $resolved_mode" ;;
        esac
        pass_mode=true
        return 0
    fi
    default=server
    recorded=$(installed_mode 2>/dev/null || true)
    case $recorded in
    server | desktop | control-plane) default=$recorded ;;
    esac
    if have_tty; then
        answer=$(tty_prompt "install type, server or desktop [$default]: ") || die 'no answer'
        case $answer in
        '') resolved_mode=$default ;;
        s | server) resolved_mode=server ;;
        d | desktop) resolved_mode=desktop ;;
        *) die "INSTALL_MODE must be server or desktop, not $answer" ;;
        esac
        pass_mode=true
    else
        resolved_mode=$default
    fi
}

warn_credentials() {
    if [ -z "${TS_AUTHKEY:-}" ] && [ -z "${GH_TOKEN:-}" ]; then return 0; fi
    if [ -n "${TS_AUTHKEY:-}" ]; then
        say 'TS_AUTHKEY cannot survive the restart; the Tailscale device login appears on the console instead'
    fi
    if [ -n "${GH_TOKEN:-}" ]; then
        say 'GH_TOKEN cannot survive the restart; the GitHub device login appears on the console instead'
    fi
    SETUP_CREDENTIALS_NOTED=1
    export SETUP_CREDENTIALS_NOTED
}

live_partition() {
    case $1 in
    *[0-9]) printf '%sp%s\n' "$1" "$2" ;;
    *) printf '%s%s\n' "$1" "$2" ;;
    esac
}

live_repositories() {
    mirror=${ALPINE_MIRROR:-https://dl-cdn.alpinelinux.org/alpine}
    as_root sh -c "printf '%s\n' '$mirror/edge/main' '$mirror/edge/community' > /etc/apk/repositories" || return 1
    as_root apk update --quiet || return 1
}

unmount_live_target() {
    mnt=$1
    if [ -d /sys/firmware/efi ]; then
        umount "$mnt/boot/efi" 2>/dev/null || true
    else
        umount "$mnt/boot" 2>/dev/null || true
    fi
    umount "$mnt" 2>/dev/null || true
    rmdir "$mnt" 2>/dev/null || true
}

## Resolve the optional steps once: SETUP_SKIP when set, otherwise y/n answers on
## a terminal with the recorded answer as the default, otherwise the recorded answer.
resolve_skips() {
    steps=$(mode_steps "$resolved_mode")
    recorded=$(read_recorded_skips)
    if [ -n "${SETUP_SKIP+x}" ]; then
        resolved_skip=$(setup_skip_steps "$SETUP_SKIP") || exit 1
        return 0
    fi
    skipped=
    if have_tty; then
        for step in $steps; do
            case " $recorded " in
            *" $step "*) default=n ;;
            *) default=y ;;
            esac
            answer=$(ask_yes_no "$step" "$(step_description "$step")" "$default") || exit 1
            [ "$answer" = y ] || skipped="$skipped $step"
        done
    else
        for step in $steps; do
            case " $recorded " in
            *" $step "*) skipped="$skipped $step" ;;
            esac
        done
    fi
    resolved_skip=
    for step in $skipped; do
        resolved_skip="${resolved_skip:+$resolved_skip }$step"
    done
}

setup_github_ssh_key() {
    setup_user=${resolved_user:-${USER_NAME:-josh}}
    setup_entry=$(getent passwd "$setup_user") || die "no such user: $setup_user"
    setup_uid=$(printf '%s\n' "$setup_entry" | cut -d: -f3)
    setup_home=$(printf '%s\n' "$setup_entry" | cut -d: -f6)
    github_key=$setup_home/.ssh/github.pub
    # A CPU older than x86-64-v3 gets gh from Alpine.
    gh=$setup_home/.local/bin/gh
    [ -x "$gh" ] || gh=$(command -v gh) || die 'gh is not installed for the setup user'
    [ -f "$github_key" ] && [ ! -L "$github_key" ] || die "missing public key: $github_key"
    [ -n "$(find "$github_key" -prune -user "$setup_uid")" ] || die "$github_key is not owned by $setup_user"

    if [ "$(id -u)" -ne 0 ] && [ "$(id -u)" -ne "$setup_uid" ]; then
        [ -z "${GH_TOKEN:-}" ] || die "GH_TOKEN is set but the key upload must run as $setup_user; run setup.sh from that account"
        say "GitHub login and key upload must run as $setup_user; run setup.sh from that account"
        return 0
    fi

    if [ -n "${GH_TOKEN:-}" ]; then
        as_setup_user "'$gh' auth status --hostname github.com" >/dev/null 2>&1 ||
            die 'GitHub rejected GH_TOKEN'
    else
        github_login || return 0
    fi

    as_setup_user "'$gh' ssh-key add \$HOME/.ssh/github.pub --title \"\$(hostname) Alpine\" --type authentication" ||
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
    resolve_user
    resolve_mode
    resolve_skips
    say "installing Alpine edge on $disk (XFS root, reflinks)"
    if [ -n "${SETUP_ALPINE_FILE:-}" ]; then
        as_root env \
            ROOTFS=xfs \
            MKFS_OPTS_ROOT='-m reflink=1' \
            APKREPOSOPTS="$mirror/edge/main $mirror/edge/community" \
            DISKOPTS="-m sys -k stable $disk" \
            ERASE_DISKS="$disk" \
            setup-alpine -f "$SETUP_ALPINE_FILE" </dev/tty || die 'setup-alpine failed'
    else
        as_root env \
            ROOTFS=xfs \
            MKFS_OPTS_ROOT='-m reflink=1' \
            APKREPOSOPTS="$mirror/edge/main $mirror/edge/community" \
            DISKOPTS="-m sys -k stable $disk" \
            ERASE_DISKS="$disk" \
            USEROPTS="-a -f $resolved_user $resolved_user" \
            setup-alpine </dev/tty || die 'setup-alpine failed'
    fi
    if ! live_continuation "$disk"; then
        die 'installation complete, but the usr checkout or continuation could not be installed; the installed system is bootable: reboot, log in and run setup.sh by hand'
    fi
}

## setup-alpine creates the user locked, and provisioning refuses a locked user.
## A control plane takes SSH keys only; every other mode needs a password.
set_user_password() {
    [ "$(awk -F: -v u="$resolved_user" '$1 == u { print substr($2, 1, 1) }' "$1/etc/shadow")" = '!' ] || return 0
    if [ "$resolved_mode" = control-plane ]; then
        printf '%s:*\n' "$resolved_user" | chroot "$1" chpasswd -e
        return
    fi
    say "choose a password for $resolved_user"
    for _ in 1 2 3; do
        if chroot "$1" passwd "$resolved_user" </dev/tty; then return 0; fi
    done
    return 1
}

## Mount the installed system, place the usr checkout in the user's home, record
## the installed boundary and its service there, then restart.
live_continuation() {
    disk=$1
    mnt=/run/usr-setup-target
    root_part=$(live_partition "$disk" 3)
    boot_part=$(live_partition "$disk" 1)
    live_repositories || return 1
    command -v git >/dev/null 2>&1 || as_root apk add --quiet git || return 1
    unmount_live_target "$mnt"
    [ ! -e "$mnt" ] || return 1
    mkdir -p "$mnt" || return 1
    chmod 700 "$mnt" || return 1
    mount -t xfs "$root_part" "$mnt" || { unmount_live_target "$mnt"; say "could not mount the new root at $mnt"; return 1; }
    if [ -d /sys/firmware/efi ]; then
        mkdir -p "$mnt/boot/efi" || { unmount_live_target "$mnt"; say "could not create the EFI directory on the new root"; return 1; }
        mount -t vfat "$boot_part" "$mnt/boot/efi" || { unmount_live_target "$mnt"; say "could not mount $boot_part at $mnt/boot/efi"; return 1; }
    else
        mkdir -p "$mnt/boot" || { unmount_live_target "$mnt"; say "could not create /boot on the new root"; return 1; }
        mount -t ext4 "$boot_part" "$mnt/boot" || { unmount_live_target "$mnt"; say "could not mount $boot_part at $mnt/boot"; return 1; }
    fi
    entry=$(awk -F: -v u="$resolved_user" '$1 == u { print $3 ":" $4 ":" $6; exit }' "$mnt/etc/passwd" 2>/dev/null) || entry=
    if [ -z "$entry" ]; then
        unmount_live_target "$mnt"
        say "the installed system has no user $resolved_user"
        return 1
    fi
    uid=${entry%%:*}
    rest=${entry#*:}
    gid=${rest%%:*}
    home=${rest#*:}
    if [ ! -d "$mnt$home" ]; then
        unmount_live_target "$mnt"
        say "the home directory $home of $resolved_user is missing in the new system"
        return 1
    fi
    if ! set_user_password "$mnt"; then
        unmount_live_target "$mnt"
        say "$resolved_user has no usable password in the new system"
        return 1
    fi
    checkout_home="$home/usr"
    target="$mnt$checkout_home"
    if [ -e "$target" ]; then
        unmount_live_target "$mnt"
        say "$checkout_home already exists in the new system"
        return 1
    fi
    if ! git clone --quiet "${USR_URL:-$usr_url}" "$target"; then
        unmount_live_target "$mnt"
        say "could not clone ${USR_URL:-$usr_url} to $checkout_home"
        return 1
    fi
    if ! git -C "$target" remote set-url origin "$usr_url"; then
        unmount_live_target "$mnt"
        say "could not set the origin of $checkout_home to $usr_url"
        return 1
    fi
    if ! chown -R "$uid:$gid" "$target"; then
        unmount_live_target "$mnt"
        say "could not give $resolved_user ownership of $checkout_home"
        return 1
    fi
    if ! revision=$(git -c "safe.directory=$target" -C "$target" rev-parse HEAD); then
        unmount_live_target "$mnt"
        say "could not read the revision of $checkout_home"
        return 1
    fi
    warn_credentials
    if as_root env \
        USER_NAME="$resolved_user" \
        INSTALL_MODE="$resolved_mode" \
        SETUP_SKIP="${resolved_skip:-}" \
        SETUP_CHECKOUT="$checkout_home" \
        SETUP_REVISION="$revision" \
        SETUP_CREDENTIALS_NOTED="${SETUP_CREDENTIALS_NOTED:-}" \
        sh "$target/host/alpine/continue.sh" next installed "$mnt"; then
        return 0
    fi
    unmount_live_target "$mnt"
    say "continue.sh could not record the installed boundary"
    return 1
}

edge_repositories() {
    # Edge's VERSION_ID names the next release (3.25.0) right after a stable release, so the repositories decide.
    awk '{ sub(/#.*/, "") } NF { n++; if ($1 !~ /\/edge\/(main|community)\/*$/) other = 1 }
         END { exit !(n && !other) }' /etc/apk/repositories 2>/dev/null
}

## Earlier versions of ensure_edge wrote the edge repositories first, so a stopped
## upgrade left them behind. Edge never carries a patch release such as 3.24.2. On a
## host that was never provisioned, linux-lts shows an upgrade stopped before the
## kernel; a provisioned server may keep linux-lts by choice.
edge_unfinished() {
    case ${os_version:-} in
    *[!0-9.]* | '' | *.0) ;;
    *.*.*) return 0 ;;
    esac
    [ -z "$(installed_mode 2>/dev/null || true)" ] && apk info -e linux-lts >/dev/null 2>&1
}

## Upgrade a stable install to edge. /etc/apk/repositories changes last, because it
## records that the upgrade is done: a run stopped before that is repeated whole.
ensure_edge() {
    if ! edge_repositories; then
        resumed=false
        say "converting Alpine ${os_version:-unknown} to edge; this upgrades every package"
    elif edge_unfinished; then
        resumed=true
        say "an earlier upgrade of Alpine ${os_version:-unknown} to edge did not finish; repeating it"
    else
        return 0
    fi
    as_root sh -ec '
        edge=/etc/apk/repositories.setup-edge
        if [ "$1" = true ]; then
            cat /etc/apk/repositories >"$edge"
        else
            printf "%s\n" \
                https://dl-cdn.alpinelinux.org/alpine/edge/main \
                https://dl-cdn.alpinelinux.org/alpine/edge/community \
                >"$edge"
        fi
        chmod 644 "$edge"
        apk --repositories-file "$edge" update --quiet
        apk --repositories-file "$edge" upgrade --available --interactive=no
        if apk info -e linux-lts >/dev/null 2>&1; then
            apk --repositories-file "$edge" add --interactive=no linux-stable
            apk --repositories-file "$edge" del --interactive=no linux-lts
        fi
        # GRUB reads XFS without its log, and init now runs from replaced files, so
        # the shutdown cannot make the root read-only and write the log back. GRUB
        # would start the old kernel. Freezing the root empties the log.
        apk --repositories-file "$edge" add --interactive=no --quiet --virtual .setup-fsfreeze util-linux-misc
        fsfreeze -f /; fsfreeze -u /
        apk --repositories-file "$edge" del --interactive=no --quiet .setup-fsfreeze
        mv "$edge" /etc/apk/repositories
    ' sh "$resumed" || die 'the upgrade to edge stopped; run setup.sh again to repeat it'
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
        checkout_user=${resolved_user:-${USER_NAME:-josh}}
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
    if [ "${SETUP_CONTINUING:-}" != 1 ]; then
        checkout_git "cd '$dest' && git pull --ff-only" || die "could not update $dest; pull it by hand"
    fi
}

checkout_revision() {
    checkout_git "cd '$dest' && git rev-parse HEAD" || die "could not read the revision of $dest"
}

## Provisioning would refuse an account that cannot log in, but only after the restarts and conversions before it.
check_account() {
    [ "${SETUP_CONTINUING:-}" != 1 ] || return 0
    as_root env USER_NAME="$resolved_user" INSTALL_MODE="$resolved_mode" sh "$dest/host/alpine/continue.sh" check </dev/null ||
        die 'nothing was converted'
}

next_boundary() {
    phase=$1
    root=${2:-/}
    if [ "${SETUP_CONTINUING:-}" = 1 ] && [ "${SETUP_CONTINUING_PHASE:-}" = "$phase" ]; then
        die "the $phase boundary already ran before this restart; not restarting into it again"
    fi
    revision=${SETUP_REVISION:-}
    [ -n "$revision" ] || revision=$(checkout_revision)
    warn_credentials
    as_root env \
        USER_NAME="$resolved_user" \
        INSTALL_MODE="$resolved_mode" \
        SETUP_SKIP="${resolved_skip:-}" \
        SETUP_CHECKOUT="$dest" \
        SETUP_REVISION="$revision" \
        SETUP_CREDENTIALS_NOTED="${SETUP_CREDENTIALS_NOTED:-}" \
        sh "$dest/host/alpine/continue.sh" next "$phase" "$root"
}

setup_alpine() {
    resolve_user
    resolve_mode
    resolve_skips
    require_xfs_root
    if [ "$converting" = true ]; then
        if [ "${SETUP_CONTINUING:-}" = 1 ] && [ "${SETUP_CONTINUING_PHASE:-}" = converted ]; then
            die 'the converted boundary already ran before this restart; not restarting into it again'
        fi
        ensure_checkout
        check_account
        revision=$(checkout_revision)
        warn_credentials
        as_root env \
            USER_NAME="$resolved_user" \
            INSTALL_MODE="$resolved_mode" \
            SETUP_SKIP="${resolved_skip:-}" \
            SETUP_CHECKOUT="$dest" \
            SETUP_REVISION="$revision" \
            SETUP_CREDENTIALS_NOTED="${SETUP_CREDENTIALS_NOTED:-}" \
            sh "$dest/host/alpine/xfs-root.sh" stage </dev/null || die 'the root was not converted'
        return 0
    fi
    ensure_checkout
    check_account
    ensure_edge
    if [ "$converted" = true ]; then
        next_boundary edge /
        return 0
    fi

    as_root sh "$dest/host/alpine/xfs-root.sh" finish </dev/null || die 'could not finish the conversion to XFS'

    say 'provisioning Alpine'
    if [ -z "${TS_AUTHKEY:-}" ] && [ -t 2 ] && ! in_skip tailscale; then
        say 'if Tailscale needs authorization, open the device URL printed during provisioning'
    fi
    set --
    if [ "$pass_user" = true ]; then set -- "$@" "USER_NAME=$resolved_user"; fi
    if [ "$pass_mode" = true ]; then set -- "$@" "INSTALL_MODE=$resolved_mode"; fi
    set -- "$@" "SETUP_SKIP=${resolved_skip:-}"
    if [ -n "${TS_AUTHKEY:-}" ]; then
        printf '%s\n' "$TS_AUTHKEY" | as_root env "$@" sh -c 'IFS= read -r TS_AUTHKEY; export TS_AUTHKEY; exec sh "$1" </dev/null' sh "$dest/host/alpine/install.sh"
    else
        as_root env "$@" sh "$dest/host/alpine/install.sh" </dev/null
    fi
    if [ "${resolved_mode:-server}" != control-plane ] && ! in_skip github; then
        setup_github_ssh_key
    fi
}

case $os_id in
alpine)
    if [ -n "${SETUP_SKIP+x}" ]; then setup_skip_steps "$SETUP_SKIP" >/dev/null || exit 1; fi
    case "${INSTALL_MODE:-}" in
    '' | server | desktop | control-plane) ;;
    *) die "INSTALL_MODE must be server, desktop or control-plane, not $INSTALL_MODE" ;;
    esac
    if [ "$(rootfs_type)" = tmpfs ]; then
        setup_from_live_iso
    else
        setup_alpine
    fi
    ;;
*) die "unsupported distribution $os_id; this bootstrap supports only Alpine Linux" ;;
esac
