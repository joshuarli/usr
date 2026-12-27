#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd)
scratch=${TMPDIR:-$root/.work/tmp}
mkdir -p "$scratch"
work=$(mktemp -d "$scratch/xsh-run-test.XXXXXXXX")
trap 'rm -rf "$work"' 0
shell=${TEST_SHELL:-sh}
mkdir "$work/bin" "$work/cache"
# Each tool the launcher could start logs its name to SPAWN_LOG, then runs the real one.
orig_path=$PATH
spawn_shim() {
    if [ "${TEST_BUSYBOX_TOOLS:-0}" = 1 ] && { [ "$1" = ls ] || [ "$1" = find ]; }; then
        tool="busybox $1"
    else
        tool=$(PATH=$orig_path; command -v "$1") || return 0
    fi
    printf '%s\n' '#!/bin/sh' "printf '%s\\n' $1 >> \"\$SPAWN_LOG\"" "PATH='$orig_path' exec $tool \"\$@\"" > "$work/bin/$1"
    chmod 700 "$work/bin/$1"
}
for tool in ls find cmp id mkdir wc stat mktemp; do spawn_shim "$tool"; done
spawn_shim ls
real_ls=$tool
SPAWN_LOG=$work/spawns
export SPAWN_LOG
: > "$SPAWN_LOG"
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
target=x86_64-unknown-linux-musl
run() {
    case "$shell" in
        'busybox sh') set -- busybox sh ;;
        'bash --posix') set -- bash --posix ;;
        *) set -- "$shell" ;;
    esac
    "$@" "$root/bootstrap/xsh-run" "$target" "$work/lock" ignored
}
count() { value=$(wc -c < "$HASH_LOG"); printf '%s\n' "$((value + 0))"; }
run
[ -f "$stamp" ] && [ "$(count)" = 2 ]
run
[ "$(count)" = 2 ]
# A warm launch hashes nothing and starts one process: ls.
warm_spawns() {
    : > "$SPAWN_LOG"
    run
    { read -r first && ! read -r _; } < "$SPAWN_LOG" && [ "$first" = ls ]
}
warm_spawns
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
touch -t 202001010000 "$product"
rm "$stamp"
run
printf malformed > "$stamp"
run
[ "$(count)" = 9 ]
rm "$stamp"
ln -s "$work/original" "$stamp"
run
[ ! -L "$stamp" ] && [ "$(count)" = 10 ]
# The warm path takes the owner from test -O, not id, so hide the stamp from it (a symlink is never
# trusted) to reach the full check, which asks id: a foreign uid must be refused there.
mv "$stamp" "$stamp.keep"
ln -s "$stamp.keep" "$stamp"
printf '%s\n' '#!/bin/sh' 'printf "999999999\n"' > "$work/bin/id"
chmod 700 "$work/bin/id"
if run 2>/dev/null; then exit 1; fi
[ "$(count)" = 10 ]
spawn_shim id
rm "$stamp"
mv "$stamp.keep" "$stamp"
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
# The warm path must still refuse or recheck each of these, one fresh runtime at a time.
fresh() {
    rm -f "$product" "$stamp"
    : > "$HASH_LOG"
    run
    [ -f "$stamp" ] && [ "$(count)" = 2 ]
    warm_spawns
}
write_lock() {
    printf '%s\n' "$@" > "$work/lock"
}
row() { printf 'x86_64-unknown-linux-musl https://example.com/xsh %s %s 0000000000000000000000000000000000000000' "$1" "$2"; }
other_digest=$(printf '%064d' 2)
foreign_digest=$(printf '%064d' 3)
good_lock=$(row "$size" "$digest")
# A cache or runtime another user or group could write is refused, and a listing that puts the
# cache, runtime and stamp under different owners is not trusted by the warm path (the full check
# runs instead, so the launch succeeds but starts more than one process).
fresh
chmod 1777 "$work/cache"
if run 2>/dev/null; then exit 1; fi
chmod 700 "$work/cache"
chmod 770 "$product"
if run 2>/dev/null; then exit 1; fi
chmod 700 "$product"
warm_spawns
for owned in dir stamp product; do
    printf '%s\n' '#!/bin/sh' "printf 'ls\\n' >> \"\$SPAWN_LOG\"" 'case "$1" in -ilnd) ;; *) exec '"$real_ls"' "$@" ;; esac' \
        "$real_ls"' "$@" | while read -r inode mode links owner rest; do' \
        '    case "$mode" in d*) kind=dir ;; *) case "$rest" in *.stamp) kind=stamp ;; *) kind=product ;; esac ;; esac' \
        "    [ \"\$kind\" != $owned ] || owner=999999999" \
        '    printf "%s %s %s %s %s\n" "$inode" "$mode" "$links" "$owner" "$rest"' 'done' > "$work/bin/ls"
    chmod 700 "$work/bin/ls"
    : > "$SPAWN_LOG"
    run
    if { read -r first && ! read -r _; } < "$SPAWN_LOG"; then exit 1; fi
    spawn_shim ls
    fresh
