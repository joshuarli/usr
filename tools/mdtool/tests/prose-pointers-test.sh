#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
repo="$scratch/git"
mkdir -p "$repo/vendor"
cat > "$repo/a.py" <<'PY'
"""Refer to chapter 11 and CUSTOM."""
value = """Not a docstring: section 50"""
# Phase 1: parse the input.
# Apple M1 hosts differ.
# TODO: drop this in Phase 2 of the rollout.
# Hosts are limited per RFC 1034
# section 3.1, so trim.
# See section 2.1.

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
git -C "$repo" init -q
git -C "$repo" add .
sh "$root/bootstrap/xsh-run" x86_64-unknown-linux-musl "$root/bootstrap/xsh-runtime.lock" --startup
export XSH_MODULE_PATH="$root/tools/mdtool"
old=0
python3 "$root/tools/mdtool/src/mdtool.py" pointers --root "$repo" --json --quiet --label CUSTOM --label 'Phase\s+2' a.py b.rs c.sh d.html vendor/lib.js >"$scratch/old" 2>"$scratch/old.err" || old=$?
new=0
sh "$root/bootstrap/xsh-run" x86_64-unknown-linux-musl "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/tests/prose-pointer-driver.xsh" -- "$repo" a.py b.rs c.sh d.html vendor/lib.js >"$scratch/new" 2>"$scratch/new.err" || new=$?
if test "$old" -ne 0 || test "$new" -ne 0 || test -s "$scratch/old.err" || test -s "$scratch/new.err"; then
  printf 'status old=%s new=%s\n' "$old" "$new" >&2
  head -n 60 "$scratch/old" "$scratch/new" "$scratch/old.err" "$scratch/new.err" >&2
  exit 1
fi
diff -u "$scratch/old" "$scratch/new"
grep -F '"code": "P002"' "$scratch/new"
grep -F '"code": "P003"' "$scratch/new"
