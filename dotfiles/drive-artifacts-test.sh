#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd)
work_root="$repo_root/.work/tmp"
mkdir -p "$work_root"
test_root=$(mktemp -d "$work_root/drive-artifacts.XXXXXX")
trap 'rm -rf "$test_root"' 0
trap 'exit 1' HUP INT TERM

if ! command -v jaq >/dev/null 2>&1; then
    printf 'skip: jaq not on PATH\n'
    exit 0
fi

tool="$repo_root/dotfiles/base/.local/bin/drive-artifacts"
run() {
    HOME="$test_root/home" XDG_STATE_HOME="$test_root/state" sh "$tool" "$@"
}

fail_count=0
check() {
    description=$1
    shift
    if "$@" >/dev/null 2>"$test_root/err"; then
        printf 'ok: %s\n' "$description"
    else
        printf 'FAIL: %s\n' "$description"
        cat "$test_root/err" >&2
        fail_count=$((fail_count + 1))
    fi
}

check_fails() {
    description=$1
    shift
    if "$@" >/dev/null 2>"$test_root/err"; then
        printf 'FAIL (expected failure): %s\n' "$description"
        fail_count=$((fail_count + 1))
    else
        printf 'ok: %s\n' "$description"
    fi
}

registry=$test_root/state/usr-drive-artifacts/artifacts.json
# Creating the file before taking the lock could empty one that another first command has just filled.
check "list works before any stash" run list
[ "$(run list --json)" = '[]' ] || { printf 'FAIL: nothing stashed lists as empty\n'; fail_count=$((fail_count + 1)); }
[ ! -e "$registry" ] || { printf 'FAIL: only a change writes the registry\n'; fail_count=$((fail_count + 1)); }

check "stash records an artifact" run stash --file-id abc --title x.tar --bytes 16 --reason test
check "duplicate stash upserts" run stash --file-id abc --title x.tar --bytes 32 --reason again
[ "$(run list --json | jaq 'length')" = 1 ] || { printf 'FAIL: upsert kept one record\n'; fail_count=$((fail_count + 1)); }
[ "$(run list --json | jaq -r '.[0].bytes')" = 32 ] || { printf 'FAIL: upsert updates bytes\n'; fail_count=$((fail_count + 1)); }
run list | grep -Fq abc || { printf 'FAIL: human list shows file id\n'; fail_count=$((fail_count + 1)); }
check_fails "stash rejects non-numeric bytes" run stash --file-id bad --title x --bytes 4k
check_fails "stash requires title" run stash --file-id bad --bytes 4
check_fails "drop rejects unknown id" run drop --file-id missing

mkdir -p "$test_root/bin"
cat >"$test_root/bin/gwscli" <<EOF
#!/bin/sh
while [ "\$#" -gt 0 ]; do
    case \$1 in
        -o) dest=\$2; shift 2 ;;
        *) shift ;;
    esac
done
head -c "\${MOCK_BYTES:-0}" /dev/zero >"\$dest"
[ -z "\${MOCK_WAIT:-}" ] || { : >"$test_root/downloading"; while [ ! -e "$test_root/finish" ]; do sleep 0.05; done; }
exit "\${MOCK_EXIT:-0}"
EOF
chmod +x "$test_root/bin/gwscli"

MOCK_BYTES=32 PATH="$test_root/bin:$PATH" check "fetch downloads and verifies size" \
    env HOME="$test_root/home" XDG_STATE_HOME="$test_root/state" sh "$tool" fetch --file-id abc --to "$test_root/out.bin"
[ -f "$test_root/out.bin" ] || { printf 'FAIL: fetch wrote destination\n'; fail_count=$((fail_count + 1)); }
MOCK_BYTES=7 PATH="$test_root/bin:$PATH" check_fails "fetch rejects size mismatch" \
    env HOME="$test_root/home" XDG_STATE_HOME="$test_root/state" sh "$tool" fetch --file-id abc --to "$test_root/bad.bin"
[ ! -e "$test_root/bad.bin" ] || { printf 'FAIL: fetch removed partial download\n'; fail_count=$((fail_count + 1)); }

