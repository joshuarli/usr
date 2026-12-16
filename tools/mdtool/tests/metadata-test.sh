#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'mdtool metadata test: unsupported XSH host\n' >&2; exit 2 ;;
esac
export XSH_MODULE_PATH="$root/tools/mdtool"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/metadata-test.xsh"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/anchors-test.xsh"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/rst-test.xsh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
mkdir -p "$scratch/root/child"
printf '# Guide\n' > "$scratch/root/child/guide.md"
printf '%s\n' 'outside' > "$scratch/outside.md"
printf 'a\000b' > "$scratch/root/binary.md"
: > "$scratch/root/empty.md"
dd if=/dev/zero of="$scratch/root/large.md" bs=1048576 count=3 2>/dev/null
ln -s child/guide.md "$scratch/root/alias.md"
ln -s child "$scratch/root/link-directory"
ln -s ../outside.md "$scratch/root/outside.md"
mkfifo "$scratch/root/pipe.md"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/source-test.xsh" -- "$scratch/root"
run_anchors() {
    sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/mdtool.xsh" -- anchors "$@"
}
mkdir -p "$scratch/checkout/.vitepress" "$scratch/checkout/target"
: > "$scratch/checkout/.vitepress/config.ts"
printf '# 4: Café\n' > "$scratch/checkout/a.md"
printf '# new\n' > "$scratch/checkout/untracked.md"
printf '# skip this\n' > "$scratch/checkout/target/skipped.md"
git -C "$scratch/checkout" init -q
git -C "$scratch/checkout" add -f .vitepress/config.ts a.md
printf 'a.md:1\t1\t_4-cafe\t4: Café\n' > "$scratch/expected"
run_anchors --root "$scratch/checkout" . > "$scratch/actual"
cmp "$scratch/expected" "$scratch/actual"
printf 'untracked.md:1\t1\tnew\tnew\n' > "$scratch/expected"
run_anchors --root "$scratch/checkout" untracked.md > "$scratch/actual"
cmp "$scratch/expected" "$scratch/actual"
if run_anchors --root "$scratch/checkout" ../outside.md > "$scratch/actual" 2> "$scratch/error"; then
    printf 'mdtool anchors accepted an out-of-root scope\n' >&2
    exit 1
else
    test "$?" -eq 2
fi
test ! -s "$scratch/actual"
printf 'mdtool anchors CLI passed\n'

mkdir -p "$scratch/plain"
printf '# İstanbul\n# ΟΣ\n# Café\n' > "$scratch/plain/unicode.md"
printf 'unicode.md:1\t1\ti\314\207stanbul\tİstanbul\nunicode.md:2\t1\tοσ\tΟΣ\nunicode.md:3\t1\tcafé\tCafé\n' > "$scratch/expected"
run_anchors --root "$scratch/plain" unicode.md > "$scratch/actual"
cmp "$scratch/expected" "$scratch/actual"
printf 'mdtool ordinary Unicode slug parity passed\n'

# Metadata input is optional, but never silently skipped when malformed,
# a symlink, a FIFO or over the bounded read limit.
mkdir "$scratch/metadata"
run_metadata() {
    sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" \
      "$here/metadata-source-test.xsh" -- "$scratch/metadata" "$1"
}
run_metadata empty
printf '%s\n' '{"version":1,"sphinx":[{"source":"docs"}],"docstrings":[{"path":"a.py","line":7,"text":"See docs/index.rst"}]}' > "$scratch/metadata/mdtool.json"
run_metadata valid
printf '{' > "$scratch/metadata/mdtool.json"
run_metadata refused
rm "$scratch/metadata/mdtool.json"
printf '%s\n' '{"version":1}' > "$scratch/outside.json"
ln -s ../outside.json "$scratch/metadata/mdtool.json"
run_metadata refused
rm "$scratch/metadata/mdtool.json"
mkfifo "$scratch/metadata/mdtool.json"
run_metadata refused
rm "$scratch/metadata/mdtool.json"
dd if=/dev/zero of="$scratch/metadata/mdtool.json" bs=1048576 count=3 2>/dev/null
run_metadata refused
printf 'mdtool bounded metadata reads passed\n'
