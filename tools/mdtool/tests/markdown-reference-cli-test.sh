#!/bin/sh
set -eu
: "${MDTOOL_LEGACY:?set MDTOOL_LEGACY to the absolute installed shim in an independently frozen legacy checkout}"
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
repo="$tmp/repo"
mkdir -p "$repo/docs"
cat > "$repo/docs/index.md" <<'MD'
# Home

é [Other][STRASSE] · [missing][Absent] · `docs/target.md:999`.
[A label][folded label] and [unused-looking link](target.md).

[Straße]: target.md#there
[folded   label]: <target.md>
[unused]: target.md `docs/target.md:996`

```md
[not real][missing] `docs/target.md:997`
```

    `docs/target.md:998`
MD
printf '# There\n' > "$repo/docs/target.md"
git -C "$repo" init -q
git -C "$repo" add .
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm base
case "$(uname -sm)" in
  Darwin\ arm64) triple=aarch64-apple-darwin ;;
  Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
  Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
  *) exit 2 ;;
esac
export XSH_MODULE_PATH="$root/tools/mdtool"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
compare() {
  a=0; b=0
  "$MDTOOL_LEGACY" links --root "$repo" --json --quiet "$@" docs >"$tmp/old" 2>"$tmp/olderr" || a=$?
  sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/mdtool.xsh" -- links --root "$repo" --json --quiet "$@" docs >"$tmp/new" 2>"$tmp/newerr" || b=$?
  diff -u "$tmp/old" "$tmp/new"
  diff -u "$tmp/olderr" "$tmp/newerr"
  test "$a" -eq "$b"
}
compare
grep -F '"code": "L005"' "$tmp/new"
grep -F '"code": "L006"' "$tmp/new"
test "$(grep -Fc '"code": "L004"' "$tmp/new")" -eq 3
printf '# Changed\n' > "$repo/docs/target.md"
compare --since HEAD
test "$(wc -l < "$tmp/new")" -eq 2
test "$(grep -Fc '"code": "L002"' "$tmp/new")" -eq 2
printf 'mdtool Unicode Markdown reference check passed\n'
