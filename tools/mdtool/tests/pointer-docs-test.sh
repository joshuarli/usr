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
mkdir -p "$tmp/repo/docs" "$tmp/repo/pkg"
repo="$tmp/repo"
printf '# Guide\n' > "$repo/docs/guide.md"
printf '# Unique\n' > "$repo/pkg/unique.md"
cat > "$repo/pkg/module.py" <<'PY'
"""See docs/guide.md and unique.md.
Also docs/missing.rst and https://example.invalid/docs/ignored.md.
"""
PY
cat > "$repo/mdtool.json" <<'JSON'
{"version":1,"docstrings":[{"path":"pkg/module.py","line":1,"text":"See docs/guide.md and unique.md.\nAlso docs/missing.rst and https://example.invalid/docs/ignored.md.\n"}]}
JSON
git -C "$repo" init -q
git -C "$repo" add .
printf 'this is deliberately untracked\n' > "$repo/docs/missing.rst"
export XSH_MODULE_PATH="$root/tools/mdtool"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
run_native() {
    sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" \
      "$root/tools/mdtool/pointer_docs_cli.xsh" -- "$repo" "$@"
}
"$MDTOOL_LEGACY" pointers --root "$repo" --json --quiet . > "$tmp/old"
run_native . > "$tmp/new"
diff -u "$tmp/old" "$tmp/new"
test "$(wc -l < "$tmp/new")" -eq 3
run_native docs/guide.md > "$tmp/new"
test ! -s "$tmp/new"
printf 'this : is deliberately not Python\n' > "$repo/pkg/module.py"
run_native . > "$tmp/new"
diff -u "$tmp/old" "$tmp/new"
printf 'mdtool explicit docstring documentation-path parity passed\n'
