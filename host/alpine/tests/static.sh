#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
tuning() {
	case "$(uname -sm)" in
		Darwin\ arm64) target=aarch64-apple-darwin ;;
		Linux\ x86_64) target=x86_64-unknown-linux-musl ;;
		Linux\ aarch64|Linux\ arm64) target=aarch64-unknown-linux-musl ;;
		*) printf 'static: no pinned XSH runtime for %s\n' "$(uname -sm)" >&2; return 2 ;;
	esac
	sh ../../bootstrap/xsh-run "$target" ../../bootstrap/xsh-runtime.lock tuning-test.xsh "$PWD"
}
if [ "${1:-}" = tuning ]; then
	tuning
	exit
fi
[ -s tools-server.txt ] || { echo 'static: tools-server.txt is missing or empty' >&2; exit 1; }
scripts='install.sh verify.sh provision.sh upgrade.sh build/dwl.sh build/fetch.sh build/ghostty.sh build/helium.sh config/volume config/home-session config/profile.sh config/profile-portable.sh config/terminal-portable config/sudo tests/static.sh tests/profile-test.sh tests/vm.sh tests/vm-x200.sh tests/lid-vm.sh tests/xfs-root-vm.sh tests/xfs-root-guest.sh tests/continue-vm.sh tests/continue-vm-guest.sh xfs-root.sh continue.sh xfs-init disk.sh vm/module.sh vm/offline-curl.sh vm/record.sh config/power-policy.start config/lid-close ../setup.sh'
services='services/home-runtime services/experimental-cgroup'
carried=services/ctrs

for script in $scripts $services $carried; do
	sh -n "$script"
	! command -v dash >/dev/null || dash -n "$script"
done
sh tests/profile-test.sh
tuning
sh provision.sh --test
sh upgrade.sh --test
sh xfs-root.sh --test
sh continue.sh --test
if command -v shellcheck >/dev/null; then
	for script in $scripts; do
		shellcheck -s sh -S warning "$script"
	done
	for script in $services; do
		shellcheck -s sh -S warning -e SC2034 "$script"
	done
	for script in $carried; do
		shellcheck -s sh -S warning -e SC2034 -e SC3043 "$script"
	done
else
	echo 'static: shellcheck not installed, skipped' >&2
fi

provided() {
	awk -v want="$1" -v min="$2" '
		function ok(version) { return min == "" || version + 0 >= min }
		/^P:/ { name = substr($0, 3) }
		/^V:/ { version = substr($0, 3) }
		/^p:/ {
			n = split(substr($0, 3), provides, " ")
			for (i = 1; i <= n; i++) {
				split(provides[i], pair, "=")
				if (pair[1] == want && ok(pair[2])) found = 1
			}
		}
		/^$/ { if (name == want && ok(version)) found = 1; name = version = "" }
		END { if (name == want && ok(version)) found = 1; exit !found }
	' "$3"
}

index=.work/tmp/apkindex-edge
for arch in x86_64 aarch64; do
	mkdir -p "$index"
	for repo in main community; do
		curl -fsS "https://dl-cdn.alpinelinux.org/alpine/edge/$repo/$arch/APKINDEX.tar.gz" | tar -xzOf - APKINDEX
		echo
	done > "$index/$arch"
	missing=$(cat packages.txt packages-portable.txt packages-desktop.txt packages-control-plane.txt "packages-$arch.txt" 2>/dev/null | sed -e 's/#.*//' -e '/^[[:space:]]*$/d' |
		while read -r package; do
			name=${package%%>=*}
			min=
			[ "$name" = "$package" ] || min=${package#*>=}
			provided "$name" "$min" "$index/$arch" || echo "$package"
		done)
	[ -z "$missing" ] || { printf 'static: not in Alpine edge %s: %s\n' "$arch" "$missing" >&2; exit 1; }
done
echo 'static: ok'
