#!/bin/sh
# Bootstrap: buildlib-run needs curl to fetch the pinned Python and buildlib, so install it before handing off.
set -eu
cd "$(dirname "$0")"
die() { printf 'home: %s\n' "$*" >&2; exit 1; }
[ "$(id -u)" -eq 0 ] || die 'run as root, for example: doas sh usr/host/alpine/install.sh'
grep -qsx 'ID=alpine' /etc/os-release || die 'this provisioner supports only Alpine Linux'
command -v git >/dev/null || die 'git is required: apk add git'
if ! command -v curl >/dev/null; then
	apk add --quiet curl || die 'could not install curl; check networking and /etc/apk/repositories'
fi
exec sh ../../bootstrap/buildlib-run -- -P -s -B provision.py apply
