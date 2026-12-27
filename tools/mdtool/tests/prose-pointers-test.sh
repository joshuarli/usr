#!/bin/sh
set -eu
: "${MDTOOL_LEGACY:?set MDTOOL_LEGACY to the absolute installed shim in an independently frozen legacy checkout}"
case "$(uname -sm)" in
  Darwin\ arm64) triple=aarch64-apple-darwin ;;
  Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
  Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
  *) exit 2 ;;
esac
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
repo="$scratch/git"
mkdir -p "$repo/vendor" "$repo/docs"
printf "Guide\n=====\n" > "$repo/docs/guide.rst"
cat > "$repo/a.py" <<'PY'
"""Refer to docs/guide.rst chapter 11 and CUSTOM."""
value = """Not a docstring: section 50"""
# Phase 1: parse the input.
# Apple M1 hosts differ.
# TODO: drop this in Phase 2 of the rollout.
# Hosts are limited per RFC 1034
# section 3.1, so trim.
# See section 2.1 and docs/missing.md and docs/guide.rst and docs/guide.rst.

# “section 12” is a quotation.

# See ISO 5. Ordinary section 5 remains local.
PY
cat > "$repo/b.rs" <<'RUST'
let literal = r##"// section 20"##;
let quote = '"'; // See section 4.
fn borrow<'a>(x: &'a str) {}
/* RFC 7523 (§2.1); it implements §2.2. */
RUST
cat > "$repo/c.sh" <<'SH'
echo don't # See section 5.
echo "# section 42" # see section 7
SH
cat > "$repo/d.html" <<'HTML'
<!-- Local section 8. -->
<section>chapter 18</section>
HTML
printf '%s\n' '// chapter 99 and CUSTOM' > "$repo/vendor/lib.js"
cat > "$repo/mdtool.json" <<'JSON'
{"version":1,"docstrings":[{"path":"a.py","line":1,"text":"Refer to docs/guide.rst chapter 11 and CUSTOM."}]}
JSON
git -C "$repo" init -q
git -C "$repo" add .
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
export XSH_MODULE_PATH="$root/tools/mdtool"
old=0
"$MDTOOL_LEGACY" pointers --root "$repo" --json --quiet --label CUSTOM --label 'Phase\s+2'  >"$scratch/old" 2>"$scratch/old.err" || old=$?
new=0
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/mdtool.xsh" -- pointers --root "$repo" --json --quiet --label CUSTOM --label 'Phase\s+2' >"$scratch/new" 2>"$scratch/new.err" || new=$?
if test "$old" -ne 0 || test "$new" -ne 0 || test -s "$scratch/old.err" || test -s "$scratch/new.err"; then
  printf 'status old=%s new=%s\n' "$old" "$new" >&2
  head -n 60 "$scratch/old" "$scratch/new" "$scratch/old.err" "$scratch/new.err" >&2
  exit 1
fi
diff -u "$scratch/old" "$scratch/new"
grep -F '"code": "P002"' "$scratch/new"
grep -F '"code": "P003"' "$scratch/new"
grep -F '"code": "P001"' "$scratch/new"
grep -F '"code": "P004"' "$scratch/new"
old_bad=0
"$MDTOOL_LEGACY" pointers --root "$repo" --json --quiet --label '[' >"$scratch/bad-old" 2>"$scratch/bad-old.err" || old_bad=$?
new_bad=0
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/mdtool.xsh" -- pointers --root "$repo" --json --quiet --label '[' >"$scratch/bad-new" 2>"$scratch/bad-new.err" || new_bad=$?
if test "$old_bad" -ne 2 || test "$new_bad" -ne 2 || test -s "$scratch/bad-old" || test -s "$scratch/bad-new"; then
  head -n 60 "$scratch/bad-old" "$scratch/bad-new" "$scratch/bad-old.err" "$scratch/bad-new.err" >&2
  exit 1
fi
grep -F 'invalid --label expression' "$scratch/bad-old.err"
grep -F 'invalid --label expression' "$scratch/bad-new.err"
