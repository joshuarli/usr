#!/bin/sh
# Replay an actual disposable close and read it through the independent Git boundary.
set -eu
cd "$(dirname "$0")"
: "${WORK_XSH:?set WORK_XSH to the absolute path of the verified usr XSH runtime}"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
export GIT_AUTHOR_DATE=2026-12-11T00:00:00Z GIT_COMMITTER_DATE=2026-12-11T00:00:00Z

work=$PWD/../work
seed=$scratch/seed
closed=$scratch/closed
git init -q --object-format=sha1 "$seed"
git -C "$seed" config user.name 'Compact proof fixture'
git -C "$seed" config user.email fixture@example.invalid
git -C "$seed" config core.hooksPath /dev/null
git -C "$seed" config commit.gpgsign false
git -C "$seed" config core.autocrlf false
git -C "$seed" remote add origin https://github.com/fixture/usr
mkdir -p "$seed/tools/work"
cp -R ../compact/standalone "$seed/tickets"
cp ../everyday/fixture-check.txt "$seed/tools/work/"
git -C "$seed" add tickets tools
git -C "$seed" commit -qm 'Seed compact proof fixture'
source=$(git -C "$seed" rev-parse HEAD)
git -C "$seed" worktree add -q --detach "$closed" "$source"
everyday=$PWD/../everyday/work
(cd "$closed" && "$everyday" close WRK-1) > "$scratch/close.json"
test "$(git -C "$closed" status --porcelain --untracked-files=all)" = " M tickets/WRK-1.json"
cmp expected-close.json "$scratch/close.json"
git -C "$closed" add tickets/WRK-1.json
git -C "$closed" commit -qm 'Record the one-file fixture close'
catalog=$(git -C "$closed" rev-parse HEAD)
test "$(git -C "$closed" diff-tree --no-commit-id --name-only -r HEAD)" = tickets/WRK-1.json
gitdir=$(git -C "$seed" rev-parse --absolute-git-dir)

query() {
    "$work" snapshot-v2 --source fixture/usr "$catalog" --fixture-proof "$gitdir" "$@"
}

reject() {
    reject_status 1 "$@"
}

reject_status() {
    expected_status=$1
    shift
    message=$1
    shift
    status=0
    "$@" > "$scratch/refused.out" 2> "$scratch/refused.err" || status=$?
    if test "$status" != "$expected_status" || test -s "$scratch/refused.out" ||
        ! grep -Fq -- "$message" "$scratch/refused.err"; then
        printf 'Expected refusal: %s\n' "$message" >&2
        cat "$scratch/refused.err" >&2
        return 1
    fi
}

query "$source" "$closed/tickets" > "$scratch/first.json"
query "$source" "$closed/tickets" > "$scratch/second.json"
cmp expected-snapshot.json "$scratch/first.json"
cmp "$scratch/first.json" "$scratch/second.json"
test -z "$(git -C "$closed" status --porcelain --untracked-files=all)"

# A pasted equivalent receipt in either record format cannot authenticate itself.
candidate=$scratch/candidate
cp -R "$closed/tickets" "$candidate"
jq .proof "$candidate/WRK-1.json" > "$candidate/pasted-evidence.json"
cp ../fixtures/gate-linux-fixture.json "$candidate/pasted-gate.json"
reject 'independently locked claim' "$work" snapshot-v2 --source fixture/usr "$catalog" "$candidate"
mismatch='compact receipt or scope differs from verified fixture evidence'
for mutation in '
    .scope = ["tools/work/other.txt"]' '
    .proof.scope = ["tools/work/other.txt"]' '
    .proof.target = "linux-arm64"' '
    .proof.input_digest = ("a" * 64)' '
    .proof.reference = ("sha256:" + ("b" * 64))' '
    .proof.reference = "https://example.invalid/pasted"' '
    .proof.tool = "fixture-check@2"' '
    .proof.result = "skipped"' '
    .gate_ids = ["other-gate"]'