done
# A lock that disagrees with the cached runtime's size, or names a digest that is not cached.
fresh
write_lock "$(row "$((size + 1))" "$digest")"
if run 2>/dev/null; then exit 1; fi
write_lock "$(row "$size" "$other_digest")"
if run 2>/dev/null; then exit 1; fi
[ ! -e "$work/cache/$other_digest" ]
write_lock "$good_lock"
warm_spawns
# A runtime pinned for another target is not run in place of this one's.
write_lock "$good_lock" "aarch64-unknown-linux-musl https://example.com/xsh $size $foreign_digest 0000000000000000000000000000000000000000"
target=aarch64-unknown-linux-musl
if run 2>/dev/null; then exit 1; fi
target=riscv64-unknown-linux-musl
if run 2>/dev/null; then exit 1; fi
target=x86_64-unknown-linux-musl
[ ! -e "$work/cache/$foreign_digest" ]
warm_spawns
write_lock "$good_lock"
# A replaced file (new inode, same bytes, size and time) is hashed again and, being intact, run.
fresh
cp -p "$product" "$work/replacement"
mv -f "$work/replacement" "$product"
run
[ "$(count)" = 3 ]
warm_spawns
# A replaced file with other bytes of the same size and the same time is hashed and refused.
cp -p "$product" "$work/replacement"
printf X | dd of="$work/replacement" bs=1 seek=10 conv=notrunc 2>/dev/null
touch -t 200001010000 "$work/replacement"
mv -f "$work/replacement" "$product"
if run 2>/dev/null; then exit 1; fi
[ "$(count)" = 4 ]
# A runtime truncated or grown in place with its old time restored is refused.
fresh
dd if="$work/original" of="$product" bs=1 count=5 2>/dev/null
touch -t 200001010000 "$product"
if run 2>/dev/null; then exit 1; fi
fresh
printf x >> "$product"
touch -t 200001010000 "$product"
if run 2>/dev/null; then exit 1; fi
# A stamp that is not exactly what the runtime's own check would have written is not trusted.
tamper_stamp() {
    printf '%s\n' "$1" > "$work/stamp.new"
    mv -f "$work/stamp.new" "$stamp"
    before=$(count)
    run
    [ "$(count)" = "$((before + 1))" ]
    warm_spawns
}
fresh
read -r stamped_digest stamped_size stamped_rest < "$stamp"
tamper_stamp "$stamped_digest $stamped_size $stamped_rest
extra"
tamper_stamp "$other_digest $stamped_size $stamped_rest"
tamper_stamp "$stamped_digest $((stamped_size + 1)) $stamped_rest"
tamper_stamp "$stamped_digest $stamped_size 1$stamped_rest"
tamper_stamp "$stamped_digest $stamped_size $stamped_rest/"
tamper_stamp "$stamped_digest $stamped_size"
tamper_stamp ''
# An asset that is not a file never installs: exit 69 says that no runtime is there, 1 that one is broken.
expect_status() {
    wanted=$1
    got=0
    SYNC_XSH_ASSET=/dev/null run 2>/dev/null || got=$?
    [ "$got" = "$wanted" ] || { printf 'xsh-run without an asset: want exit %s, got %s\n' "$wanted" "$got" >&2; exit 1; }
}
fresh
expect_status 0
printf x >> "$product"
expect_status 1
rm -f "$product" "$stamp"
expect_status 69
ln -s "$work/original" "$product"
expect_status 1
rm "$product"
if [ "$(id -u)" != 0 ]; then
    chmod 000 "$work/cache"
    expect_status 1
    chmod 700 "$work/cache"
fi
kept=$SYNC_XSH_CACHE
SYNC_XSH_CACHE=$work/absent
expect_status 69
[ ! -e "$work/absent" ]
SYNC_XSH_CACHE=$kept
fresh
printf 'xsh-run stamp tests passed\n'

