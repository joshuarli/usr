#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "$root/.work/tmp/xsh-run-test.XXXXXXXX")
trap 'rm -rf "$work"' 0
shell=${TEST_SHELL:-sh}
mkdir "$work/bin" "$work/cache"
if [ "${TEST_BUSYBOX_TOOLS:-0}" = 1 ]; then
    ln -s "$(command -v busybox)" "$work/bin/ls"
    ln -s "$(command -v busybox)" "$work/bin/find"
fi
printf '#!/bin/sh\nexit 0\n' > "$work/asset"
chmod 700 "$work/asset"
size=$(wc -c < "$work/asset")
size=$((size + 0))
digest=$(sha256sum < "$work/asset")
digest=${digest%% *}
printf 'x86_64-unknown-linux-musl https://example.com/xsh %s %s 0000000000000000000000000000000000000000\n' "$size" "$digest" > "$work/lock"
real_hash=$(command -v sha256sum)
printf '%s\n' '#!/bin/sh' "printf x >> \"\$HASH_LOG\"" "exec $real_hash \"\$@\"" > "$work/bin/sha256sum"
chmod 700 "$work/bin/sha256sum"
HASH_LOG=$work/hashes SYNC_XSH_CACHE=$work/cache SYNC_XSH_ASSET=$work/asset
export HASH_LOG SYNC_XSH_CACHE SYNC_XSH_ASSET
PATH=$work/bin:$PATH; export PATH
product=$work/cache/$digest
stamp=$product.stamp
run() {
    case "$shell" in
        'busybox sh') set -- busybox sh ;;
        'bash --posix') set -- bash --posix ;;
        *) set -- "$shell" ;;
    esac
    "$@" "$root/bootstrap/xsh-run" x86_64-unknown-linux-musl "$work/lock" ignored
}
count() { value=$(wc -c < "$HASH_LOG"); printf '%s\n' "$((value + 0))"; }
run
[ -f "$stamp" ] && [ "$(count)" = 2 ]
run
[ "$(count)" = 2 ]
touch -t 202001010000 "$stamp"
touch "$product"
run
[ "$(count)" = 3 ]
cp -p "$product" "$work/original"
printf X | dd of="$product" bs=1 seek=10 conv=notrunc 2>/dev/null
touch -t 202001010000 "$product"
if run 2>/dev/null; then exit 1; fi
[ "$(count)" = 4 ]
cp "$work/original" "$product"
touch -t 202001010000 "$product"
rm "$stamp"
run
cp -p "$product" "$work/original"
printf X | dd of="$product" bs=1 seek=10 conv=notrunc 2>/dev/null
touch -r "$work/original" "$product"
run 2>/dev/null || :
[ "$(count)" = 5 ]
cp "$work/original" "$product"
touch -t 202001010000 "$product"
rm "$stamp"
run
run
[ "$(count)" = 6 ]
touch -r "$product" "$stamp"
printf X | dd of="$product" bs=1 seek=10 conv=notrunc 2>/dev/null
touch -r "$stamp" "$product"
if run 2>/dev/null; then exit 1; fi
[ "$(count)" = 7 ]
cp "$work/original" "$product"
rm "$stamp"
run
printf malformed > "$stamp"
run
[ "$(count)" = 9 ]
rm "$stamp"
ln -s "$work/original" "$stamp"
run
[ ! -L "$stamp" ] && [ "$(count)" = 10 ]
printf '%s\n' '#!/bin/sh' 'printf "999999999\n"' > "$work/bin/id"
chmod 700 "$work/bin/id"
if run 2>/dev/null; then exit 1; fi
[ "$(count)" = 10 ]
rm "$work/bin/id"
chmod 777 "$product"
if run 2>/dev/null; then exit 1; fi
chmod 700 "$product"
chmod 1777 "$work/cache"
if run 2>/dev/null; then exit 1; fi
chmod 700 "$work/cache"
run
[ "$(count)" = 10 ]
rm "$product"
ln -s "$work/original" "$product"
if run 2>/dev/null; then exit 1; fi
rm "$product"
cp "$work/original" "$product"
printf x > "$product"
if run 2>/dev/null; then exit 1; fi
printf 'x86_64-unknown-linux-musl https://example.com/xsh %s %064d 0000000000000000000000000000000000000000\n' "$size" 1 > "$work/lock"
if SYNC_XSH_ASSET=$work/original run 2>/dev/null; then exit 1; fi
printf 'x86_64-unknown-linux-musl https://example.com/xsh %s %s 0000000000000000000000000000000000000000\n' "$size" "$digest" > "$work/lock"
cp "$work/original" "$product"
rm -f "$stamp"
chmod 500 "$work/cache"
run
[ ! -e "$stamp" ]
chmod 700 "$work/cache"
printf 'xsh-run stamp tests passed\n'
