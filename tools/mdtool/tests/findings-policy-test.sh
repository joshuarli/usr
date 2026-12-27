#!/bin/sh
set -eu
: "${MDTOOL_LEGACY:?set MDTOOL_LEGACY to the absolute installed shim in an independently frozen legacy checkout}"
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
repo="$tmp/repo"
mkdir -p "$repo/.agents/skills/sample" "$repo/docs" "$repo/src"
printf 'generated/\n' > "$repo/.gitignore"
printf '[[skills]]\nname = "sample"\nsource = "github:example/project"\n' > "$repo/agents.toml"
printf '[old](missing-old.md)\n' > "$repo/.agents/skills/sample/SKILL.md"
printf '[old](missing-old.md)\n' > "$repo/CHANGELOG.md"
printf '[old](missing-old.md)\n' > "$repo/SOURCES.md"
printf '# guide\n' > "$repo/docs/guide.md"
printf '// TODO: section 2.\n' > "$repo/src/a.rs"
git -C "$repo" init -q
git -C "$repo" add .
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm baseline
printf '[ignore](generated/data.md)\n' > "$repo/README.md"
printf '[new](missing-new.md)\n' >> "$repo/CHANGELOG.md"
printf '[new](missing-new.md)\n' >> "$repo/.agents/skills/sample/SKILL.md"
printf '[new](missing-new.md)\n' >> "$repo/SOURCES.md"
printf '// TODO: section 3.\n' >> "$repo/src/a.rs"
rm "$repo/src/a.rs"
export XSH_MODULE_PATH="$root/tools/mdtool"
sh "$root/bootstrap/xsh-run" x86_64-unknown-linux-musl "$root/bootstrap/xsh-runtime.lock" --startup
compare() {
  old=0; new=0
  "$MDTOOL_LEGACY" --root "$repo" --json --quiet --untracked "$@" >"$tmp/old" 2>"$tmp/olderr" || old=$?
  sh "$root/bootstrap/xsh-run" x86_64-unknown-linux-musl "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/mdtool.xsh" -- --root "$repo" --json --quiet --untracked "$@" >"$tmp/new" 2>"$tmp/newerr" || new=$?
  diff -u "$tmp/old" "$tmp/new"
  diff -u "$tmp/olderr" "$tmp/newerr"
  test "$old" -eq "$new"
}
compare links --since HEAD
test "$(wc -l < "$tmp/new")" -eq 3
grep -F 'managed by dotagents' "$tmp/new"
grep -F 'release history is a dated record' "$tmp/new"
grep -F 'provenance names upstream paths' "$tmp/new"
compare consumers docs
grep -F 'context file is missing or unreadable' "$tmp/new"
compare pointers src
grep -F 'file is missing or unreadable' "$tmp/new"
compare pointers src --ignore IO01
test ! -s "$tmp/new"