# Each asset prints its name and the SYNC_CPU it was given.
mkdir "$work/cpu"
cpu_asset() {
    printf '%s\n' '#!/bin/sh' "[ \"\${1:-}\" = --startup ] || printf '%s %s\\n' $1 \"\${SYNC_CPU-unset}\"" > "$work/cpu/$1"
    chmod 700 "$work/cpu/$1"
    cpu_size=$(wc -c < "$work/cpu/$1")
    cpu_sum=$(sha256sum < "$work/cpu/$1")
    cpu_digest=${cpu_sum%% *}
    row "$((cpu_size + 0))" "$cpu_digest" > "$work/cpu/$2"
}
cpu_asset standard runtime.lock
standard_digest=$cpu_digest
cpu_asset portable runtime-portable.lock
portable_digest=$cpu_digest
baseline='fpu vme de pse tsc msr pae mce cx8 apic sep cmov pat clflush mmx fxsr sse sse2 ht syscall nx lm'
printf 'processor\t: 0\nmodel name\t: P8600\nflags\t\t: %s\nvmx flags\t: avx avx2\n' "$baseline pni ssse3 cx16 sse4_1 xsave lahf_lm" > "$work/cpu/penryn"
modern="$baseline pni ssse3 cx16 sse4_1 sse4_2 popcnt lahf_lm avx avx2 bmi1 bmi2 f16c fma abm movbe xsave adx aes"
printf 'processor\t: 0\nflags\t\t: %s pclmulqdq\n' "$modern" > "$work/cpu/modern"
printf 'processor\t: 0\nflags\t\t: %s\n' "$modern" > "$work/cpu/no-pclmulqdq"
printf 'processor\t: 0\n' > "$work/cpu/flagless"
run_cpu() {
    case "$shell" in
        'busybox sh') set -- "$@" busybox sh ;;
        'bash --posix') set -- "$@" bash --posix ;;
        *) set -- "$@" "$shell" ;;
    esac
    asset=$1 cpuinfo=$2
    shift 2
    SYNC_XSH_CACHE=$work/cpu/cache SYNC_XSH_ASSET=$work/cpu/$asset SYNC_CPUINFO=${cpuinfo:+$work/cpu/$cpuinfo} SYNC_CPU=inherited \
        "$@" "$root/bootstrap/xsh-run" "$target" "$work/cpu/runtime.lock" ignored
}
expect_cpu() {
    said=$(run_cpu "$1" "$2")
    [ "$said" = "$3" ] || { printf 'xsh-run with CPU %s: want %s, got %s\n' "${2:-of this host}" "$3" "$said" >&2; exit 1; }
}
refuse_cpu() {
    if run_cpu "$1" "$2" > /dev/null 2> "$work/cpu/refusal"; then
        printf 'xsh-run with CPU %s was not refused\n' "$2" >&2
        exit 1
    fi
    refusal=$(cat "$work/cpu/refusal")
    case "$refusal" in *"$3"*) ;; *) printf 'want %s, got %s\n' "$3" "$refusal" >&2; exit 1 ;; esac
}
one_ls() {
    : > "$SPAWN_LOG"
    expect_cpu "$@"
    { read -r first && ! read -r _; } < "$SPAWN_LOG" && [ "$first" = ls ]
}
expect_cpu standard modern 'standard unset'
[ ! -e "$work/cpu/cache/$portable_digest" ]
one_ls standard '' 'standard unset'
one_ls standard modern 'standard unset'
# The standard runtime cached above does not stop a CPU that cannot run it from getting the other.
expect_cpu portable penryn 'portable portable'
one_ls portable penryn 'portable portable'
expect_cpu portable no-pclmulqdq 'portable portable'
one_ls standard '' 'standard unset'
refuse_cpu portable flagless 'no CPU flags in SYNC_CPUINFO'
refuse_cpu portable absent 'no CPU flags in SYNC_CPUINFO'
printf x >> "$work/cpu/cache/$portable_digest"
refuse_cpu portable penryn 'corrupt cached runtime'
rm "$work/cpu/cache/$portable_digest"
refuse_cpu standard penryn 'runtime size or SHA-256 mismatch'
[ ! -e "$work/cpu/cache/$portable_digest" ] && [ -e "$work/cpu/cache/$standard_digest" ]
mv "$work/cpu/runtime-portable.lock" "$work/cpu/kept"
refuse_cpu portable penryn 'this CPU lacks popcnt sse4_2 avx avx2 bmi1 bmi2 f16c fma abm movbe adx aes pclmulqdq, which the standard runtime needs'
refuse_cpu portable no-pclmulqdq "this CPU lacks pclmulqdq, which the standard runtime needs, and there is no $work/cpu/runtime-portable.lock"
expect_cpu standard modern 'standard unset'
mv "$work/cpu/kept" "$work/cpu/runtime-portable.lock"
printf 'aarch64-unknown-linux-musl https://example.com/xsh 1 %s %040d\n' "$portable_digest" 0 > "$work/cpu/runtime-portable.lock"
refuse_cpu portable penryn 'no runtime pinned for x86_64-unknown-linux-musl'
printf 'xsh-run CPU tests passed\n'

