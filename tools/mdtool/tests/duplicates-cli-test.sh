#!/bin/sh
set -eu
: "${MDTOOL_LEGACY:?set MDTOOL_LEGACY to the absolute installed shim in an independently frozen legacy checkout}"
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) exit 2 ;;
esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
repo="$tmp/repo"
mkdir -p "$repo/docs/nested"
paragraph() {
    i=0
    while test "$i" -lt 45; do
        printf '%s%s ' "$1" "$i"
        i=$((i + 1))
    done
    printf '\n'
}
paragraph base > "$repo/docs/a.md"
cp "$repo/docs/a.md" "$repo/docs/b.md"
ln -s a.md "$repo/docs/alias.md"
printf '# Nested\n' > "$repo/docs/nested/note.md"
printf 'outside\n' > "$tmp/outside.md"
ln -s "$tmp/outside.md" "$repo/docs/outside.md"
for file in code-a.md code-b.md; do
    { printf '~~~text\n'; paragraph marked; printf '~~~\n'; } > "$repo/docs/$file"
done
paragraph original > "$repo/docs/removed.md"
printf 'docs/ignored.md\n' > "$repo/.gitignore"
git -C "$repo" init -q
git -C "$repo" add .
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm baseline
rm "$repo/docs/removed.md"
{ printf '# Moved\n\n'; paragraph base; } > "$repo/docs/b.md"
paragraph additional > "$repo/docs/new-a.md"
cp "$repo/docs/new-a.md" "$repo/docs/new-b.md"
cp "$repo/docs/a.md" "$repo/docs/ignored.md"
export XSH_MODULE_PATH="$root/tools/mdtool"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/duplicates-test.xsh"
compare() {
    want=$1
    shift
    old=0
    (cd "$repo/docs/nested" && "$MDTOOL_LEGACY" dups "$@") \
        > "$tmp/old-out" 2> "$tmp/old-err" || old=$?
    new=0
    (cd "$repo/docs/nested" && sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" \
        "$root/tools/mdtool/mdtool.xsh" -- dups "$@") \
        > "$tmp/new-out" 2> "$tmp/new-err" || new=$?
    if test "$old" -ne "$want" || test "$new" -ne "$want"; then
        printf 'expected %s, Python status %s, XSH status %s\n' "$want" "$old" "$new" >&2
        cat "$tmp/old-err" "$tmp/new-err" >&2
        exit 1
    fi
    diff -u "$tmp/old-out" "$tmp/new-out"
    diff -u "$tmp/old-err" "$tmp/new-err"
}
compare 0 docs ./docs/nested
grep -F 'docs/b.md:3-3' "$tmp/new-out" >/dev/null
if grep -F 'copies' "$tmp/new-out"; then exit 1; fi
compare 0 --json --quiet --code docs
test "$(grep -c '"code": "D001"' "$tmp/new-out")" -eq 2
test "$(grep -c '"code": "IO01"' "$tmp/new-out")" -eq 2
compare 0 --verbose --ignore D001 --ignore=IO01 docs
test ! -s "$tmp/new-out"
compare 0 --root "$repo" --json --quiet --untracked --since HEAD docs
test "$(grep -c '"code": "D001"' "$tmp/new-out")" -eq 1
grep -F '"file": "docs/new-a.md"' "$tmp/new-out" >/dev/null
compare 2 --json --quiet docs/no-such-path
compare 2 --root "$repo/docs/a.md" --json --quiet .
compare 2 --json --quiet ../../outside.md
printf 'mdtool duplicate audit CLI parity passed\n'
