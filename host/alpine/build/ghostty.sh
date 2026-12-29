#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
. build/fetch.sh

arch=${HOME_ARCH:-$(apk --print-arch)}
case $arch in
	x86_64 | aarch64) ;;
	*) echo "home: architecture $arch is not supported" >&2; exit 1 ;;
esac
asset=ghostty-custom-$arch-linux-musl.tar.xz
target=/usr/local/bin/ghostty-custom
tagdir=/usr/local/share/home
tagfile=$tagdir/ghostty-custom.tag
repo=https://github.com/joshuarli/ghostty
packages=ncurses

latest_tag() {
	feed=$(fetch "$repo/releases.atom") || return
	printf '%s\n' "$feed" | awk '
		/<entry>/ { in_entry = 1; updated = ""; tag = "" }
		in_entry && /<updated>/ {
			updated = $0
			sub(/^.*<updated>/, "", updated)
			sub(/<.*/, "", updated)
		}
		in_entry && /<link[^>]*releases\/tag\// {
			tag = $0
			sub(/^.*releases\/tag\//, "", tag)
			sub(/".*/, "", tag)
			if (index(tag, "release-") != 1) tag = ""
		}
		/\/entry>/ {
			if (updated > newest_updated && tag != "") {
				newest_updated = updated
				newest_tag = tag
			}
			in_entry = 0
		}
		END { print newest_tag }
	'
}

# The SHA-256 that a release's SHA256SUMS gives the asset.
asset_sha() {
	sums=$(fetch "$repo/releases/download/$1/SHA256SUMS") || {
		echo "home: SHA256SUMS download failed for $1" >&2
		return 1
	}
	sha=$(printf '%s\n' "$sums" | grep -F "  $asset" | awk '{ print $1 }')
	[ "${#sha}" -eq 64 ] || {
		echo "home: $asset is not available in $1" >&2
		return 1
	}
	printf '%s\n' "$sha"
}

case ${1:-} in
	--version)
		latest=$(latest_tag)
		[ -n "$latest" ] || { echo "home: no ghostty release found" >&2; exit 1; }
		printf '%s\n' "$latest"
		exit 0
		;;
	--packages) printf '%s\n' "$packages"; exit 0 ;;
	--urls)
		latest=$(latest_tag)
		[ -n "$latest" ] || { echo "home: no ghostty release found" >&2; exit 1; }
		asset_sha "$latest" >/dev/null || exit 1
		printf '%s\n' "$repo/releases.atom" "$repo/releases/download/$latest/SHA256SUMS" "$repo/releases/download/$latest/$asset"
		exit 0
		;;
	'') ;;
	*) echo "usage: $0 [--version|--packages|--urls]" >&2; exit 2 ;;
esac

tag=$(latest_tag)
[ -n "$tag" ] || { echo "home: no ghostty release found" >&2; exit 1; }

if [ -f "$tagfile" ] && [ "$(cat "$tagfile")" = "$tag" ] &&
	[ -x "$target" ] && [ -f "$target" ] && [ ! -L "$target" ] &&
	[ -f /usr/share/terminfo/x/xterm-ghostty ]; then
	if ldd "$target" 2>&1 | grep -q "not found"; then
		echo "home: $target has unresolved libraries" >&2
		exit 1
	elif "$target" --version >/dev/null 2>&1 &&
		"$target" +show-config >/dev/null 2>&1; then
		echo "home: $target is current ($tag)"
		exit 0
	fi
fi

sha=$(asset_sha "$tag") || exit 1

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"; apk del --quiet .home-ghostty-build 2>/dev/null || :' EXIT HUP INT TERM
fetch "$repo/releases/download/$tag/$asset" "$tmp/ghostty.txz" || {
	echo "home: $asset download failed" >&2
	exit 1
}
printf '%s  %s\n' "$sha" "$tmp/ghostty.txz" | sha256sum -c -s - || {
	echo "home: $asset does not match SHA256SUMS" >&2
	exit 1
}
contents=$(tar -tJf "$tmp/ghostty.txz") || {
	echo "home: $asset could not be listed" >&2
	exit 1
}
if [ "$(printf '%s\n' "$contents" | wc -l)" -ne 1 ] ||
	printf '%s\n' "$contents" | grep -Eq '(^/|(^|/)\.\.(/|$))'; then
	echo "home: $asset does not contain a single top-level binary" >&2
	exit 1
fi
tar -xJf "$tmp/ghostty.txz" -C "$tmp"
[ -f "$tmp/ghostty" ] && [ ! -L "$tmp/ghostty" ] || {
	echo "home: $asset is missing the ghostty binary" >&2
	exit 1
}

apk add --quiet --virtual .home-ghostty-build "$packages"
if ldd "$tmp/ghostty" 2>&1 | grep -q "not found"; then
	echo "home: ghostty has unresolved libraries" >&2
	exit 1
fi
"$tmp/ghostty" --version >/dev/null
"$tmp/ghostty" +show-config >/dev/null
mkdir "$tmp/home"
if [ "$tag" = release-4bdd99c4e85b10eb496437eb5bf67d8d7a44d1be ]; then
	# Remove this legacy export when the last release without +show-terminfo retires.
	ssh_shim=$tmp/ssh
	cat >"$ssh_shim" <<'EOF'
#!/bin/sh
if [ "$1" = -G ]; then
	printf 'user root\nhostname local\nport 22\n'
	exit 0
fi
for arg do last=$arg; done
exec /bin/sh -c "$last"
EOF
	chmod 0755 "$ssh_shim"
	HOME=$tmp/home "$tmp/ghostty" +ssh --terminfo=true --cache=false --ssh="$ssh_shim" localhost true </dev/null >/dev/null 2>&1
else
	"$tmp/ghostty" +show-terminfo >"$tmp/ghostty.info"
	tic -x -o "$tmp/home/.terminfo" "$tmp/ghostty.info"
fi
infocmp -x -A "$tmp/home/.terminfo" xterm-ghostty >/dev/null
cp -R "$tmp/home/.terminfo/." /usr/share/terminfo/
[ -f /usr/share/terminfo/x/xterm-ghostty ] || {
	echo "home: ghostty terminfo is missing after install" >&2
	exit 1
}
install -o root -g root -m 0755 "$tmp/ghostty" "$target"
echo "home: installed $target ($tag)"

mkdir -p "$tagdir"
printf '%s\n' "$tag" > "$tagfile.tmp"
install -o root -g root -m 0644 "$tagfile.tmp" "$tagfile"
rm -f "$tagfile.tmp"
