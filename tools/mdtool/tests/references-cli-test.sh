#!/bin/sh
set -eu
: "${MDTOOL_LEGACY:?set MDTOOL_LEGACY to an independently frozen legacy checkout}"
cd "$(dirname -- "$0")/../../.."
case "$(uname -sm)" in
  Darwin\ arm64) triple=aarch64-apple-darwin ;;
  Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
  Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
  *) exit 2 ;;
esac
export XSH_MODULE_PATH="$PWD/tools/mdtool"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
root="$tmp/checkout"
mkdir -p "$root/docs" "$root/scripts" "$root/site/.vitepress"
git -C "$root" init -q
git -C "$root" remote add origin https://github.com/ours/project
printf 'Old `make gone` and `docs/old.md`.\n' > "$root/docs/one.md"
printf 'Independent `cargo test -p unknown`.\n' > "$root/docs/two.md"
printf '' > "$root/docs/known.md"
printf 'Read `docs/site-missing.md`.\n' > "$root/site/guide.md"
printf '' > "$root/site/.vitepress/config.ts"
printf 'true\n' > "$root/scripts/owned.sh"
printf '.PHONY: check\ncheck:\n' > "$root/Makefile"
printf '[package]\nname = "local"\n' > "$root/Cargo.toml"
printf '{"scripts":{"lint":"echo ok"}}\n' > "$root/package.json"
printf '{"version":1,"sites":[{"root":"site","kind":"vitepress"}]}\n' > "$root/mdtool.json"
ln -s one.md "$root/docs/read-alias.md"
git -C "$root" add .
git -C "$root" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm base
printf 'outside\n' > "$tmp/outside.sh"
ln -s "$tmp/outside.sh" "$root/scripts/escape.sh"
ln -s owned.sh "$root/scripts/inside.sh"
cat > "$root/docs/one.md" <<'DOC'

Moved old `make gone` and `docs/old.md`.
New `npm run lnit` and `docs/new.md`.

```sh
sh scripts/inside.sh
sh scripts/escape.sh
```
DOC
check() {
  name=$1 requested=$2 revision=$3 ignored=$4 location=$5 quiet=$6
  legacy_status=0 native_status=0 expected=0
  set --
  if test -n "$revision"; then set -- "$@" --since "$revision"; fi
  if test -n "$ignored"; then set -- "$@" --ignore "$ignored"; fi
  if test -n "$requested"; then set -- "$@" "$requested"; fi
  if test "$quiet" = quiet; then set -- "$@" --quiet; fi
  PYTHONDONTWRITEBYTECODE=1 "$MDTOOL_LEGACY" refs --root "$location" --json "$@" > "$tmp/$name.old" 2> "$tmp/$name.olderr" || legacy_status=$?
  sh bootstrap/xsh-run "$triple" bootstrap/xsh-runtime.lock tools/mdtool/mdtool.xsh -- refs --root "$location" --json "$@" > "$tmp/$name.new" 2> "$tmp/$name.newerr" || native_status=$?
  case "$name" in invalid-*) expected=2;; esac
  if test "$legacy_status" != "$native_status" || test "$native_status" != "$expected"; then
    cat "$tmp/$name.olderr" "$tmp/$name.newerr" >&2
    printf '%s: expected %s, got legacy %s and native %s\n' "$name" "$expected" "$legacy_status" "$native_status" >&2; return 1
  fi
  diff -u "$tmp/$name.old" "$tmp/$name.new"
  case "$name" in invalid-*) ;; *) diff -u "$tmp/$name.olderr" "$tmp/$name.newerr";; esac
  printf '%s: status %s, %s findings, matched JSON and applicable summary\n' "$name" "$native_status" "$(wc -l < "$tmp/$name.new")"
}
sh bootstrap/xsh-run "$triple" bootstrap/xsh-runtime.lock --startup
check selected docs/one.md "" "" "$root" summary
grep '"target": "scripts/escape.sh"' "$tmp/selected.new"
! grep 'scripts/inside.sh' "$tmp/selected.new"
! grep 'docs/two.md' "$tmp/selected.new"
check alias docs/read-alias.md "" "" "$root" quiet
grep '"file": "docs/read-alias.md"' "$tmp/alias.new"
check reader site/guide.md "" "" "$root" quiet
grep '"severity": "note".*docs/site-missing.md' "$tmp/reader.new"
check since docs/one.md HEAD "" "$root" summary
! grep 'docs/old.md\|make target is not declared' "$tmp/since.new"
grep 'docs/new.md' "$tmp/since.new"
check ignore docs/one.md "" R006 "$root" quiet
! grep R006 "$tmp/ignore.new"
check invalid-path ../outside.sh "" "" "$root" quiet
check invalid-root "" "" "" "$tmp/absent" quiet