# Forge routing for the pinned runtime fetch: GH_HOST rewrites owned github.com URLs
# and selects the enterprise token, while GitHub defaults and third parties stay unchanged.
mkdir -p "$work/forge-bin"
printf '#!/bin/sh\nexit 0\n' > "$work/forge-asset"
chmod 700 "$work/forge-asset"
forge_size=$(wc -c < "$work/forge-asset")
forge_size=$((forge_size + 0))
forge_digest=$(sha256sum < "$work/forge-asset")
forge_digest=${forge_digest%% *}
printf 'x86_64-unknown-linux-musl https://github.com/laputa-systems/xsh/releases/download/release-test/xsh-test %s %s 0000000000000000000000000000000000000000\n' "$forge_size" "$forge_digest" > "$work/forge.lock"
printf '%s\n' '#!/bin/sh' 'out=' 'url=' 'header=' 'while [ "$#" -gt 0 ]; do' '  case "$1" in' '    --output|-o) out=$2; shift 2 ;;' '    --header|-H) header=$2; shift 2 ;;' '    --connect-timeout|--retry|--speed-limit|--speed-time|--proto|--proto-redir|--max-filesize) shift 2 ;;' '    -*) shift ;;' '    *) url=$1; shift ;;' '  esac' 'done' 'printf "url=%s\nheader=%s\n" "$url" "${header-}" >> "$CURL_LOG"' 'cp "$FORGE_ASSET" "$out"' > "$work/forge-bin/curl"
chmod 700 "$work/forge-bin/curl"
run_forge() {
    case "$shell" in
        'busybox sh') set -- busybox sh ;;
        'bash --posix') set -- bash --posix ;;
        *) set -- "$shell" ;;
    esac
    "$@" "$root/bootstrap/xsh-run" "$target" "$work/forge.lock" ignored
}
forge_log=$work/forge-curl.log
(
    unset SYNC_XSH_ASSET GH_HOST GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GITHUB_TOKEN GH_TOKEN
    SYNC_XSH_CACHE=$work/cache-forge CURL_LOG=$forge_log FORGE_ASSET=$work/forge-asset
    PATH=$work/forge-bin:$PATH
    export SYNC_XSH_CACHE CURL_LOG FORGE_ASSET PATH
    GH_HOST=Forge.Example
    GH_ENTERPRISE_TOKEN='forge-tok'
    GITHUB_TOKEN='gh-tok'
    export GH_HOST GH_ENTERPRISE_TOKEN GITHUB_TOKEN
    run_forge
)
[ "$(tr '\n' '|' < "$forge_log")" = "url=https://forge.example/laputa-systems/xsh/releases/download/release-test/xsh-test|header=Authorization: Bearer forge-tok|" ] || {
    printf 'xsh-run forge fetch did not route to the forge with its token\n' >&2
    cat "$forge_log" >&2
    exit 1
}
github_log=$work/github-curl.log
for gh in '' github.com; do
    : > "$github_log"
    (
        unset SYNC_XSH_ASSET GH_HOST GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GITHUB_TOKEN GH_TOKEN
        SYNC_XSH_CACHE=$work/cache-github CURL_LOG=$github_log FORGE_ASSET=$work/forge-asset
        PATH=$work/forge-bin:$PATH
        export SYNC_XSH_CACHE CURL_LOG FORGE_ASSET PATH
        GH_HOST=$gh
        GH_ENTERPRISE_TOKEN='forge-tok'
        GITHUB_TOKEN='gh-tok'
        export GH_HOST GH_ENTERPRISE_TOKEN GITHUB_TOKEN
        run_forge
    )
    [ "$(tr '\n' '|' < "$github_log")" = "url=https://github.com/laputa-systems/xsh/releases/download/release-test/xsh-test|header=|" ] || {
        printf 'xsh-run github fetch did not stay unauthenticated on github.com for GH_HOST=%s\n' "$gh" >&2
        cat "$github_log" >&2
        exit 1
    }
    rm -rf "$work/cache-github"
