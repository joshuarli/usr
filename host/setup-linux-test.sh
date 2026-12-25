#!/bin/sh
set -eu

root=$(cd "$(dirname "$0")" && pwd)

path_line=$(awk '/^PATH=/ { print; exit }' "$root/setup-linux")
[ -n "$path_line" ] || { printf 'setup-linux: PATH is not set\n' >&2; exit 1; }
case $path_line in
    *'$'*) printf 'setup-linux: PATH must be hermetic, got: %s\n' "$path_line" >&2; exit 1 ;;
esac

# Run a copy whose /etc, /sys and PATH are fakes, on any host.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' 0
fakes=$scratch/bin
mkdir -p "$fakes" "$scratch/host/dns" "$scratch/etc/unbound" "$scratch/sys/class/net/eth0"
cp "$root/dns/unbound.conf" "$root/dns/resolv.conf" "$scratch/host/dns/"
awk -v fakes="$fakes" -v scratch="$scratch" '
    /^PATH=/ { print "PATH=" fakes ":/usr/bin:/bin"; next }
    { gsub("/etc/", scratch "/etc/"); gsub("/sys/", scratch "/sys/"); print }
' "$root/setup-linux" > "$scratch/host/setup-linux"
printf 'ID=alpine\n' > "$scratch/etc/os-release"
printf 'unbound:x:100:101:unbound:/etc/unbound:/sbin/nologin\n' > "$scratch/etc/passwd"
fake() { printf '#!/bin/sh\n%s\n' "$2" > "$fakes/$1"; chmod 755 "$fakes/$1"; }
for name in apk rc-service rc-update curl zipinfo sleep; do fake "$name" 'exit 0'; done
# shellcheck disable=SC2016
{
    fake uname 'echo Linux'
    fake id 'if [ "$#" -eq 1 ]; then echo 1000; else echo 100; fi'
    fake doas 'exec "$@"'
    fake lsattr 'echo "-------- $2"'
    fake install 'while [ "$#" -gt 2 ]; do shift; done; cp "$1" "$2"'
    fake unbound-checkconf 'case "$*" in "-o username"*) echo unbound ;; esac'
}
fake nslookup "echo asked >> '$scratch/asked'; exit \"\$(cat '$scratch/nslookup')\""
fake ip "case \$1 in -4) cat '$scratch/route' ;; *) exit 1 ;; esac"

# dns_case NAME CONFIG(same|changed) ROUTE(yes|no) CARRIER NSLOOKUP_STATUS WANTED(ok|fail) ASKED(yes|no)
dns_case() {
    if [ "$2" = same ]; then cp "$root/dns/unbound.conf" "$scratch/etc/unbound/unbound.conf"; else echo old > "$scratch/etc/unbound/unbound.conf"; fi
    if [ "$3" = yes ]; then echo 'default via 10.0.2.2 dev eth0 metric 202' > "$scratch/route"; else : > "$scratch/route"; fi
    printf '%s\n' "$4" > "$scratch/sys/class/net/eth0/carrier"
    printf '%s\n' "$5" > "$scratch/nslookup"
    rm -f "$scratch/asked"
    got=ok
    sh "$scratch/host/setup-linux" > "$scratch/out" 2>&1 || got=fail
    asked=no
    [ ! -e "$scratch/asked" ] || asked=yes
    said=$(grep -c 'This host is offline; DNS was not checked' "$scratch/out" || :)
    if [ "$asked" = yes ]; then want_said=0; else want_said=1; fi
    if [ "$got" != "$6" ] || [ "$asked" != "$7" ] || [ "$said" != "$want_said" ]; then
        printf 'setup-linux: %s: ended with %s, asked DNS: %s\n' "$1" "$got" "$asked" >&2
        cat "$scratch/out" >&2
        exit 1
    fi
}
dns_case 'online and resolving' same yes 1 0 ok yes
dns_case 'online with a broken resolver' same yes 1 1 fail yes
dns_case 'no default route' same no 1 1 ok no
dns_case 'an unplugged link' same yes 0 1 ok no
dns_case 'offline with a new configuration' changed no 1 1 fail yes

os_id=$(awk -F= '$1 == "ID" { gsub(/^"/, "", $2); gsub(/"$/, "", $2); print $2; exit }' /etc/os-release 2>/dev/null || :)
if [ "$(uname -s)" != Linux ] || [ "$os_id" != alpine ]; then
    printf 'setup-linux-test: skipped apk resolution outside Alpine Linux\n'
    exit 0
fi

expected=
for candidate in /usr/local/sbin/apk /usr/local/bin/apk /usr/sbin/apk /usr/bin/apk /sbin/apk /bin/apk; do
    if [ -x "$candidate" ]; then
        expected=$candidate
        break
    fi
done
[ -n "$expected" ] || { printf 'setup-linux: apk is unavailable\n' >&2; exit 1; }

# shellcheck disable=SC2123
PATH=/nonexistent
export PATH
eval "$path_line"
actual=$(command -v apk)
[ "$actual" = "$expected" ] || {
    printf 'setup-linux: expected %s with restricted PATH, got %s\n' "$expected" "${actual:-nothing}" >&2
    exit 1
}
