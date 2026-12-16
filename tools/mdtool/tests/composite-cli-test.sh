#!/bin/sh
# Integration contract: omitting the flag requires both installed and native check to work.
# --oracle-only witnesses the fixture before the dispatcher gains composite check.
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd -P)
mode=''
case $# in
    0) ;;
    1) test "$1" = --oracle-only; mode=oracle ;;
    *) exit 2 ;;
esac
legacy=${MDTOOL_LEGACY:?set MDTOOL_LEGACY to the absolute installed shim in an independently frozen legacy checkout}
native=${MDTOOL_NATIVE:-}
case "$legacy" in /*) ;; *) echo 'MDTOOL_LEGACY must be an absolute path' >&2; exit 2 ;; esac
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
        sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" \
            "$root/tools/mdtool/mdtool.xsh" -- "$@"
    fi
}
capture() {
    name=$1
    want=$2
    shift 2
    if test "$name" != default; then set -- check "$@"; fi
    old=0
    (cd "$repo" && "$legacy" "$@") > "$tmp/$name.old.out" 2> "$tmp/$name.old.err" || old=$?
    if test "$old" -ne "$want"; then
        printf 'legacy check case %s: expected status %s, got %s\n' "$name" "$want" "$old" >&2
        cat "$tmp/$name.old.out" "$tmp/$name.old.err" >&2
        exit 1
    fi
    if test "$mode" = oracle; then return; fi
    new=0
    (cd "$repo" && run_native "$@") > "$tmp/$name.new.out" 2> "$tmp/$name.new.err" || new=$?
    if test "$new" -ne "$want"; then
        printf 'native check case %s: expected status %s, got %s\n' "$name" "$want" "$new" >&2
        cat "$tmp/$name.new.out" "$tmp/$name.new.err" >&2
        exit 1
    fi
    diff -u "$tmp/$name.old.out" "$tmp/$name.new.out"
    diff -u "$tmp/$name.old.err" "$tmp/$name.new.err"
}
capture full 1 --json --max-lines 2
capture default 1 --json --max-lines 2
cmp "$tmp/full.old.out" "$tmp/default.old.out"
cmp "$tmp/full.old.err" "$tmp/default.old.err"
capture scope 0 --json --quiet docs/guide-copy.md
capture history 1 --json --quiet --since HEAD^
capture grouped 1 --max-lines 2
capture verbose 1 --verbose --quiet --max-lines 2
capture bad-scope 2 --quiet docs/does-not-exist.md

# Frozen semantic witnesses keep a shared regression from passing the differential.
python3 - "$tmp" <<'PYTHON'
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])
def lines(name):
    return [json.loads(line) for line in (root / f"{name}.old.out").read_text().splitlines()]

full = lines("full")
codes = {f["code"] for f in full}
assert {"L001", "L002", "L007", "R002", "C001", "T002", "T004", "P001", "P002", "D001"} <= codes, full
assert any(f["code"] == "L001" and f["file"] == "AGENTS.md" and f["line"] == 4 and f["target"] == "docs/gone.md" for f in full), full
assert not any(f["code"] == "T004" and f["file"] == "AGENTS.md" and f["line"] == 4 and f["target"] == "docs/gone.md" for f in full), full
assert any(f["code"] == "T004" and f["target"] == "docs/router-only.md" for f in full), full
assert not any(f["file"].startswith("web/") and f["code"].startswith("L") for f in full), full
scope = lines("scope")
assert any(f["code"] == "C001" and f["file"] == "src/main.rs" and f["target"] == "docs/guide-copy.md" for f in scope), scope
assert any(f["code"] == "P001" and f["file"] == "src/consumer.py" and f["target"] == "docs/guide-copy.md" for f in scope), scope
assert [(f["file"], f["target"]) for f in scope if f["code"] == "D001"] == [("a-copy.md", "docs/guide-copy.md:1-1")], scope
assert not any(f["severity"] == "error" or "000-alias" in f["target"] for f in scope), scope
assert any(f["code"] == "IO01" and f["file"] == "src/absent.rs" and f["message"] == "file is missing or unreadable" for f in full), full
assert any(f["code"] == "IO01" and f["file"] == "src/absent.rs" and "context file" in f["message"] for f in scope), scope
history = lines("history")
assert { (f["code"], f["file"]) for f in history } == {("L002", "docs/guide.md"), ("P002", "src/consumer.py"), ("IO01", "src/absent.rs")}, history
assert (root / "full.old.err").read_text().count("files checked:") == 1
assert "error L001" in (root / "grouped.old.out").read_text()
assert "AGENTS.md:4:" in (root / "verbose.old.out").read_text()
assert (root / "bad-scope.old.out").stat().st_size == 0
assert "scope matches no files: docs/does-not-exist.md" in (root / "bad-scope.old.err").read_text()
PYTHON
test "$(g rev-parse HEAD)" = "$before_head"
test "$(g status --porcelain=v1)" = "$before_status"
test "$(g worktree list --porcelain)" = "$before_worktrees"
if test "$mode" = oracle; then
    printf 'mdtool composite oracle fixture passed\n'
else
    printf 'mdtool composite installed/native CLI contract passed\n'
fi
