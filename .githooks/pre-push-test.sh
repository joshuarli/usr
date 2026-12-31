#!/bin/sh
set -eu

hook="$PWD/.githooks/pre-push"
work=$(mktemp -d "${TMPDIR:?}/pre-push.XXXXXX")
trap 'rm -rf "$work"' 0
trap 'exit 1' HUP INT TERM
nfailed=0

git_t() {
    git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"
}

repo=$work/repo
git init -q -b main "$repo"
cd "$repo"
cat > sync <<'EOF'
#!/bin/sh
echo "$*${GIT_DIR+ GIT_DIR=$GIT_DIR}${USR_HOOK_RELEASE_PENDING:+ release-pending}" >> "$SYNC_LOG"
exit "$SYNC_EXIT"
EOF
git_t add sync
git_t commit -q -m one
first=$(git rev-parse HEAD)
git update-ref refs/remotes/origin/main "$first"
git_t checkout -q -b topic
git_t commit -q --allow-empty -m two
second=$(git rev-parse HEAD)
git_t commit -q --allow-empty -m three
third=$(git rev-parse HEAD)
zero=0000000000000000000000000000000000000000

# run <description> <wanted exit> <wanted sync calls, one per line> <sync exit> <stdin>
run() {
    : > "$work/log"
    got=0
    printf '%s\n' "$5" | SYNC_LOG="$work/log" SYNC_EXIT="$4" sh "$hook" origin url >/dev/null 2>&1 || got=$?
    calls=$(cat "$work/log")
    if [ "$got" = "$2" ] && [ "$calls" = "$3" ]; then
        printf 'ok: %s\n' "$1"
    else
        printf 'FAIL: %s (wanted exit %s with [%s], got %s with [%s])\n' "$1" "$2" "$3" "$got" "$calls"
        nfailed=$((nfailed + 1))
    fi
}

run 'an update checks what differs from both the remote sha and origin/main' 0 "check --changed --base $second --base $first" 0 "refs/heads/topic $third refs/heads/topic $second"
run 'a new branch checks from the merge base with origin/main' 0 "check --changed --base $first" 0 "refs/heads/topic $third refs/heads/topic $zero"
run 'a failing check fails the push' 1 "check --changed --base $second --base $first" 1 "refs/heads/topic $third refs/heads/topic $second"
run 'a deletion runs no check' 0 '' 1 "(delete) $zero refs/heads/topic $second"
run 'feature source pushes still run checks' 0 "check --changed --base $first release-pending" 0 "refs/heads/topic $third refs/heads/feat/hook $zero"
run 'fix pushes propagate suite failures' 1 "check --changed --base $second --base $first release-pending" 1 "refs/heads/topic $third refs/heads/fix/hook $second"
run 'main always checks the pin' 0 "check --changed --base $second --base $first" 0 "refs/heads/topic $third refs/heads/main $second"
run 'a push of a ref that is not checked out fails without a check' 1 '' 0 "refs/heads/topic $second refs/heads/topic $first"
run 'every pushed ref is checked' 0 "check --changed --base $first --base $first
check --changed --base $second --base $first" 0 "refs/heads/topic $third refs/heads/a $first
refs/heads/topic $third refs/heads/b $second"

GIT_DIR=$(git rev-parse --absolute-git-dir) GIT_WORK_TREE=$repo; export GIT_DIR GIT_WORK_TREE
run 'checks run without the git environment a linked worktree hook inherits' 0 "check --changed --base $second --base $first" 0 "refs/heads/topic $third refs/heads/topic $second"
unset GIT_DIR GIT_WORK_TREE

unknown=1234567890123456789012345678901234567890
run 'an update whose remote sha is not local fails without a check' 1 '' 0 "refs/heads/topic $third refs/heads/topic $unknown"

mkdir -p tools/sync
printf '{}\n' > tools/sync/usr-hook.pin.json
git_t add tools/sync/usr-hook.pin.json
git_t commit -q -m pin
fourth=$(git rev-parse HEAD)
run 'a pin update must match the sources' 0 "check --changed --base $third --base $first" 0 "refs/heads/topic $fourth refs/heads/feat/hook $third"
git_t checkout -q --detach "$third"
git update-ref -d refs/remotes/origin/main
run 'an update with no origin/main checks from the remote sha' 0 "check --changed --base $second" 0 "refs/heads/topic $third refs/heads/topic $second"
run 'a new branch with no origin/main fails without a check' 1 '' 0 "refs/heads/topic $third refs/heads/topic $zero"

echo "testing finished."
[ "$nfailed" -eq 0 ]
