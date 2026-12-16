#!/bin/sh
set -eu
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
    (cd "$workdir" && python3 "$root/tools/mdtool/src/mdtool.py" "$command" "$@") \
        > "$tmp/old" 2> "$tmp/old-err" || old=$?
    new=0
    (cd "$workdir" && sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" \
        "$root/tools/mdtool/${command}_cli.xsh" -- "$@") \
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
