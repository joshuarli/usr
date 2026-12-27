#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
. build/fetch.sh
version=0.9
sha=5c2b4394af3a69e9e631dd4d2fe1ad28cceac6a51092af37717efc2bb3939e9d
source=https://mirror.17166969.xyz/current/dwl-$version.tar.xz
packages='make pkgconf patch wayland-dev wayland-protocols libinput-dev libxkbcommon-dev wlroots0.20-dev'
build_inputs=$(mktemp)
trap 'rm -f "$build_inputs"' 0
trap 'rm -f "$build_inputs" || :; trap - HUP; kill -s HUP "$$"' HUP
trap 'rm -f "$build_inputs" || :; trap - INT; kill -s INT "$$"' INT
trap 'rm -f "$build_inputs" || :; trap - TERM; kill -s TERM "$$"' TERM
trap 'rm -f "$build_inputs" || :; trap - QUIT; kill -s QUIT "$$"' QUIT
cat build/dwl.sh config/dwl.h config/dwl-relative-tags.patch > "$build_inputs"
digest=$(sha256sum < "$build_inputs")
build_id=$(printf '%s\n' "$digest" | cut -c1-12)
rm -f "$build_inputs"
trap - 0 HUP INT TERM QUIT
build_version=$version-home.$build_id
target=/usr/local/bin/dwl

case ${1:-} in
	--version) printf 'dwl %s\n' "$build_version"; exit 0 ;;
	--packages)
		# shellcheck disable=SC2086
		printf '%s\n' $packages
		exit 0 ;;
	--urls) printf '%s\n' "$source"; exit 0 ;;
	'') ;;
	*) echo "usage: $0 [--version|--packages|--urls]" >&2; exit 2 ;;
esac

if [ -x "$target" ] && [ "$("$target" -v 2>&1)" = "dwl $build_version" ]; then
	echo "home: $target is current ($build_version)"
	exit 0
fi

# shellcheck disable=SC2086
apk add --quiet --virtual .home-dwl-build $packages
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"; apk del --quiet .home-dwl-build' EXIT HUP INT TERM
fetch "$source" "$tmp/dwl.tar.xz"
printf '%s  %s\n' "$sha" "$tmp/dwl.tar.xz" | sha256sum -c -s - || {
	echo "home: dwl $version source does not match the pinned SHA-256" >&2
	exit 1
}
mkdir "$tmp/dwl"
tar -xJf "$tmp/dwl.tar.xz" -C "$tmp/dwl"
patch -s -p1 -d "$tmp/dwl" < config/dwl-relative-tags.patch
cp config/dwl.h "$tmp/dwl/config.h"
make -s -C "$tmp/dwl" CC=clang CFLAGS='-O2 -std=gnu23' VERSION="$build_version"
install -o root -g root -m 0755 "$tmp/dwl/dwl" "$target"
echo "home: installed $target ($build_version)"
