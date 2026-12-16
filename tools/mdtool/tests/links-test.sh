#!/bin/sh
set -eu
: "${MDTOOL_LEGACY:?set MDTOOL_LEGACY to the absolute installed shim in an independently frozen legacy checkout}"
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'mdtool links test: unsupported XSH host\n' >&2; exit 2 ;;
esac
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
mkdir -p "$scratch/repo/docs"
cat > "$scratch/repo/start.md" <<'MARKDOWN'
# İstanbul
[success](docs/target.md#known)
[success angle](<docs/space named.md#space> "Title")
[success self](#i%CC%87stanbul)
[external](https://example.invalid/broken)
[placeholder](URL)
[x](not-here.md) [x](docs/target.md#missing)
`[ignored](inside-code.md)` [x](docs/target.md#Known)
```markdown
[ignored](inside-fence.md)
```
    [ignored](indented-code.md)
é [x](docs/#known)
[x](alias.md)
[x](../outside.md)
MARKDOWN
printf '# Known\n# Second\n' > "$scratch/repo/docs/target.md"
printf '# Space\n' > "$scratch/repo/docs/space named.md"
printf '# Outside\n' > "$scratch/outside.md"
ln -s ../outside.md "$scratch/repo/alias.md"
printf '[valid](docs/target.md#known)\n' > "$scratch/repo/valid.md"
printf '[warning](docs/target.md#Known)\n' > "$scratch/repo/warning.md"
git -C "$scratch/repo" init -q
git -C "$scratch/repo" add docs start.md valid.md warning.md
# Bootstrap before recording stderr; a cold download is not mdtool output.
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
run_links() {
    XSH_MODULE_PATH="$root/tools/mdtool" sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" \
        "$root/tools/mdtool/mdtool.xsh" -- links --root "$scratch/repo" --verbose --quiet "$@"
}
cat > "$scratch/expected" <<'FINDINGS'
start.md:7:1: error L001 destination does not exist or escapes root: not-here.md
start.md:7:18: error L002 fragment does not exist; available: #known, #second: docs/target.md#missing
start.md:8:29: warn L009 fragment matches a heading only when case is ignored: docs/target.md#Known
start.md:13:3: error L002 directory has no fragment: docs/#known
start.md:14:1: error L001 destination does not exist or escapes root: alias.md
start.md:15:1: error L001 destination escapes root: ../outside.md
FINDINGS
status=0
run_links start.md > "$scratch/actual" 2> "$scratch/stderr" || status=$?
if test "$status" -ne 1; then cat "$scratch/stderr" >&2; exit 1; fi
cmp "$scratch/expected" "$scratch/actual"
if test -s "$scratch/stderr"; then cat "$scratch/stderr" >&2; exit 1; fi
run_links valid.md > "$scratch/actual"
test ! -s "$scratch/actual"
printf 'warning.md:1:1: warn L009 fragment matches a heading only when case is ignored: docs/target.md#Known\n' > "$scratch/expected"
run_links warning.md > "$scratch/actual"
cmp "$scratch/expected" "$scratch/actual"
printf 'mdtool ordinary Markdown links CLI passed\n'

# Isolate outputs from repository-wide context while verifying all formats.
mkdir "$scratch/report"
git -C "$scratch/report" init -q
n=10
while [ "$n" -gt 0 ]; do
    printf '[missing](missing-é.md)\n'
    n=$((n - 1))
done > "$scratch/report/report.md"
git -C "$scratch/report" add report.md
for mode in grouped verbose json; do
    set --
    case "$mode" in
        verbose) set -- --verbose ;;
        json) set -- --json ;;
    esac
    old_status=0
    "$MDTOOL_LEGACY" links --root "$scratch/report" report.md "$@" \
        > "$scratch/old-out" 2> "$scratch/old-err" || old_status=$?
    new_status=0
    XSH_MODULE_PATH="$root/tools/mdtool" sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" \
        "$root/tools/mdtool/mdtool.xsh" -- links --root "$scratch/report" report.md "$@" \
        > "$scratch/new-out" 2> "$scratch/new-err" || new_status=$?
    if test "$old_status" -ne 1 || test "$new_status" -ne 1; then
        cat "$scratch/old-err" "$scratch/new-err" >&2
        exit 1
    fi
    diff -u "$scratch/old-out" "$scratch/new-out"
    diff -u "$scratch/old-err" "$scratch/new-err"
done
printf 'mdtool ordinary Markdown report formats passed\n'