done
fallback_log=$work/fallback-curl.log
(
    unset SYNC_XSH_ASSET GH_HOST GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GITHUB_TOKEN GH_TOKEN
    SYNC_XSH_CACHE=$work/cache-fallback CURL_LOG=$fallback_log FORGE_ASSET=$work/forge-asset
    PATH=$work/forge-bin:$PATH
    export SYNC_XSH_CACHE CURL_LOG FORGE_ASSET PATH
    GH_HOST=forge.example
    GITHUB_ENTERPRISE_TOKEN='fallback-tok'
    GITHUB_TOKEN='gh-tok'
    export GH_HOST GITHUB_ENTERPRISE_TOKEN GITHUB_TOKEN
    run_forge
)
[ "$(tr '\n' '|' < "$fallback_log")" = "url=https://forge.example/laputa-systems/xsh/releases/download/release-test/xsh-test|header=Authorization: Bearer fallback-tok|" ] || {
    printf 'xsh-run forge fetch did not use GITHUB_ENTERPRISE_TOKEN as fallback\n' >&2
    exit 1
}
bad_log=$work/bad-curl.log
if (
    unset SYNC_XSH_ASSET GH_HOST GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GITHUB_TOKEN GH_TOKEN
    SYNC_XSH_CACHE=$work/cache-bad CURL_LOG=$bad_log FORGE_ASSET=$work/forge-asset
    PATH=$work/forge-bin:$PATH
    export SYNC_XSH_CACHE CURL_LOG FORGE_ASSET PATH
    GH_HOST=forge.example/x
    export GH_HOST
    run_forge
) 2>/dev/null; then
    printf 'xsh-run accepted an invalid GH_HOST\n' >&2
    exit 1
fi
[ ! -e "$bad_log" ] || {
    printf 'xsh-run fetched despite an invalid GH_HOST\n' >&2
    exit 1
}
printf 'xsh-run forge tests passed\n'

# A download that is stopped, as a hook with a short limit does, goes on where it was instead of starting over.
mkdir "$work/slow-bin"
cat > "$work/slow-bin/curl" <<'CURL'
#!/bin/sh
out='' resume=''
while [ "$#" -gt 0 ]; do
    case "$1" in
        --output) out=$2; shift 2 ;;
        --continue-at) resume=yes; shift 2 ;;
        --connect-timeout|--retry|--speed-limit|--speed-time|--proto|--proto-redir|--max-filesize) shift 2 ;;
        *) shift ;;
    esac
done
[ -n "$resume" ] || : > "$out"
have=$(wc -c < "$out")
have=$((have + 0))
echo "$have" >> "$CURL_LOG"
[ -z "$resume" ] || [ -z "${NO_RANGES:-}" ] || exit 33
if [ -n "${STOP_AFTER:-}" ]; then
    tail -c "+$((have + 1))" "$FORGE_ASSET" | head -c "$STOP_AFTER" >> "$out"
    echo "$PPID" > "$READY.part"
    mv "$READY.part" "$READY"
    exec sleep 30
fi
tail -c "+$((have + 1))" "$FORGE_ASSET" >> "$out"
CURL
chmod 700 "$work/slow-bin/curl"
slow() (
    unset SYNC_XSH_ASSET GH_HOST
    SYNC_XSH_CACHE=$work/slow-cache CURL_LOG=$work/slow.log FORGE_ASSET=$work/forge-asset READY=$work/ready
    PATH=$work/slow-bin:$PATH
    export SYNC_XSH_CACHE CURL_LOG FORGE_ASSET READY PATH
    run_forge
)
stopped() {
    rm -f "$work/ready"
    STOP_AFTER=4 slow 2>/dev/null &
    waiting=0
    until [ -e "$work/ready" ]; do
        [ "$waiting" -lt 100 ] || { printf 'xsh-run did not start the download\n' >&2; exit 1; }
        waiting=$((waiting + 1))
        sleep 0.1
    done
    kill -TERM "$(cat "$work/ready")"
    wait "$!" || :
}
expect_starts() {
    [ "$(tr '\n' ' ' < "$work/slow.log")" = "$1" ] || {
        printf 'xsh-run downloads began at bytes %s, expected %s\n' "$(tr '\n' ' ' < "$work/slow.log")" "$1" >&2
        exit 1
    }
}
stopped
stopped
slow
expect_starts '0 4 8 '
[ "$(find "$work/slow-cache" -name '.xsh-*' | wc -l)" -eq 0 ] || {
    printf 'xsh-run left download files behind\n' >&2
    exit 1
}
rm -rf "$work/slow-cache" "$work/slow.log"
stopped
NO_RANGES=1 slow
expect_starts '0 4 0 '
printf 'xsh-run interrupted download tests passed\n'
