#!/bin/sh
# Integration contract: omitting the flag requires both installed and native check to work.
# Native acceptance is self-contained. An externally supplied frozen shim enables raw differential.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd -P)
mode=''
case $# in
    0) ;;
    1) test "$1" = --oracle-only; mode=oracle ;;
    *) exit 2 ;;
esac
legacy=${MDTOOL_LEGACY:-}
test "$mode" != oracle || test -n "$legacy"
native=${MDTOOL_NATIVE:-}
case "$legacy" in ''|/*) ;; *) echo 'MDTOOL_LEGACY must be an absolute path' >&2; exit 2 ;; esac
case "$native" in ''|/*) ;; *) echo 'MDTOOL_NATIVE must be an absolute path' >&2; exit 2 ;; esac
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) exit 2 ;;
esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
repo="$tmp/audit"
mkdir -p "$repo/docs" "$repo/src" "$repo/manual" "$repo/web/docs" "$repo/web/static" "$tmp/bin"
export GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 PYTHONDONTWRITEBYTECODE=1
export XSH_MODULE_PATH="$root/tools/mdtool"
if test "$mode" != oracle && test -z "$native"; then
    sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
fi
# A launcher qualification must prewarm its own pin before entering this guard.
for helper in curl wget; do
    printf '%s\n' '#!/bin/sh' 'echo "network helper is not allowed after prewarm" >&2' 'exit 73' > "$tmp/bin/$helper"
    chmod +x "$tmp/bin/$helper"
done
PATH="$tmp/bin:$PATH"
export PATH

g() { git -C "$repo" "$@"; }
commit() {
    g add .
    g -c user.name=Test -c user.email=test@example.invalid commit -qm "$1"
}
paragraph() {
    i=0
    while test "$i" -lt 45; do
        printf 'duplicate%s ' "$i"
        i=$((i + 1))
    done
    printf '\n'
}
cat > "$repo/AGENTS.md" <<'MARKDOWN'
# Router

[Guide](docs/guide.md)
[Missing](docs/gone.md)
See the helper document `docs/router-only.md`.
MARKDOWN
printf '# Project\n\n## Testing\n' > "$repo/README.md"
cat > "$repo/docs/guide.md" <<'MARKDOWN'
# Guide

[Stable target](target.md#kept)

```sh
make nonexisting-target
```
MARKDOWN
printf '# Kept\n' > "$repo/docs/target.md"
printf 'verify:\n\t@true\n' > "$repo/Makefile"
paragraph > "$repo/a-copy.md"
cp "$repo/a-copy.md" "$repo/docs/guide-copy.md"
ln -s ../a-copy.md "$repo/docs/000-alias.md"
cat > "$repo/src/main.rs" <<'RUST'
let text = include_str!("../docs/guide-copy.md");
RUST
cat > "$repo/src/consumer.py" <<'PYTHON'
"""See docs/guide-copy.md."""
PYTHON
printf 'project = "fixture"\n' > "$repo/manual/conf.py"
printf 'Index\n=====\n\n.. toctree::\n\n   topic\n' > "$repo/manual/index.rst"
printf 'Topic\n=====\n\nSee :ref:`always-missing`.\n' > "$repo/manual/topic.rst"
printf 'export default {}\n' > "$repo/web/docusaurus.config.js"
printf '# Home\n\n[Route](/good#section)\n[Asset](/asset.svg)\n' > "$repo/web/docs/index.md"
printf '# Section\n' > "$repo/web/docs/good.md"
printf '<svg/>\n' > "$repo/web/static/asset.svg"
cat > "$repo/mdtool.json" <<'JSON'
{"version":1,"sphinx":[{"source":"manual"}],"sites":[{"root":"web","kind":"docusaurus"}],"docstrings":[{"path":"src/consumer.py","line":1,"text":"See docs/guide-copy.md."}]}
JSON
printf '// tracked but unreadable later\n' > "$repo/src/absent.rs"
g init -q
commit before
printf '# Changed\n' > "$repo/docs/target.md"
printf '"""See docs/guide-copy.md."""\n# See section 4.\n' > "$repo/src/consumer.py"
commit after
rm "$repo/src/absent.rs"
before_head=$(g rev-parse HEAD)
before_status=$(g status --porcelain=v1)
before_worktrees=$(g worktree list --porcelain)

run_native() {
    if test -n "$native"; then
        "$native" "$@"
    else
        "$root/dotfiles/base/.local/bin/mdtool" "$@"
    fi
}
capture() {
    name=$1
    want=$2
    shift 2
    if test "$name" != default; then set -- check "$@"; fi
    if test -n "$legacy"; then
        old=0
        (cd "$repo" && "$legacy" "$@") > "$tmp/$name.old.out" 2> "$tmp/$name.old.err" || old=$?
        if test "$old" -ne "$want"; then
            printf 'legacy check case %s: expected status %s, got %s\n' "$name" "$want" "$old" >&2
            cat "$tmp/$name.old.out" "$tmp/$name.old.err" >&2
            exit 1
        fi
    fi
    if test "$mode" = oracle; then return; fi
    new=0
    (cd "$repo" && run_native "$@") > "$tmp/$name.new.out" 2> "$tmp/$name.new.err" || new=$?
    if test "$new" -ne "$want"; then
        printf 'native check case %s: expected status %s, got %s\n' "$name" "$want" "$new" >&2
        cat "$tmp/$name.new.out" "$tmp/$name.new.err" >&2
        exit 1
    fi
    if test -n "$legacy"; then
        diff -u "$tmp/$name.old.out" "$tmp/$name.new.out"
        diff -u "$tmp/$name.old.err" "$tmp/$name.new.err"
    fi
}
capture full 1 --json --max-lines 2
capture default 1 --json --max-lines 2
proof=new
if test "$mode" = oracle; then proof=old; fi
cmp "$tmp/full.$proof.out" "$tmp/default.$proof.out"
cmp "$tmp/full.$proof.err" "$tmp/default.$proof.err"
capture scope 0 --json --quiet docs/guide-copy.md
capture history 1 --json --quiet --since HEAD^
capture grouped 1 --max-lines 2
capture verbose 1 --verbose --quiet --max-lines 2
capture bad-scope 2 --quiet docs/does-not-exist.md

# Assert stable observations independently of the legacy shim.
full="$tmp/full.$proof.out"
scope="$tmp/scope.$proof.out"
history="$tmp/history.$proof.out"
for code in L001 L002 L007 R002 C001 T002 T004 P001 P002 D001 IO01; do
    grep -F "\"code\": \"$code\"" "$full" >/dev/null
done
grep -F '"code": "L001"' "$full" | grep -F '"file": "AGENTS.md", "line": 4,' | grep -F '"target": "docs/gone.md"' >/dev/null
if grep -F '"code": "T004"' "$full" | grep -F '"file": "AGENTS.md", "line": 4,' | grep -F '"target": "docs/gone.md"'; then exit 1; fi
grep -F '"code": "T004"' "$full" | grep -F '"target": "docs/router-only.md"' >/dev/null
if grep -E '"code": "L[0-9]+' "$full" | grep -F '"file": "web/'; then exit 1; fi
grep -F '"code": "C001"' "$scope" | grep -F '"file": "src/main.rs"' | grep -F '"target": "docs/guide-copy.md"' >/dev/null
grep -F '"code": "P001"' "$scope" | grep -F '"file": "src/consumer.py"' | grep -F '"target": "docs/guide-copy.md"' >/dev/null
test "$(grep -c '"code": "D001"' "$scope")" -eq 1
grep -F '"code": "D001"' "$scope" | grep -F '"file": "a-copy.md"' | grep -F '"target": "docs/guide-copy.md:1-1"' >/dev/null
if grep -E '"severity": "error"|000-alias' "$scope"; then exit 1; fi
grep -F '"code": "IO01"' "$full" | grep -F '"file": "src/absent.rs"' | grep -F '"message": "file is missing or unreadable"' >/dev/null
grep -F '"code": "IO01"' "$scope" | grep -F '"file": "src/absent.rs"' | grep -F 'context file' >/dev/null
# Match exact history identities in unified file order, not just family membership.
sed -n 's/^{"code": "\([^"]*\)", "severity": "[^"]*", "file": "\([^"]*\)".*/\1 \2/p' "$history" > "$tmp/history-actual"
printf '%s\n' 'L002 docs/guide.md' 'IO01 src/absent.rs' 'P002 src/consumer.py' > "$tmp/history-expected"
diff -u "$tmp/history-expected" "$tmp/history-actual"
test "$(wc -l < "$history")" -eq 3
test "$(grep -c 'files checked:' "$tmp/full.$proof.err")" -eq 1
test ! -s "$tmp/scope.$proof.err"
test ! -s "$tmp/history.$proof.err"
grep -F 'error L001' "$tmp/grouped.$proof.out" >/dev/null
grep -F 'AGENTS.md:4:' "$tmp/verbose.$proof.out" >/dev/null
test ! -s "$tmp/bad-scope.$proof.out"
grep -F 'scope matches no files: docs/does-not-exist.md' "$tmp/bad-scope.$proof.err" >/dev/null
test "$(g rev-parse HEAD)" = "$before_head"
test "$(g status --porcelain=v1)" = "$before_status"
test "$(g worktree list --porcelain)" = "$before_worktrees"
if test "$mode" = oracle; then
    printf 'mdtool composite oracle fixture passed\n'
else
    printf 'mdtool composite installed/native CLI contract passed\n'
fi
