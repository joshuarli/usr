#!/bin/sh
set -eu
: "${MDTOOL_LEGACY:?set MDTOOL_LEGACY to the absolute installed shim in an independently frozen legacy checkout}"
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd -P)
case "$(uname -sm)" in
  Darwin\ arm64) triple=aarch64-apple-darwin ;;
  Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
  Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
  *) exit 2 ;;
esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
repo="$tmp/repo"
mkdir -p "$repo/docs" "$repo/src"
printf '# Routes\n\n[Guide](docs/guide.md)\n' > "$repo/AGENTS.md"
printf '# Project\n\n## Testing\n' > "$repo/README.md"
printf '# Guide\n' > "$repo/docs/guide.md"
printf '# Unrouted\n' > "$repo/docs/other.md"
printf '%s\n' 'let text = include_str!("../docs/guide.md");' '// TODO: see CUSTOM and section 3.' > "$repo/src/a.rs"
git -C "$repo" init -q
git -C "$repo" add .
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm baseline
export XSH_MODULE_PATH="$root/tools/mdtool"
new() { sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/mdtool.xsh" -- "$@"; }
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
compare() {
    a=0; b=0
    "$MDTOOL_LEGACY" --root "$repo" --json "$@" > "$tmp/old" 2> "$tmp/olderr" || a=$?
    new --root "$repo" --json "$@" > "$tmp/new" 2> "$tmp/newerr" || b=$?
    if test "$a" -ne "$b"; then cat "$tmp/olderr" "$tmp/newerr" >&2; exit 1; fi
    diff -u "$tmp/old" "$tmp/new"
    diff -u "$tmp/olderr" "$tmp/newerr"
}
compare consumers docs
grep -F '"code": "C001"' "$tmp/new"
compare router --max-lines 2 docs
grep -F '"code": "T002"' "$tmp/new"
compare pointers --label CUSTOM src
grep -F '"code": "P003"' "$tmp/new"
printf '%s\n' 'let second = include_str!("../docs/other.md");' '// TODO: section 4 and M2.' >> "$repo/src/a.rs"
printf '[Missing](docs/gone.md)\n' >> "$repo/AGENTS.md"
compare consumers --since HEAD docs
grep -F 'docs/other.md' "$tmp/new"
compare router --max-lines 2 --since HEAD docs
grep -F '"code": "T004"' "$tmp/new"
compare pointers --label CUSTOM --since HEAD src
grep -F '"target": "4"' "$tmp/new" || grep -F 'section 4' "$tmp/new"
for command in consumers router pointers; do
  status=0
  new "$command" --root "$repo" --json --verbose > "$tmp/no" 2> "$tmp/err" || status=$?
  test "$status" -eq 2
  grep -F 'mutually exclusive' "$tmp/err"
done