do
    jq "$mutation" "$closed/tickets/WRK-1.json" > "$candidate/WRK-1.json"
    reject "$mismatch" query "$source" "$candidate"
done
cp "$closed/tickets/WRK-1.json" "$candidate/WRK-1.json"

# Select another real commit with the same tree. Its producer evidence is valid
# for that commit and stale for the embedded receipt from the original source.
git -C "$seed" commit -q --allow-empty -m 'Advance the trusted source'
alternate=$(git -C "$seed" rev-parse HEAD)
test "$source" != "$alternate"
test "$(git -C "$seed" rev-parse "$source^{tree}")" = "$(git -C "$seed" rev-parse "$alternate^{tree}")"
reject "$mismatch" query "$alternate" "$candidate"
printf '%s\n' 'xxxxxxxy-fixture-check-v1' > "$seed/tools/work/fixture-check.txt"
git -C "$seed" commit -qam 'Replace the checked input'
reject 'registered inert check did not pass' query "$(git -C "$seed" rev-parse HEAD)" "$candidate"
git -C "$seed" rm -q tools/work/fixture-check.txt
git -C "$seed" commit -qm 'Remove the registered artifact'
reject 'unknown registered fixture artifact' query "$(git -C "$seed" rev-parse HEAD)" "$candidate"

# Make acceptance observable through the normal edge resolver.
jq '.ref.id = "WRK-2" | .title = "Check the local prerequisite" |
    .depends_on = [{repo:"fixture/usr",id:"WRK-1"}]' \
    ../compact/standalone/WRK-1.json > "$candidate/WRK-2.json"
query "$source" "$candidate" |
    jq -e '.tickets[] | select(.ref.id == "WRK-2") | .readiness == {status:"ready",reasons:[]}' > /dev/null
jq '.depends_on = [{repo:"fixture/usr",id:"WRK-99"}]' "$closed/tickets/WRK-1.json" > "$candidate/WRK-1.json"
query "$source" "$candidate" | jq -e '
    (.tickets[] | select(.ref.id == "WRK-1") | [.readiness.reasons[].code] == ["dependency-missing","ticket-closed"]) and
    (.tickets[] | select(.ref.id == "WRK-2") | [.readiness.reasons[].code] == ["dependency-unaccepted"])
' > /dev/null
cp "$closed/tickets/WRK-1.json" "$candidate/WRK-1.json"

# B1 and B2 are independently loaded catalogs. The A1 catalog and proof stay
# byte-identical when the external accepted prerequisite becomes invalid.
remote=$scratch/remote
mkdir "$remote"
jq '.repo = "fixture/elsewhere"' ../fixtures/project.json > "$remote/project.json"
jq '.required_tickets = [{repo:"fixture/elsewhere",id:"WRK-6"}]' \
    ../fixtures/campaign-reader.json > "$remote/campaign.json"
cp ../fixtures/gate-linux-fixture.json "$remote/gate.json"
jq '.ref.repo = "fixture/elsewhere"' ../fixtures/ticket-6.json > "$remote/ticket.json"
jq '.ticket.repo = "fixture/elsewhere"' ../fixtures/evidence-exact.json > "$remote/evidence.json"
jq '.depends_on += [{repo:"fixture/elsewhere",id:"WRK-6"}]' "$candidate/WRK-2.json" > "$scratch/edge.json"
mv "$scratch/edge.json" "$candidate/WRK-2.json"
query "$source" "$candidate" "$remote" > "$scratch/A1B1.json"
jq -e '.tickets[] | select(.ref.id == "WRK-2") | .readiness.status == "ready"' "$scratch/A1B1.json" > /dev/null
jq '.revision = ("6" * 40)' "$remote/project.json" > "$scratch/B2.project.json"
jq '.result = "skipped"' "$remote/evidence.json" > "$scratch/B2.evidence.json"
mv "$scratch/B2.project.json" "$remote/project.json"
mv "$scratch/B2.evidence.json" "$remote/evidence.json"
query "$source" "$candidate" "$remote" > "$scratch/A1B2.json"
test "$(jq -r .revision "$scratch/A1B1.json")" = "$(jq -r .revision "$scratch/A1B2.json")"
jq -e '.tickets[] | select(.ref.id == "WRK-2") | .readiness == {status:"blocked",
    reasons:[{code:"dependency-unaccepted",ref:{repo:"fixture/elsewhere",id:"WRK-6"}}]}' "$scratch/A1B2.json" > /dev/null
