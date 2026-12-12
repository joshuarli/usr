#!/bin/sh
set -eu

check="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)/check.sh"
work=$(mktemp -d "${TMPDIR:?}/python-allowlist.XXXXXX")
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
    mkdir -p tools/python-allowlist
    printf 'a.py\nsub/b.py\n' > tools/python-allowlist/allowlist.txt
    mkdir sub
    : > a.py
    : > sub/b.py
    printf 'ignored.py\n' > .gitignore
    git_t add .
    git_t commit -q -m one
}

# expect <description> <wanted exit>
expect() {
    got=0
    sh "$check" "$work/repo" >/dev/null 2>&1 || got=$?
    if [ "$got" = "$2" ]; then
        printf 'ok: %s\n' "$1"
    else
        printf 'FAIL: %s (wanted exit %s, got %s)\n' "$1" "$2" "$got"
        nfailed=$((nfailed + 1))
    fi
}

fresh
expect 'the allowlisted tree passes' 0
: > ignored.py
expect 'an ignored Python file passes' 0
fresh
: > new.py
expect 'an untracked Python file fails' 1
fresh
mkdir deep
: > deep/new.py
git_t add deep/new.py
expect 'a staged nested Python file fails' 1
fresh
printf 'a.py\nsub/b.py\ngone.py\n' > tools/python-allowlist/allowlist.txt
expect 'an allowlisted path that does not exist fails' 1
fresh
rm a.py
expect 'a deleted allowlisted file fails' 1
fresh
rm tools/python-allowlist/allowlist.txt
expect 'a missing allowlist is unavailable, not a pass' 2

echo "testing finished."
[ "$nfailed" -eq 0 ]
