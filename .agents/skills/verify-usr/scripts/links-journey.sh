#!/bin/sh
set -eu
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd) || exit 1
repo=$(cd "$script_dir/../../../.." && pwd) || exit 1
scratch_tmp="$repo/.work/tmp"
"$repo/dotfiles/scratch-check.sh" "$repo" || exit $?
run_dir=$(mktemp -d "$scratch_tmp/verify-usr.XXXXXX") || exit 1
run_name=${run_dir##*/}
evidence="$scratch_tmp/$run_name.log"
fixture="$run_dir/repo"
cleanup() {
    status=$?
    trap '' 1 2 3 15
    trap - 0
    if [ -L "$evidence" ]; then
        printf 'evidence path is a symlink: %s\n' "$evidence" >&2
        status=1
    elif [ ! -f "$evidence" ]; then
        if ! printf '%s\n' 'journey exited before its first observation' > "$evidence"; then
            printf 'failed to retain evidence: %s\n' "$evidence" >&2
            status=1
        fi
    fi
    if ! rm -rf "$run_dir"; then
        printf 'failed to clean fixture: %s\n' "$run_dir" >&2
        status=1
    fi
    if [ -f "$evidence" ] && [ ! -L "$evidence" ]; then
        printf 'evidence: %s\n' "$evidence"
    else
        printf 'evidence was not retained: %s\n' "$evidence" >&2
        status=1
    fi
    exit "$status"
}
trap cleanup 0
trap 'exit 130' 1 2 3 15

record() {
    printf '%s\n' "$*" >> "$evidence"
    printf '%s\n' "$*"
}
fail() { record "FAIL: $*"; exit 1; }

isolated() {
    env -i PATH="$PATH" LC_ALL=C HOME="$run_dir/home" TARGET="$fixture/home" TMPDIR="$run_dir" \
        SYNC_XSH_CACHE="$scratch_tmp/verify-usr-xsh" XSH_PREPARED_CACHE="$run_dir/prepared" \
        GIT_CONFIG_NOSYSTEM=1 "$@"
}

mkdir -p "$fixture/dotfiles/base/.config" "$fixture/home" "$fixture/bootstrap" "$fixture/tools/sync" \
    "$run_dir/home/.config/sh" || fail 'cannot prepare scratch fixture'
: > "$run_dir/home/.config/sh/config.sh" || fail 'cannot prepare scratch shell configuration'
cp "$repo/sync" "$repo/harnesses.json" "$fixture" || fail 'cannot stage the sync launcher'
cp "$repo/bootstrap/xsh-run" "$repo/bootstrap/xsh-library-run" "$repo"/bootstrap/xsh-*.lock "$fixture/bootstrap" ||
    fail 'cannot stage the XSH bootstrap'
cp "$repo"/tools/sync/*.xsh "$repo/tools/sync/tools.lock.json" "$fixture/tools/sync" || fail 'cannot stage the sync modules'
printf 'fixture setting\n' > "$fixture/dotfiles/base/.config/app.conf" || fail 'cannot write source fixture'
isolated git init -q "$fixture" || fail 'cannot initialize isolated fixture'
isolated git -C "$fixture" add dotfiles/base/.config/app.conf || fail 'cannot register source fixture'
record 'success journey: create link'
if ! isolated sh "$fixture/sync" links > "$run_dir/link.out" 2>&1; then
    tee -a "$evidence" < "$run_dir/link.out"
    fail 'sync links rejected a clean scratch target'
fi
tee -a "$evidence" < "$run_dir/link.out"
link="$fixture/home/.config/app.conf"
[ -L "$link" ] || fail 'planner did not create the expected link'
[ "$(readlink "$link")" = '../../dotfiles/base/.config/app.conf' ] || fail 'planner created an unexpected target'
[ "$(cat "$link")" = 'fixture setting' ] || fail 'the link does not expose the source contents'
record 'observed: link target and contents match the fixture'

record 'success journey: repeat the same operation'
if ! isolated sh "$fixture/sync" links --json > "$run_dir/repeat.out" 2>&1; then
    tee -a "$evidence" < "$run_dir/repeat.out"
    fail 'sync links rejected an idempotent repeat'
fi
tee -a "$evidence" < "$run_dir/repeat.out"
python3 -c 'import json, sys; data = json.load(open(sys.argv[1])); sys.exit(0 if [[t["name"], t["state"]] for t in data["tasks"]] == [["links", "current"]] else 1)' "$run_dir/repeat.out" >/dev/null ||
    fail 'the repeat run was not current'
[ "$(readlink "$link")" = '../../dotfiles/base/.config/app.conf' ] &&
    [ "$(cat "$link")" = 'fixture setting' ] || fail 'the repeat changed the link'
record 'observed: repeat run reported links current and preserved target and contents'

record 'negative journey: preserve a conflicting destination'
printf 'new fixture setting\n' > "$fixture/dotfiles/base/.config/blocked.conf" || fail 'cannot add conflict source'
isolated git -C "$fixture" add dotfiles/base/.config/blocked.conf || fail 'cannot register conflict source'
printf 'owner data\n' > "$fixture/home/.config/blocked.conf" || fail 'cannot create conflict destination'
status=0
isolated sh "$fixture/sync" links > "$run_dir/conflict.out" 2>&1 || status=$?
tee -a "$evidence" < "$run_dir/conflict.out"
[ "$status" -eq 1 ] || fail "sync links returned $status for a conflicting destination"
grep -Eq 'CONFLICT: .*home/\.config/blocked\.conf already exists' "$run_dir/conflict.out" || fail 'linker did not report the destination conflict'
[ "$(cat "$fixture/home/.config/blocked.conf")" = 'owner data' ] || fail 'the conflicting destination changed'
[ -L "$link" ] && [ "$(cat "$link")" = 'fixture setting' ] || fail 'the existing valid link changed'
[ -f "$fixture/dotfiles/base/.config/blocked.conf" ] || fail 'the source fixture was removed'
record 'observed: sync links reported the conflict and preserved both destination and source'