jq --arg revision "$catalog" '.revision = $revision' ../fixtures/project.json > "$candidate/project.json"
reject 'unsupported record version 2' "$work" ready "$candidate"

# The fixture pins come from review, independently of the query and receipt.
test "$source" = 35a69c8ae8a500798d57dd98076bc2d8be03ac57
test "$catalog" = d289bf2f101e045f990b2723520c6735aaacd499
epoch=412614663f4f92fe6c8a8332919a318dd3921f8b
history=$scratch/history
git -C "$seed" worktree add -q --detach "$history" "$catalog"
jq '.ref.id = "WRK-2" | .title = "Check the local prerequisite" |
    .depends_on = [{repo:"fixture/usr",id:"WRK-1"}]' \
    ../compact/standalone/WRK-1.json > "$history/tickets/WRK-2.json"
git -C "$history" add tickets/WRK-2.json
git -C "$history" commit -qm 'Add the already-qualified dependent for historical replay'
test "$(git -C "$history" rev-parse HEAD)" = "$epoch"

historical() {
    "$work" historical-fixture "$gitdir" "$source" "$catalog" "$@"
}

# Compare the normal pre-outage result with the Git-only historical result
# while a separate empty store stands in for the unavailable fresh backend.
"$work" snapshot-v2 --source fixture/usr "$epoch" --fixture-proof "$gitdir" "$source" "$history/tickets" \
    > "$scratch/before.json"
git init -q --bare --object-format=sha1 "$scratch/offline.git"
reject 'cannot read the independently selected Git fixture' \
    "$work" snapshot-v2 --source fixture/usr "$epoch" --fixture-proof "$scratch/offline.git" "$source" "$history/tickets"
historical "$epoch" > "$scratch/historical.json"
historical "$epoch" > "$scratch/repeat.json"
cmp "$scratch/historical.json" "$scratch/repeat.json"
jq -e --slurpfile before "$scratch/before.json" --slurpfile receipt expected-close.json --arg close "$catalog" '
    .authority == "none" and .fresh_evidence == "unavailable" and .snapshot == $before[0] and
    .historical_acceptance == {
        close_revision: $close,
        ticket_sha256: "bccc01b9bd1b71fa3abc6e09103b483bf1929e6029749f85453cc4fb089e4d62",
        receipt: $receipt[0].proof
    } and
    (.snapshot.tickets[] | select(.ref.id == "WRK-1") | .state == "closed" and
        [.readiness.reasons[].code] == ["ticket-closed"]) and
    (.snapshot.tickets[] | select(.ref.id == "WRK-2") | .readiness == {status:"ready",reasons:[]})
' "$scratch/historical.json" > /dev/null

# Identical Git tree without the reviewed transition and an uncommitted export.
tree=$(git -C "$history" rev-parse "$epoch^{tree}")
sibling=$(git -C "$history" commit-tree "$tree" -p "$source" -m 'Copy the catalog without the reviewed close')
reject 'does not descend from the reviewed close' historical "$sibling"
reject 'cannot read the independently selected Git fixture' \
    "$work" historical-fixture "$history/tickets" "$source" "$catalog" "$epoch"
reject_status 2 'requires Git directory, source, reviewed close and catalog commit' historical "$epoch" "$history/tickets"
reject_status 2 'requires Git directory, source, reviewed close and catalog commit' "$work" historical-fixture "$gitdir" "$source"
reject_status 2 'fresh requalification needs new evidence' historical "$epoch" --requalify
reject 'exact commit pins' "$work" historical-fixture "$gitdir" "$source" HEAD "$epoch"
reject 'does not identify an exact commit' "$work" historical-fixture "$gitdir" "$source" "$catalog" "$tree"
reject 'pinned source as its sole parent' "$work" historical-fixture "$gitdir" "$alternate" "$catalog" "$epoch"

