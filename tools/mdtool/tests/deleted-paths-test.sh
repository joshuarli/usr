#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/deleted-paths.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
trap 'exit 130' INT
trap 'exit 143' HUP TERM
repo=$tmp/widget
git init -q -b main "$repo"
g() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
g remote add origin https://github.com/owner/widget.git
refs() {
    status=0
    "$root/dotfiles/base/.local/bin/mdtool" --root "$repo" refs --untracked --verbose --quiet "$@" > "$tmp/out" 2> "$tmp/err" || status=$?
}
expect() {
    if test "$status" -ne "$1" || ! diff -u "$tmp/want" "$tmp/out"; then
        printf 'deleted-paths: wanted exit %s, got %s\n' "$1" "$status" >&2
        cat "$tmp/err" >&2
        exit 1
    fi
}
mkdir -p "$repo/tools" "$repo/docs/history" "$repo/skills"
for name in old.py gone.sh kept.sh; do printf 'x\n' > "$repo/tools/$name"; done
cat > "$repo/skills/SKILL.md" <<'DOC'
Run `tools/old.py`, then `sh tools/gone.sh`.
Keep `tools/kept.sh`.
DOC
cat > "$repo/docs/guide.md" <<'DOC'
Here it is `widget/tools/old.py`; elsewhere `gadget/tools/old.py`.
DOC
cat > "$repo/docs/history/log.md" <<'DOC'
We removed `tools/old.py`.
DOC
printf 'Run `tools/never.sh`.\n' > "$repo/unborn.md"
printf 'unborn.md:1:5: warn R001 repo path is not tracked: tools/never.sh\n' > "$tmp/want"
refs --ignore R005 unborn.md
expect 0
rm "$repo/unborn.md"
g add -A
g commit -qm one
: > "$tmp/want"
refs --ignore R005
expect 0

g rm -q tools/old.py tools/gone.sh
g commit -qm two
cat > "$tmp/want" <<'WANT'
docs/guide.md:1:12: error R007 repo path was deleted; name its replacement: widget/tools/old.py
docs/history/log.md:1:12: error R007 repo path was deleted; name its replacement: tools/old.py
skills/SKILL.md:1:5: error R007 repo path was deleted; name its replacement: tools/old.py
skills/SKILL.md:1:26: error R007 repo path was deleted; name its replacement: tools/gone.sh
WANT
refs --ignore R005
expect 1

printf '{"version": 1, "records": ["docs/history"]}\n' > "$repo/mdtool.json"
grep -v 'docs/history' "$tmp/want" > "$tmp/fewer"
mv "$tmp/fewer" "$tmp/want"
refs --ignore R005 --ignore R001
expect 1

printf 'x\n' > "$repo/tools/old.py"
grep -v 'old.py' "$tmp/want" > "$tmp/fewer"
mv "$tmp/fewer" "$tmp/want"
refs --ignore R005 skills/SKILL.md
expect 1
printf 'mdtool deleted paths passed\n'
