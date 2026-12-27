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
repo="$tmp/repo"
mkdir -p "$repo/docs/nested"
printf '# Root\n' > "$repo/README.md"
printf '# Tracked\n[broken](missing.md)\n' > "$repo/docs/tracked.md"
printf '# Sparse\n[bad sparse](sparse-missing.md)\n' > "$repo/docs/sparse.md"
printf '# Nested\n' > "$repo/docs/nested/topic.md"
printf 'docs/ignored.md\n' > "$repo/.gitignore"
git -C "$repo" init -q
git -C "$repo" add .
git -C "$repo" update-index --skip-worktree docs/sparse.md
printf '# New\n[broken](absent.md)\n' > "$repo/docs/new.md"
printf '# Ignored\n' > "$repo/docs/ignored.md"
export XSH_MODULE_PATH="$root/tools/mdtool"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
compare() {
    workdir=$1
    command=$2
    shift 2
    old=0
    (cd "$workdir" && "$MDTOOL_LEGACY" "$command" "$@") \
        > "$tmp/old" 2> "$tmp/old-err" || old=$?
    new=0
    (cd "$workdir" && sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" \
        "$root/tools/mdtool/mdtool.xsh" -- "$command" "$@") \
        > "$tmp/new" 2> "$tmp/new-err" || new=$?
    if test "$old" -ne "$new"; then cat "$tmp/old-err" "$tmp/new-err" >&2; exit 1; fi
    diff -u "$tmp/old" "$tmp/new"
    diff -u "$tmp/old-err" "$tmp/new-err"
}
compare "$repo/docs/nested" anchors docs ./docs/nested docs/nested/..
compare "$repo/docs/nested" anchors --root "$repo/docs" --untracked .
compare "$repo/docs/nested" anchors docs/new.md
compare "$repo/docs/nested" links --quiet --json docs docs/nested
compare "$repo/docs/nested" links --quiet --json --untracked docs
compare "$repo/docs/nested" links --quiet --json docs/new.md
compare "$repo/docs/nested" links --quiet --json docs/sparse.md
compare "$repo/docs/nested" links --quiet --json ../../escape
compare "$repo/docs/nested" links --root "$repo/README.md" --quiet --json .
printf 'mdtool shared repository scope parity passed\n'

history="$tmp/history"
mkdir -p "$history/docs"
printf '# Unchanged\n[anchor](target.md#kept)\n' > "$history/docs/untouched.md"
printf '# Kept\n' > "$history/docs/target.md"
printf '[moved old issue](already-missing.md)\n' > "$history/docs/moved.md"
printf '[old issue fixed](fixed-missing.md)\n' > "$history/docs/fixed.md"
git -C "$history" init -q
git -C "$history" add .
git -C "$history" -c user.name=Test -c user.email=test@example.invalid commit -qm base
printf '# Different heading\n' > "$history/docs/target.md"
printf '# Moved existing issue\n\n[moved old issue](already-missing.md)\n' > "$history/docs/moved.md"
printf '# Fixed\n' > "$history/docs/fixed.md"
printf '[new issue](untracked-missing.md)\n' > "$history/docs/new.md"
zero=$(git -C "$history" status --porcelain=v1)
compare "$history/docs" links --since HEAD --quiet --json docs
test "$(wc -l < "$tmp/new")" -eq 1
grep -F 'docs/untouched.md' "$tmp/new" >/dev/null
compare "$history/docs" links --since=HEAD --untracked --quiet --json docs
test "$(wc -l < "$tmp/new")" -eq 2
grep -F 'docs/new.md' "$tmp/new" >/dev/null
test "$(git -C "$history" status --porcelain=v1)" = "$zero"
mkdir "$tmp/standalone"
compare "$tmp/standalone" links --since HEAD --quiet --json
printf 'mdtool historical findings selection parity passed\n'

sphinx_history="$tmp/sphinx-history"
mkdir -p "$sphinx_history/docs"
printf 'project = "fixture"\n' > "$sphinx_history/docs/conf.py"
cat > "$sphinx_history/docs/index.rst" <<'RST'
Index
=====

.. toctree::

   start
   labels

.. include:: /included.rst
RST
cat > "$sphinx_history/docs/start.rst" <<'RST'
Start
=====

See :ref:`known-before` and :ref:`always-missing`.
RST
printf '.. _known-before:\n\nLabels\n======\n' > "$sphinx_history/docs/labels.rst"
printf 'Included only\n=============\n' > "$sphinx_history/docs/included.rst"
printf 'Reached later\n=============\n' > "$sphinx_history/docs/reached-later.rst"
printf 'Persistent orphan\n=================\n' > "$sphinx_history/docs/persistent-orphan.rst"
git -C "$sphinx_history" init -q
git -C "$sphinx_history" add .
git -C "$sphinx_history" -c user.name=Test -c user.email=test@example.invalid commit -qm 'legacy metadata'
printf '%s\n' '{"version":1,"sphinx":[{"source":"docs"}]}' > "$sphinx_history/mdtool.json"
git -C "$sphinx_history" add mdtool.json
git -C "$sphinx_history" -c user.name=Test -c user.email=test@example.invalid commit -qm 'explicit metadata'
cat > "$sphinx_history/docs/index.rst" <<'RST'
Index
=====

.. toctree::

   start
   labels
   reached-later
RST
printf '.. _new-label:\n\nLabels\n======\n' > "$sphinx_history/docs/labels.rst"
sphinx_before=$(git -C "$sphinx_history" status --porcelain=v1)
compare "$sphinx_history/docs" links --since HEAD --quiet --json docs
test "$(wc -l < "$tmp/new")" -eq 2
grep -F 'docs/start.rst' "$tmp/new" >/dev/null
grep -F 'docs/included.rst' "$tmp/new" >/dev/null
test "$(git -C "$sphinx_history" status --porcelain=v1)" = "$sphinx_before"
status=0
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" \
    "$root/tools/mdtool/mdtool.xsh" -- links --root "$sphinx_history" --since HEAD^ --json --quiet docs \
    > "$tmp/legacy-out" 2> "$tmp/legacy-error" || status=$?
test "$status" -eq 2
test ! -s "$tmp/legacy-out"
grep -F 'historical Sphinx project needs explicit mdtool.json; not reading docs/conf.py' "$tmp/legacy-error" >/dev/null
printf 'mdtool historical Sphinx findings parity passed\n'

site_checkout="$tmp/site-routes"
mkdir -p "$site_checkout/web/docs" "$site_checkout/web/static"
printf 'export default {}\n' > "$site_checkout/web/docusaurus.config.js"
printf '%s\n' '{"version":1,"sites":[{"root":"web","kind":"docusaurus"}]}' > "$site_checkout/mdtool.json"
printf '# Known\n\n## Other\n' > "$site_checkout/web/docs/guide.md"
printf '<svg/>\n' > "$site_checkout/web/static/asset.svg"
printf '# Outside\n' > "$site_checkout/sibling.md"
cat > "$site_checkout/web/docs/index.md" <<'MARKDOWN'
# Start

[Absolute](/guide#known)
[Relative](guide.html#known)
[Asset](/asset.svg)
[Case mismatch](Guide.md)
[Case fragment](/guide#Known)
[Missing anchor](/guide#formerly-missing)
[No GitHub top shortcut](/guide#top)
[No inferred untracked route](/unstaged#thing)
MARKDOWN
git -C "$site_checkout" init -q
git -C "$site_checkout" add .
git -C "$site_checkout" -c user.name=Test -c user.email=test@example.invalid commit -qm 'declared site'
printf '# Thing\n' > "$site_checkout/web/docs/unstaged.md"
compare "$site_checkout" links --json --quiet web/docs
if test "$(wc -l < "$tmp/new")" -ne 5; then cat "$tmp/new" >&2; exit 1; fi
grep -F '"code": "L003"' "$tmp/new" >/dev/null
compare "$site_checkout" links --json --quiet --untracked web/docs
if test "$(wc -l < "$tmp/new")" -ne 4; then cat "$tmp/new" >&2; exit 1; fi
printf '# Changed\n\n## Other\n' > "$site_checkout/web/docs/guide.md"
compare "$site_checkout" links --since HEAD --json --quiet web/docs
if test "$(wc -l < "$tmp/new")" -ne 3; then cat "$tmp/new" >&2; exit 1; fi
grep -F '"target": "/guide#known"' "$tmp/new" >/dev/null
mkdir -p "$site_checkout/web/docs/sub"
printf '# Nested target\n' > "$site_checkout/web/docs/sub/page.md"
git -C "$site_checkout" add web/docs/sub/page.md
printf '%s\n' '{"version":1,"sites":[{"root":"web","kind":"docusaurus"},{"root":"web/docs/sub","kind":"vitepress"}]}' > "$site_checkout/mdtool.json"
printf '\n[Other site](/sibling#outside)\n[Nested site](/sub/page#nested-target)\n' >> "$site_checkout/web/docs/index.md"
status=0
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/mdtool.xsh" -- links \
    --root "$site_checkout" --json --quiet web/docs > "$tmp/site" || status=$?
test "$status" -eq 1
grep -F '"code": "L001"' "$tmp/site" | grep -F '"target": "/sibling#outside"' >/dev/null
grep -F '"code": "L001"' "$tmp/site" | grep -F '"target": "/sub/page#nested-target"' >/dev/null
printf 'mdtool declared site route and historical findings parity passed\n'
