#!/bin/sh
set -eu

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd)
work_root="$repo_root/.work/tmp"
mkdir -p "$work_root"
test_root=$(mktemp -d "$work_root/gh-cancel-pr-runs.XXXXXX")
trap 'rm -rf "$test_root"' 0
trap 'exit 1' HUP INT TERM

for flag in -h --help; do
    help=$(HOME="$test_root" TMPDIR="$test_root" sh "$repo_root/dotfiles/base/.local/bin/gh-cancel-pr-runs" "$flag")
    printf '%s\n' "$help" | grep -Fxq 'Examples:'
    printf '%s\n' "$help" | grep -Fxq '  gh-cancel-pr-runs --repo owner/name feature'
    printf '%s\n' "$help" | grep -Fq -- '--repo OWNER/NAME'
done

mock_bin="$test_root/bin"
mkdir -p "$mock_bin"
cat > "$mock_bin/gh" <<'EOF'
#!/bin/sh
case "$1 $2" in
    "pr view")
        if [ "${GH_PR_VIEW_STATUS:-0}" -ne 0 ]; then
            printf '%s\n' 'lookup diagnostic' >&2
            exit "$GH_PR_VIEW_STATUS"
        fi
        if [ "${GH_PR_VIEW_EMPTY:-0}" -eq 1 ]; then
            exit 0
        fi
        printf '%s\n' commit-sha
        ;;
    "run list")
        [ "${GH_RUN_LIST_STATUS:-0}" -eq 0 ] || exit "$GH_RUN_LIST_STATUS"
        # gh lists 20 runs unless it is given a limit.
        limit=20
        while [ "$#" -gt 0 ]; do
            [ "$1" != --limit ] || limit=$2
            shift
        done
        n=0
        while [ "$n" -lt "${GH_RUNS:-0}" ] && [ "$n" -lt "$limit" ]; do
            n=$((n + 1))
            printf '%s\n' "$n"
        done
        ;;
    "run cancel")
        ;;
    *)
        exit 64
        ;;
esac
EOF
chmod +x "$mock_bin/gh"

if output=$(PATH="$mock_bin:$PATH" GH_PR_VIEW_STATUS=29 \
    sh "$repo_root/dotfiles/base/.local/bin/gh-cancel-pr-runs" \
    --repo owner/name 2>&1); then
    status=0
else
    status=$?
fi
[ "$status" -eq 29 ] || {
    printf 'failed gh pr view exited %s instead of 29\n%s\n' "$status" "$output" >&2
    exit 1
}
[ "$output" = 'lookup diagnostic' ] || {
    printf 'unexpected output for a failed PR lookup:\n%s\n' "$output" >&2
    exit 1
}

if output=$(PATH="$mock_bin:$PATH" GH_PR_VIEW_EMPTY=1 \
    sh "$repo_root/dotfiles/base/.local/bin/gh-cancel-pr-runs" \
    --repo owner/name 2>&1); then
    status=0
else
    status=$?
fi
[ "$status" -eq 1 ] || {
    printf 'empty successful gh pr view exited %s instead of 1\n%s\n' "$status" "$output" >&2
    exit 1
}
[ "$output" = 'error: no PR found for current branch in owner/name' ] || {
    printf 'unexpected output for an empty successful lookup:\n%s\n' "$output" >&2
    exit 1
}

if output=$(PATH="$mock_bin:$PATH" GH_RUN_LIST_STATUS=37 \
    sh "$repo_root/dotfiles/base/.local/bin/gh-cancel-pr-runs" \
    --repo owner/name 2>&1); then
    status=0
else
    status=$?
fi
[ "$status" -eq 37 ] || {
    printf 'failed gh run list exited %s instead of 37\n%s\n' "$status" "$output" >&2
    exit 1
}

output=$(PATH="$mock_bin:$PATH" GH_RUN_LIST_STATUS=0 \
    sh "$repo_root/dotfiles/base/.local/bin/gh-cancel-pr-runs" \
    --repo owner/name 2>&1)
[ "$output" = 'no active runs found for commit-sha' ] || {
    printf 'unexpected output for an empty successful list:\n%s\n' "$output" >&2
    exit 1
}

output=$(PATH="$mock_bin:$PATH" GH_RUNS=25 \
    sh "$repo_root/dotfiles/base/.local/bin/gh-cancel-pr-runs" \
    --repo owner/name 2>&1)
[ "$(printf '%s\n' "$output" | grep -c '^cancelling run ')" -eq 25 ] || {
    printf 'not all 25 active runs were cancelled:\n%s\n' "$output" >&2
    exit 1
}