# A file already at the destination is replaced only by a whole download, and nothing else is left beside it.
mkdir "$test_root/kept"
fetch_kept() {
    HOME="$test_root/home" XDG_STATE_HOME="$test_root/state" PATH="$test_root/bin:$PATH" \
        sh "$tool" fetch --file-id abc --to "$test_root/kept/out.bin"
}
kept_is() {
    [ "$(ls -A "$test_root/kept")" = out.bin ] && [ "$(wc -c <"$test_root/kept/out.bin" | tr -d '[:space:]')" = "$1" ] \
        || { printf 'FAIL: %s\n' "$2"; ls -lA "$test_root/kept"; fail_count=$((fail_count + 1)); }
    printf mine >"$test_root/kept/out.bin"
}
printf mine >"$test_root/kept/out.bin"
MOCK_BYTES=7 check_fails "fetch of the wrong size over an existing file" fetch_kept
kept_is 4 "a download of the wrong size keeps the existing file"
MOCK_BYTES=32 MOCK_EXIT=1 check_fails "failed fetch over an existing file" fetch_kept
kept_is 4 "a failed download keeps the existing file"
MOCK_BYTES=32 check "fetch over an existing file" fetch_kept
kept_is 32 "a whole download replaces the existing file"
HOME="$test_root/home" XDG_STATE_HOME="$test_root/state" PATH="$test_root/bin:$PATH" MOCK_BYTES=7 MOCK_WAIT=1 \
    sh "$tool" fetch --file-id abc --to "$test_root/kept/out.bin" >/dev/null 2>&1 &
stopped=$!
while [ ! -e "$test_root/downloading" ]; do sleep 0.05; done
kill -TERM "$stopped"
: >"$test_root/finish"
status=0
wait "$stopped" || status=$?
[ "$status" = 143 ] || { printf 'FAIL: a stopped fetch exits 143, not %s\n' "$status"; fail_count=$((fail_count + 1)); }
sleep 0.2
kept_is 4 "a stopped fetch keeps the existing file"
MOCK_BYTES=32 PATH="$test_root/bin:$PATH" check_fails "fetch onto a directory" run fetch --file-id abc --to "$test_root/kept"
kept_is 4 "fetch onto a directory changes nothing"
ln -s kept/out.bin "$test_root/link"
MOCK_BYTES=32 PATH="$test_root/bin:$PATH" check "fetch through a symlink" run fetch --file-id abc --to "$test_root/link"
[ -L "$test_root/link" ] || { printf 'FAIL: fetch keeps a symlink\n'; fail_count=$((fail_count + 1)); }
kept_is 32 "fetch through a symlink replaces the file it names"
check_fails "fetch rejects unknown id" run fetch --file-id missing --to "$test_root/nope.bin"

check "drop forgets a record" run drop --file-id abc
[ "$(run list --json | jaq 'length')" = 0 ] || { printf 'FAIL: registry empty after drop\n'; fail_count=$((fail_count + 1)); }

# A stopped command must not go on without the lock: its write would drop what another command recorded meanwhile.
mkdir -p "$test_root/slow"
cat >"$test_root/slow/jaq" <<EOF
#!/bin/sh
if [ "\$1" = -n ]; then
    : >"$test_root/held"
    while [ ! -e "$test_root/go" ]; do sleep 0.05; done
elif [ -e "$test_root/go" ]; then
    sleep 1
fi
exec "$(command -v jaq)" "\$@"
EOF
chmod +x "$test_root/slow/jaq"
check "stash before the stopped command" run stash --file-id first --title x --bytes 1
HOME="$test_root/home" XDG_STATE_HOME="$test_root/state" PATH="$test_root/slow:$PATH" \
    sh "$tool" stash --file-id stopped --title x --bytes 1 >/dev/null 2>&1 &
stopped=$!
while [ ! -e "$test_root/held" ]; do sleep 0.05; done
kill -TERM "$stopped"
: >"$test_root/go"
check "stash after the stopped command" run stash --file-id second --title x --bytes 1
status=0
wait "$stopped" || status=$?
[ "$status" = 143 ] || { printf 'FAIL: a stopped command exits 143, not %s\n' "$status"; fail_count=$((fail_count + 1)); }
[ "$(run list --json | jaq -r 'map(.file_id) | join(" ")')" = "first second" ] \
    || { printf 'FAIL: a stopped command changed the registry\n'; fail_count=$((fail_count + 1)); }

printf 'corrupt' >"$test_root/state/usr-drive-artifacts/artifacts.json"
check_fails "corrupt registry fails loudly" run list

if [ "$fail_count" -ne 0 ]; then
    printf '%d failures\n' "$fail_count" >&2
    exit 1
fi
printf 'all drive-artifacts checks passed\n'
