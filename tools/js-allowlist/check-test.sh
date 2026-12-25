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
    printf '# port\na.ts 10\nsub/b.mjs 10\n' > tools/js-allowlist/allowlist.txt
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
printf '# port\na.ts 10\n\nsub/b.mjs 10\n' > tools/js-allowlist/allowlist.txt
expect 'a path without a reason fails' 1 'sub/b.mjs has no reason'
fresh
printf '0123456789' > a.ts
expect 'a file at its limit passes' 0
printf '\n' >> a.ts
expect 'a file over its limit fails' 1 'a.ts has 11 bytes and may have 10'
fresh
printf '# port\na.ts\nsub/b.mjs ten\n' > tools/js-allowlist/allowlist.txt
expect 'a path without a limit fails' 1 'a.ts has no size limit'
expect 'a limit that is no number fails' 1 "sub/b.mjs has the size limit 'ten'"
for manifest in package.json sub/package.json package-lock.json pnpm-lock.yaml bun.lock tsconfig.json tsconfig.build.json; do
    fresh
    : > "$manifest"
    expect "the manifest $manifest fails" 1 "$manifest is a JavaScript package manifest"
done
for runtime in node 'env node' 'env -S node --no-warnings' bun 'env tsx'; do
    fresh
    printf '#!/usr/bin/%s\nlet a\n' "$runtime" > sub/tool
    expect "a script for $runtime fails" 1 'sub/tool:1 runs its file in a JavaScript runtime'
done
for flag in -e -pe --eval '--no-warnings -e' --input-type=module; do
    fresh
    printf '#!/bin/sh\nset -eu\nnode %s "let a"\n' "$flag" > sub/run.sh
    expect "node $flag in a shell script fails" 1 'sub/run.sh:3 has JavaScript inside another script'
done
fresh
printf 'let ran = capture(["%s", "%s", "let a"])\n' node '-e' > sub/run.xsh
expect 'node with a program in an XSH argument list fails' 1 'sub/run.xsh:1 has JavaScript'
fresh
printf '#!/bin/sh\nnode --version\nnode "$1" -e\nrunuser -u node -- env\nsh -e node\n' > sub/run.sh
expect 'other uses of node pass' 0
fresh
rm tools/js-allowlist/allowlist.txt
expect 'a missing allowlist is unavailable, not a pass' 2

echo "testing finished."
[ "$nfailed" -eq 0 ]
