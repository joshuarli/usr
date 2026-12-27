#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd -P)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
repo="$tmp/repo"
mkdir -p "$repo/docs" "$repo/site/docs"
printf 'Index\n=====\n' > "$repo/docs/index.rst"
printf '# Home\n' > "$repo/site/docs/index.md"
printf 'raise RuntimeError("must not execute")\n' > "$repo/docs/conf.py"
printf 'throw new Error("must not execute");\n' > "$repo/site/docusaurus.config.js"
git -C "$repo" init -q
git -C "$repo" add .
commit() { git -C "$repo" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm "$1"; }
commit legacy
cat > "$repo/mdtool.json" <<'JSON'
{"version":1,"sphinx":[{"source":"docs","root_doc":"index","suffixes":[".rst"]}],"sites":[{"root":"site","kind":"docusaurus"}]}
JSON
git -C "$repo" add mdtool.json
commit declared
case "$(uname -sm)" in
  Darwin\ arm64) triple=aarch64-apple-darwin ;;
  Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
  Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
  *) exit 2 ;;
esac
export XSH_MODULE_PATH="$root/tools/mdtool"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
native() { sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/mdtool.xsh" -- "$@"; }
for target in docs site; do
  for command in links check; do
    status=0
    native "$command" --root "$repo" --since HEAD^ --json --quiet "$target" >"$tmp/out" 2>"$tmp/$command" || status=$?
    test "$status" -eq 2
    test ! -s "$tmp/out"
    native "$command" --root "$repo" --since HEAD --json --quiet "$target" >"$tmp/out" 2>"$tmp/present"
    test ! -s "$tmp/out"
    test ! -s "$tmp/present"
  done
  diff -u "$tmp/links" "$tmp/check"
  case "$target" in
    docs) grep -F 'historical Sphinx project needs explicit mdtool.json; not reading docs/conf.py' "$tmp/check" ;;
    site) grep -F 'historical site needs explicit mdtool.json: site' "$tmp/check" ;;
  esac
done
printf 'mdtool historical metadata fail-closed contract passed\n'
