#!/bin/sh
# Replay compact queries with disposable inputs and no Git mutations outside scratch.
set -eu

cd "$(dirname "$0")"
: "${WORK_XSH:?set WORK_XSH to the absolute path of the verified usr XSH runtime}"
scratch=$(mktemp -d "${TMPDIR:-.}/usr-work-compact.XXXXXX")
cleanup() { rm -rf "$scratch" || printf 'compact work check: could not remove %s\n' "$scratch" >&2; }
interrupt() {
    signal=$1
    printf 'compact work check: interrupted by SIG%s; rerun the check\n' "$signal" >&2
    trap - 0 "$signal"
    cleanup
    kill -s "$signal" "$$"
}
trap cleanup 0
trap 'interrupt HUP' HUP
trap 'interrupt INT' INT
trap 'interrupt QUIT' QUIT
trap 'interrupt TERM' TERM

edit() {
    file=$1
    shift
    jq "$@" "$file" > "$scratch/edit.json"
    mv "$scratch/edit.json" "$file"
}

reject() {
    message=$1
    shift
    status=0
    ../work "$@" > "$scratch/invalid.out" 2> "$scratch/invalid.err" || status=$?
    if test "$status" != 1 || test -s "$scratch/invalid.out" ||
        ! grep -Fq -- "$message" "$scratch/invalid.err"; then
        printf 'Expected refusal: %s\n' "$message" >&2
        cat "$scratch/invalid.err" >&2
        return 1
    fi
}

project=$scratch/project
git init -q --object-format=sha1 "$project"
cp -R standalone "$project/tickets"
git -C "$project" -c core.autocrlf=false add tickets
# The caller's Git identity variables override -c user.name and would change the frozen commit ID.
GIT_AUTHOR_NAME='Compact fixture' GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_AUTHOR_DATE=2026-12-11T00:00:00Z \
GIT_COMMITTER_NAME='Compact fixture' GIT_COMMITTER_EMAIL=fixture@example.invalid GIT_COMMITTER_DATE=2026-12-11T00:00:00Z \
    git -C "$project" -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -qm 'Freeze inert compact tickets'
revision=$(git -C "$project" rev-parse HEAD)
expected_revision=$(cat source-revision.txt)
if test "$revision" != "$expected_revision"; then
    printf 'compact work check: fixture commit is %s, expected %s\n' "$revision" "$expected_revision" >&2
    exit 1
fi
../work snapshot-v2 --source fixture/usr "$revision" "$project/tickets" > "$scratch/first.json"
../work snapshot-v2 --source fixture/usr "$revision" "$project/tickets" > "$scratch/second.json"
cmp standalone-v2.json "$scratch/first.json"
cmp "$scratch/first.json" "$scratch/second.json"
changes=$(git -C "$project" status --porcelain)
test -z "$changes"
jq -e '
    keys == ["repo","revision","schema","tickets"] and .schema == "work-snapshot/2" and
    (.tickets | length) == 2 and all(.tickets[]; .campaign == null and .priority == null and .gate_ids == []) and
    .tickets[0].readiness == {status:"ready",reasons:[]} and
    .tickets[0].scope == ["tools/work/fixture-check.txt"] and
    .tickets[1].scope == [] and
    .tickets[1].readiness == {status:"not-eligible",reasons:[{code:"untriaged",ref:.tickets[1].ref}]}
' "$scratch/first.json" > /dev/null

# The checkout-local read commands expose the same rows from the compact export.
../work ready --source fixture/usr "$revision" "$project/tickets" > "$scratch/ready.json"
../work show WRK-1 --source fixture/usr "$revision" "$project/tickets" > "$scratch/show-ready.json"
intake=$(jq -er '.tickets[] | select(.readiness.status == "not-eligible") | .ref.id' "$scratch/first.json")
../work show "$intake" --source fixture/usr "$revision" "$project/tickets" > "$scratch/show-intake.json"
jq -e --slurpfile snapshot "$scratch/first.json" --slurpfile shown "$scratch/show-ready.json" '
    .repo == $snapshot[0].repo and .revision == $snapshot[0].revision and
    .tickets == [$snapshot[0].tickets[0]] and .tickets == [$shown[0].ticket] and
    $shown[0].gates == [] and $shown[0].evidence == []
' "$scratch/ready.json" > /dev/null
jq -e --slurpfile snapshot "$scratch/first.json" '
    .ticket == $snapshot[0].tickets[1] and .campaign == null and .prerequisites == []
' "$scratch/show-intake.json" > /dev/null
changes=$(git -C "$project" status --porcelain)
test -z "$changes"

for writer in draft-everyday propose-accept; do
    status=0
    ../work "$writer" "$project/tickets" > "$scratch/invalid.out" 2> "$scratch/invalid.err" || status=$?
    test "$status" = 2
    test ! -s "$scratch/invalid.out"
    grep -Fq 'usage:' "$scratch/invalid.err"
done

