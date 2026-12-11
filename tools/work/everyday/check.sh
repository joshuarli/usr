#!/bin/sh
# Exercise the ordinary commands in disposable, detached Git worktrees.
set -eu
cd "$(dirname "$0")"
: "${WORK_XSH:?set WORK_XSH to the usr-locked executable}"
launcher=$PWD/work
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
seed=$scratch/seed
git init -q "$seed"
git -C "$seed" config user.name 'Inert fixture'
git -C "$seed" config user.email fixture@example.invalid
git -C "$seed" config core.hooksPath /dev/null
git -C "$seed" remote add origin https://github.com/fixture/usr
mkdir -p "$seed/tools/work" "$seed/tickets"
cp fixture-check.txt "$seed/tools/work/"
cat > "$seed/tickets/WRK-1.json" <<'TICKET'
{
  "kind": "ticket",
  "ref": {"id": "WRK-1", "repo": "fixture/usr"},
  "scope": ["tools/work/fixture-check.txt"],
  "state": "open",
  "title": "Confirm the inert fixture input",
  "version": 2
}
TICKET
git -C "$seed" add tickets tools
git -C "$seed" commit -qm 'Seed inert registered check and scoped ticket'
base=$(git -C "$seed" rev-parse HEAD)

reject() {
    reason=$1
    shift
    status=0
    "$launcher" "$@" > "$scratch/refused.out" 2> "$scratch/refused.err" || status=$?
    test "$status" -ne 0
    test ! -s "$scratch/refused.out"
    grep -F -- "$reason" "$scratch/refused.err" > /dev/null
}

git -C "$seed" worktree add -q --detach "$scratch/journey" "$base"
cd "$scratch/journey"
test -z "$(git status --porcelain --untracked-files=all)"
printf '%s\n' "$ work capture 'A title is enough'"
"$launcher" capture 'A title is enough' > "$scratch/capture.json"
jq -c . "$scratch/capture.json"
id=$(jq -er '.ref.id' "$scratch/capture.json")
jq -e 'keys == ["kind","ref","state","title","version"] and .ref.repo == "fixture/usr" and .state == "open"' \
    "$scratch/capture.json" > /dev/null
test "$(git status --porcelain --untracked-files=all)" = "?? tickets/$id.json"
git status --porcelain --untracked-files=all
printf '%s\n' '$ work triage'
"$launcher" triage > "$scratch/triage.json"
jq -e --arg id "$id" 'length == 2 and any(.[]; .ref.id == $id and .status == "untriaged") and
    any(.[]; .ref.id == "WRK-1" and .status == "ready")' "$scratch/triage.json" > /dev/null
jq -c . "$scratch/triage.json"
reject 'ticket is untriaged' close "$id"
"$launcher" triage > "$scratch/triage-again.json"
cmp "$scratch/triage.json" "$scratch/triage-again.json"

# The harness records the capture to measure the close diff against its own base.
git add "tickets/$id.json"
git commit -qm 'Record fixture capture'
test "$(git diff-tree --no-commit-id --name-only -r HEAD)" = "tickets/$id.json"
revision=$(git rev-parse HEAD)
digest=$(sha256sum < tools/work/fixture-check.txt | cut -d ' ' -f 1)
printf '%s\n' '$ work close WRK-1'
"$launcher" close WRK-1 > "$scratch/close.json"
jq -c . "$scratch/close.json"
test "$(git status --porcelain --untracked-files=all)" = ' M tickets/WRK-1.json'
git status --porcelain --untracked-files=all
jq -e --arg rev "$revision" --arg sha "$digest" --slurpfile original "$seed/tickets/WRK-1.json" '
    .state == "closed" and .resolution == "accepted" and
    (del(.proof,.resolution) | .state = "open") == $original[0] and
    (.proof | .gate == "linux-fixture" and .tool == "fixture-check@1" and .target == "linux-x86-64" and
      .source_revision == $rev and .input_digest == $sha and .reference == ("sha256:" + $sha) and .result == "pass")
' "$scratch/close.json" > /dev/null
"$launcher" triage | jq -e 'any(.[]; .ref.id == "WRK-1" and .state == "closed" and .status == "not-eligible")' > /dev/null

git -C "$seed" worktree add -q --detach "$scratch/concurrent" "$base"
cd "$scratch/concurrent"
"$launcher" capture 'Same title' > "$scratch/first.json" &
first=$!
"$launcher" capture 'Same title' > "$scratch/second.json" &
second=$!
wait "$first"
wait "$second"
test "$(jq -r '.ref.id' "$scratch/first.json")" != "$(jq -r '.ref.id' "$scratch/second.json")"
test "$(git ls-files --others --exclude-standard | wc -l)" -eq 2
cp tickets/WRK-1.json tickets/duplicate.json
reject 'invalid or duplicate fixture ticket identity' triage
mkdir -p "$scratch/concurrent/nested"
(cd nested && reject 'disposable Git worktree root' capture 'Refuse nested checkout context')

git -C "$seed" worktree add -q --detach "$scratch/unverified" "$base"
cd "$scratch/unverified"
printf '%s\n' forged > tools/work/fixture-check.txt
reject 'registered inert check did not pass' close WRK-1
git diff --exit-code -- tickets
git restore --worktree -- tools/work/fixture-check.txt
jq --slurpfile closed "$scratch/close.json" '.proof = $closed[0].proof' tickets/WRK-1.json > "$scratch/injected.json"
cp "$scratch/injected.json" tickets/WRK-1.json
reject 'invalid fixture ticket state or proof' close WRK-1
cmp "$scratch/injected.json" tickets/WRK-1.json

# Wait for the real Linux flock in the close path, then alter its observed bytes.
git -C "$seed" worktree add -q --detach "$scratch/stale" "$base"
cd "$scratch/stale"
gitdir=$(git rev-parse --absolute-git-dir)
exec 9>"$gitdir/work-everyday.lock"
flock 9
(exec 9>&-; exec "$launcher" close WRK-1) > "$scratch/stale.out" 2> "$scratch/stale.err" &
pid=$!
waited=false
attempt=0
while [ "$attempt" -lt 100 ]; do
    attempt=$((attempt + 1))
    channels=$(cat /proc/"$pid"/task/*/wchan 2>/dev/null || :)
    case "$channels" in *locks_lock*|*flock*) waited=true; break ;; esac
    sleep 0.02
done
if "$waited"; then
    printf '\n' >> tickets/WRK-1.json
    cp tickets/WRK-1.json "$scratch/changed.json"
fi
flock -u 9
exec 9>&-
status=0
wait "$pid" || status=$?
test "$waited" = true
test "$status" -eq 1
test ! -s "$scratch/stale.out"
grep -F 'stale record fingerprint' "$scratch/stale.err"
cmp "$scratch/changed.json" tickets/WRK-1.json
printf '%s\n' 'Everyday fixture checks passed'
