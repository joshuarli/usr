#!/bin/sh
set -eu

check="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)/check.sh"
work=$(mktemp -d "${TMPDIR:?}/xsh-fs-lint.XXXXXX")
trap 'rm -rf "$work"' 0
trap 'exit 1' HUP INT TERM
nfailed=0

git_t() {
    git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}

fresh() {
    rm -rf "$work/repo"
    git init -q -b main "$work/repo"
    cd "$work/repo"
    mkdir -p tools/xsh-fs-lint tools/sync
    printf 'predicate tools/sync/a.xsh 2\nchmod tools/sync/a.xsh 1\n' > tools/xsh-fs-lint/baseline.txt
    printf 'x.is_dir()\nx.is_file()\nx.chmod(1)\n' > tools/sync/a.xsh
    printf 'x.is_dir()\nx.is_file()\nx.exists()\n' > tools/sync/sync_locked.xsh
    printf 'x.chmod(1)\nx.chmod(2)\n' > tools/sync/sync_ownership.xsh
    printf 'x.is_symlink()\n' > tools/sync/clean.xsh
    printf 'x.is_dir()\nx.chmod(1)\n' > tools/sync/test_a_driver.xsh
    git_t add .
    git_t commit -q -m one
}

# expect <description> <wanted exit> [text the output must contain]
expect() {
    got=0
    sh "$check" "$work/repo" >"$work/out" 2>&1 || got=$?
    if [ "$got" != "$2" ]; then
        printf 'FAIL: %s (wanted exit %s, got %s)\n' "$1" "$2" "$got"
        nfailed=$((nfailed + 1))
    elif [ "$#" -gt 2 ] && ! grep -qF -- "$3" "$work/out"; then
        printf 'FAIL: %s (output lacks: %s)\n' "$1" "$3"
        cat "$work/out"
        nfailed=$((nfailed + 1))
    else
        printf 'ok: %s\n' "$1"
    fi
}

fresh
expect 'the baselined tree passes' 0
expect 'the designated modules and driver files are exempt' 0
printf 'x.is_dir()\nx.is_file()\nx.exists()\nx.chmod(1)\n' > tools/sync/a.xsh
expect 'a raised predicate count fails' 1 'tools/sync/a.xsh has 3 predicate calls, baseline 2'
fresh
printf 'x.is_dir()\nx.is_file()\nx.chmod(1)\nx.chmod(2)\n' > tools/sync/a.xsh
expect 'a raised chmod count fails' 1 'tools/sync/a.xsh has 2 chmod calls, baseline 1'
fresh
printf 'x.exists()\n' > tools/sync/new.xsh
expect 'an untracked new file with a bare predicate fails' 1 'tools/sync/new.xsh has 1 predicate calls, baseline 0'
fresh
printf 'net.request({url: "http://127.0.0.1"})\nnet.download(sent)\n' > tools/sync/new.xsh
cp tools/sync/new.xsh tools/sync/sync_net.xsh
expect 'an HTTP call outside sync_net fails, and one in it does not' 1 'tools/sync/new.xsh has 2 net calls, baseline 0'
printf 'sync_net.request(sent)\nsync_net.download(sent)\n' > tools/sync/new.xsh
expect 'a call through sync_net passes' 0
fresh
printf 'x.chmod(1)\n' > tools/sync/new.xsh
git_t add tools/sync/new.xsh
expect 'a staged new file with chmod fails' 1 'tools/sync/new.xsh has 1 chmod calls, baseline 0'
fresh
printf 'x.is_dir()\nx.chmod(1)\n' > tools/sync/a.xsh
expect 'a lowered count without a baseline update fails with the update hint' 1 'change the line to predicate tools/sync/a.xsh 1'
fresh
printf 'x.is_dir()\nx.is_file()\n' > tools/sync/a.xsh
expect 'a count lowered to zero says to remove the line' 1 'remove the line chmod tools/sync/a.xsh 1'
fresh
printf 'predicate tools/sync/a.xsh 1\nchmod tools/sync/a.xsh 1\n' > tools/xsh-fs-lint/baseline.txt
printf 'x.is_dir()\nx.chmod(1)\n' > tools/sync/a.xsh
expect 'a lowered count with its baseline updated passes' 0
fresh
printf 'x.is_symlink()\n' > tools/sync/new.xsh
expect 'a new file without a bare predicate passes' 0
fresh
mkdir tools/sync/sub
printf 'x.exists()\n' > tools/sync/sub/nested.xsh
printf 'x.exists()\n' > tools/sync/other.py
expect 'only files directly under tools/sync are checked' 0
fresh
rm tools/sync/a.xsh
expect 'a baselined file that no longer exists fails' 1 'tools/sync/a.xsh is not a checked tools/sync XSH file'
fresh
printf 'predicate tools/sync/a.xsh 2\nchmod tools/sync/a.xsh 1\npredicate tools/sync/sync_locked.xsh 3\n' > tools/xsh-fs-lint/baseline.txt
expect 'a baseline line for a designated module fails' 1 'may hold any number of predicate calls'
fresh
printf 'predicate tools/sync/test_a_driver.xsh 1\n' >> tools/xsh-fs-lint/baseline.txt
expect 'a baseline line for a driver file fails' 1 'is not a checked tools/sync XSH file'
fresh
rm tools/xsh-fs-lint/baseline.txt
expect 'a missing baseline is unavailable, not a pass' 2
fresh
printf 'predicate tools/sync/a.xsh\n' > tools/xsh-fs-lint/baseline.txt
expect 'a malformed baseline line is unavailable' 2 'expected RULE PATH COUNT'
fresh
printf 'predicate tools/sync/a.xsh 2\npredicate tools/sync/a.xsh 2\n' > tools/xsh-fs-lint/baseline.txt
expect 'a duplicate baseline line is unavailable' 2 'is listed twice'

echo "testing finished."
[ "$nfailed" -eq 0 ]