# A changed worktree and pasted export bytes do not affect a Git-only query.
jq '.ref.id = "WRK-3" | .title = "Copied completed ticket"' "$history/tickets/WRK-1.json" > "$history/tickets/WRK-3.json"
historical "$epoch" > "$scratch/dirty.json"
cmp "$scratch/historical.json" "$scratch/dirty.json"
git -C "$history" add tickets/WRK-3.json
git -C "$history" commit -qm 'Paste the accepted result into another ticket'
reject "$mismatch" historical "$(git -C "$history" rev-parse HEAD)"

drift='canonical ticket or locked input changed after the reviewed close'
for mutation in '
    .scope = ["tools/work/other.txt"]' '
    .proof.gate = "another-gate"' '
    .proof.source_revision = ("9" * 40)' '
    del(.proof)'
do
    git -C "$history" checkout -q --detach "$epoch"
    jq "$mutation" "$history/tickets/WRK-1.json" > "$scratch/changed.json"
    mv "$scratch/changed.json" "$history/tickets/WRK-1.json"
    git -C "$history" commit -qam 'Change the canonical ticket after review'
    reject "$drift" historical "$(git -C "$history" rev-parse HEAD)"
done
git -C "$history" checkout -q --detach "$epoch"
printf '%s\n' 'xxxxxxxy-fixture-check-v1' > "$history/tools/work/fixture-check.txt"
git -C "$history" commit -qam 'Advance the locked input after review'
reject "$drift" historical "$(git -C "$history" rev-parse HEAD)"
git -C "$history" revert --no-edit HEAD > /dev/null
test "$(git -C "$history" rev-parse 'HEAD^{tree}')" = "$tree"
reject "$drift" historical "$(git -C "$history" rev-parse HEAD)"

# Even a supplied one-file transition must match the registered gate tuple.
git -C "$history" checkout -q --detach "$source"
jq '.proof.gate = "another-gate"' expected-close.json > "$history/tickets/WRK-1.json"
git -C "$history" commit -qam 'Supply a close with the wrong registered gate'
wrong_gate=$(git -C "$history" rev-parse HEAD)
reject "$mismatch" "$work" historical-fixture "$gitdir" "$source" "$wrong_gate" "$wrong_gate"

trace_query() {
    expected=$1
    shift
    strace -f -o "$scratch/query.trace" \
        -e trace=%network,execve,open,openat,openat2,creat,rename,renameat,renameat2,link,linkat,unlink,unlinkat,mkdir,mkdirat \
        "$work" "$@" > "$scratch/traced.json"
    cmp "$expected" "$scratch/traced.json"
    if grep -E '(socket\(|connect\(|O_WRONLY|O_RDWR|O_CREAT|creat\(|rename(at2?)?\(|link(at)?\(|unlink(at)?\(|mkdir(at)?\()' "$scratch/query.trace" |
        grep -Fv '"/dev/null", O_RDWR)'; then
        exit 1
    fi
    if grep 'execve(' "$scratch/query.trace" |
        grep -Fv -e "execve(\"$work\"," -e "execve(\"$WORK_XSH\"," -e 'execve("/usr/bin/env",' \
            -e 'execve("/usr/bin/git",' -e 'execve("/usr/bin/uname",'; then
        exit 1
    fi
}

if test "${1:-}" = "--trace"; then
    trace_query expected-snapshot.json snapshot-v2 --source fixture/usr "$catalog" --fixture-proof "$gitdir" "$source" "$closed/tickets"
    trace_query "$scratch/historical.json" historical-fixture "$gitdir" "$source" "$catalog" "$epoch"
    printf '%s\n' 'Read-only trace passed'
fi

printf '%s\n' 'Independent compact fixture proof and historical lifecycle checks passed'
