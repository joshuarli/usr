#!/bin/sh
# Bootstrap: xsh-run needs curl to fetch the pinned XSH runtime, so install it before handing off.
set -eu
cd "$(dirname "$0")"
die() { printf 'home: %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die 'run as root, for example: doas sh usr/host/alpine/install.sh'
grep -qsx 'ID=alpine' /etc/os-release || die 'this provisioner supports only Alpine Linux'
rootfs=$(awk '$2 == "/" { print $3; exit }' /proc/mounts 2>/dev/null)
[ "$rootfs" = xfs ] || die "root filesystem is not xfs (${rootfs:-unknown}); on a fresh ext4 install host/setup.sh can convert it; otherwise reinstall Alpine with an XFS root: ROOTFS=xfs MKFS_OPTS_ROOT='-m reflink=1' (see README)"
command -v git >/dev/null || die 'git is required: apk add git'
if ! command -v curl >/dev/null; then
	apk add --quiet curl || die 'could not install curl; check networking and /etc/apk/repositories'
fi
exec sh provision.sh apply