# Resolve edges in both directions through the same graph.
mixed=$scratch/mixed
cp -R ../fixtures "$mixed"
cp standalone/WRK-1044241104194030208154104056048210032.json "$mixed/compact-title.json"
jq '.ref.id = "WRK-20" | .depends_on = [{repo:"fixture/usr",id:"WRK-6"}]' \
    standalone/WRK-1.json > "$mixed/compact-scoped.json"
ref=$(jq -c .ref "$mixed/compact-title.json")
edit "$mixed/ticket-1.json" --argjson ref "$ref" ".depends_on = [\$ref]"
cp -R "$mixed" "$scratch/mixed-before"
../work snapshot-v2 "$mixed" > "$scratch/mixed.json"
diff -r "$scratch/mixed-before" "$mixed"
jq -e --argjson ref "$ref" '
    (.tickets[] | select(.ref.id == "WRK-20") | .campaign == null and .priority == null and
        .readiness.status == "ready") and
    (.tickets[] | select(.ref.id == "WRK-1") | .readiness ==
        {status:"blocked",reasons:[{code:"dependency-unaccepted",ref:$ref}]}) and
    (.tickets[] | select(.ref.id == "WRK-6") | .campaign == "reader" and .priority == "P2")
' "$scratch/mixed.json" > /dev/null

reject 'unsupported record version 2' snapshot "$mixed"
reject 'source pin disagrees with project declaration' snapshot-v2 --source fixture/usr "$revision" "$mixed"
reject 'No such file or directory' snapshot-v2 "$project/tickets"
reject 'invalid compact ticket identity' snapshot-v2 --source fixture/other "$revision" "$project/tickets"

bad=$mixed/negative.json
jq '.ref.id = "WRK-1"' "$mixed/compact-scoped.json" > "$bad"
reject 'duplicate ticket WRK-1' snapshot-v2 "$mixed"
jq '.ref.id = "WRK-21" | .command = "inert"' "$mixed/compact-scoped.json" > "$bad"
reject 'unexpected compact ticket field' snapshot-v2 "$mixed"
edit "$bad" 'del(.command) | .scope = ["../outside"]'
reject 'invalid compact scope' snapshot-v2 "$mixed"
edit "$bad" 'del(.scope) | .campaign = null'
reject 'expected Str, found Null' snapshot-v2 "$mixed"
edit "$bad" 'del(.campaign) | .version = 3'
reject 'unsupported record version 3' snapshot-v2 "$mixed"
printf '%s\n' '{"version":2,"\u0076ersion":2}' > "$bad"
reject 'duplicate key' snapshot-v2 "$mixed"
jq --slurpfile proof ../fixtures/evidence-exact.json '
    .ref.id = "WRK-21" | .state = "closed" | .resolution = "accepted" |
    .gate_ids = ["linux-fixture"] | .proof = ($proof[0] | .ticket.id = "WRK-21")
' "$mixed/compact-scoped.json" > "$bad"
reject 'compact accepted tickets require an independently locked claim' snapshot-v2 "$mixed"
jq '.ref.id = "WRK-21" | .state = "closed" | .resolution = "done"' "$mixed/compact-scoped.json" > "$bad"
reject 'done requires a scope and completion, and no gates or decisions' snapshot-v2 "$mixed"
edit "$bad" '.completion = {revision:("1" * 40),verified:"Read it"} | .gate_ids = ["linux-fixture"]'
reject 'done requires a scope and completion, and no gates or decisions' snapshot-v2 "$mixed"
edit "$bad" 'del(.gate_ids) | .state = "open" | del(.resolution)'
reject 'completion requires a done ticket' snapshot-v2 "$mixed"
edit "$bad" 'del(.completion) | .problem = "x" * 2001'
reject 'invalid compact problem, recommendation or done_when' snapshot-v2 "$mixed"
rm "$bad"
edit "$mixed/ticket-1.json" '.depends_on = [{repo:"fixture/usr",id:"WRK-20"}]'
edit "$mixed/compact-scoped.json" '.depends_on = [{repo:"fixture/usr",id:"WRK-1"}]'
reject 'dependency-cycle' snapshot-v2 "$mixed"
cp -R ../fixtures "$scratch/legacy"
edit "$scratch/legacy/ticket-1.json" '.campaign = null'
reject 'invalid ticket identity' snapshot-v2 "$scratch/legacy"

# The corrected named-campaign shadow is an independent, pinned export.
if test "$#" = 1; then
    ../work snapshot-v2 "$1" > "$scratch/shadow-v2.json"
    cmp named-shadow-v2.json "$scratch/shadow-v2.json"
    ../work snapshot "$1" > "$scratch/shadow-v1.json"
    jq 'del(.schema)' "$scratch/shadow-v1.json" > "$scratch/shadow-v1-body.json"
    jq 'del(.schema)' "$scratch/shadow-v2.json" > "$scratch/shadow-v2-body.json"
    cmp "$scratch/shadow-v1-body.json" "$scratch/shadow-v2-body.json"
fi

printf '%s\n' 'Compact query fixtures passed'
