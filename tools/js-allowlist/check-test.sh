#!/bin/sh
set -eu

check="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)/check.sh"
work=$(mktemp -d "${TMPDIR:?}/js-allowlist.XXXXXX")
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
    mkdir -p tools/js-allowlist sub
    printf '# port\na.ts\nsub/b.mjs\n' > tools/js-allowlist/allowlist.txt
    : > a.ts
    : > sub/b.mjs
    printf 'ignored.js\n' > .gitignore
    git_t add .
    git_t commit -q -m one
}

# expect <description> <wanted exit> [wanted message]
expect() {
    got=0
    said=$(sh "$check" "$work/repo" 2>&1) || got=$?
    case "$got:$said" in
        "$2:"*"${3-}"*) printf 'ok: %s\n' "$1" ;;
        *)
            printf 'FAIL: %s (wanted exit %s, got %s: %s)\n' "$1" "$2" "$got" "$said"
            nfailed=$((nfailed + 1))
            ;;
    esac
}

fresh
expect 'the allowlisted tree passes' 0
: > ignored.js
expect 'an ignored file passes' 0
for extension in ts tsx mts cts js jsx mjs cjs; do
    fresh
    : > "new.$extension"
    expect "an untracked .$extension file fails" 1 "new.$extension is not in"
done
fresh
mkdir deep
: > deep/new.ts
git_t add deep/new.ts
expect 'a staged nested file fails' 1 'deep/new.ts is not in'
fresh
: > notes.tsv
: > data.json
expect 'a file with another extension passes' 0
fresh
rm a.ts
expect 'a deleted allowlisted file fails' 1 'a.ts no longer exists'
fresh
printf '# port\na.ts\n\nsub/b.mjs\n' > tools/js-allowlist/allowlist.txt
expect 'a path without a reason fails' 1 'sub/b.mjs has no reason'
fresh
rm tools/js-allowlist/allowlist.txt
expect 'a missing allowlist is unavailable, not a pass' 2

echo "testing finished."
[ "$nfailed" -eq 0 ]
