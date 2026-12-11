#!/bin/sh
# Reproduce the single frozen preparation shadow in a new directory.
set -eu
trap 'status=$?; trap - 0; if [ "$status" -ne 0 ]; then exit 2; fi' 0

if [ "$#" -ne 3 ]; then
    printf '%s\n' 'usage: WORK_XSH=/absolute/locked/xsh sh replay.sh XSH_TODO STUFF_REPO NEW_OUTPUT_DIR' >&2
    exit 2
fi
case ${WORK_XSH:-} in
    /*) ;;
    *) printf '%s\n' 'WORK_XSH must be the absolute path of the usr-locked executable.' >&2; exit 2 ;;
esac

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
usr=${USR_REPO:-"$here/../../.."}
sources=$here/sources.json
mapping=$here/case.json
mkdir "$3"
out=$(CDPATH='' cd -- "$3" && pwd)
mkdir "$out/backlog" "$out/empty" "$out/proposed" "$out/corrected"
records=$out/proposed/records
mkdir "$records"
cp "$1" "$out/backlog/TODO.md"
expected=$(jq -r '.xsh.blobs["TODO.md"]' "$sources")
test "$(git hash-object --no-filters "$out/backlog/TODO.md")" = "$expected"

export WORK_XSH XSH_PREPARED_CACHE=off GIT_OPTIONAL_LOCKS=0
export REPOMOD_ROOT="$out/empty"

export_blobs() {
    section=$1
    checkout=$2
    revision=$(jq -r --arg section "$section" '.[$section].commit' "$sources")
    for file in $(jq -r --arg section "$section" '.[$section].blobs | keys[]' "$sources"); do
        destination=$out/$section/$file
        mkdir -p "$(dirname -- "$destination")"
        git -C "$checkout" show "$revision:$file" > "$destination"
        expected=$(jq -r --arg section "$section" --arg file "$file" '.[$section].blobs[$file]' "$sources")
        test "$(git hash-object --no-filters "$destination")" = "$expected"
    done
}
export_blobs usr "$usr"
export_blobs stuff "$2"
review_commit=$(jq -r '.stuff.review_commit' "$sources")
review_blob=$(jq -r '.stuff.review_blob' "$sources")
test "$(git -C "$2" rev-parse "$review_commit:docs/work-tracking.md")" = "$review_blob"
lock=$out/usr/bootstrap/xsh-runtime.lock
size=$(awk '$1 == "x86_64-unknown-linux-musl" {print $3}' "$lock")
digest=$(awk '$1 == "x86_64-unknown-linux-musl" {print $4}' "$lock")
test "$(wc -c < "$WORK_XSH")" -eq "$size"
test "$(sha256sum < "$WORK_XSH" | cut -d ' ' -f 1)" = "$digest"

todo=$out/usr/tools/todo/src/todo.py
work=$out/usr/tools/work/work
projector=$out/stuff/xsh/work-pilot/cli.xsh
backlog=$out/backlog
legacy() {
    (cd "$backlog" && python3 -I "$todo" --file TODO.md "$@" --json)
}
legacy list > "$out/legacy-list.json"
legacy ready > "$out/legacy-ready.json"
for id in $(jq -r '.xsh.historical_implementation_commits | keys[]' "$sources"); do
    status=0
    legacy show "$id" > "$out/absent.stdout" 2> "$out/absent.stderr" || status=$?
    test "$status" -eq 1
    test ! -s "$out/absent.stdout"
    grep -F "$id: ticket not found" "$out/absent.stderr" > /dev/null
    jq -e --arg id "$id" 'all(.tickets[]; .id != $id) and
        ($id | split("-")[1] | tonumber) < .next' "$out/legacy-list.json" > /dev/null
    printf '%s\n' "$id"
done > "$out/absent.txt"

jq -S '.xsh | {kind:"project",version:1,repo,revision:.commit,capabilities:[]}' "$sources" > "$records/project.json"
repo=$(jq -r '.xsh.repo' "$sources")
jq -S --arg repo "$repo" '{
    kind:"campaign",version:1,id:.campaign.id,objective:.campaign.objective,disposition:.campaign.disposition,
    scope:([.tickets[].scope[]] | unique),required_tickets:[.tickets[].id | {repo:$repo,id:.}],
    gate_ids:[.campaign.gate.id]
}' "$mapping" > "$records/campaign.json"
jq -S '.campaign.gate as $gate | {
    kind:"gate",version:1,id:$gate.id,scope:([.tickets[].scope[]] | unique),targets:$gate.targets,tool:$gate.tool
}' "$mapping" > "$records/shipping-gate.json"

for id in $(jq -r '.tickets[].id' "$mapping"); do
    legacy show "$id" | jq -S 'del(.repository_root)' > "$out/legacy-$id.json"
    jq -S --arg repo "$repo" --arg id "$id" --slurpfile legacy "$out/legacy-$id.json" '
        .campaign.id as $campaign | .tickets[] | select(.id == $id) | $legacy[0] as $old |
        if ($old.id != $id or ($old.blocked_by // []) != [] or
            any(.scope[]; . as $path | $old.where | contains($path) | not))
        then error("legacy fields changed for " + $id)
        else {kind:"ticket",version:1,ref:{repo:$repo,id},campaign:$campaign,
              title:$old.title,priority:$old.priority,state:"open",scope,gate_ids:[.gate.id],
              depends_on:[{repo:$repo,id:.proposed_dependency.id}],capabilities:[],resolution:null,acceptance:null}
        end
    ' "$mapping" > "$records/ticket-$id.json"
    jq -S --arg id "$id" '.tickets[] | select(.id == $id) | {
        kind:"gate",version:1,id:.gate.id,scope,targets:["x86_64-unknown-linux-musl"],tool:.gate.tool
    }' "$mapping" > "$records/gate-$id.json"
done

# Apply the reviewed omission only to the corrected copy of the same records.
jq -e '.review.dependency_disposition == "omit-proposed-ticket-edges" and
    .review.packet_use == "query-only" and
    all(.tickets[]; .proposed_dependency.source_declares_hard_prerequisite == false)' "$mapping" > /dev/null
cp -R "$records" "$out/corrected/records"
for id in $(jq -r '.tickets[].id' "$mapping"); do
    jq -S '.depends_on = []' "$records/ticket-$id.json" > "$out/corrected/records/ticket-$id.json"
done

replay_arm() {
    arm=$1
    sh "$work" validate "$arm/records"
    sh "$work" snapshot "$arm/records" > "$arm/snapshot.json"
    sh "$work" ready "$arm/records" > "$arm/ready.json"
    for id in $(jq -r '.tickets[].id' "$mapping"); do
        sh "$work" show "$id" "$arm/records" > "$arm/show-$id.json"
        jq -e '.accepted == false and .resolution == null and .acceptance == null and .evidence == [] and
            all(.prerequisites[]; .ticket == null and .accepted == null)' "$arm/show-$id.json" > /dev/null
    done
    jq -S '{projects:[{repo,revision,file:"snapshot.json"}]}' "$arm/records/project.json" > "$arm/manifest.json"
    "$WORK_XSH" "$projector" "$arm/manifest.json" > "$arm/projection.json"
    jq -e --slurpfile snapshot "$arm/snapshot.json" --slurpfile ready "$arm/ready.json" '
        $snapshot[0] as $source |
        .ready == $ready[0].tickets and
        .ready == [$source.tickets[] | select(.readiness.status == "ready")] and
        .blocked == [$source.tickets[] | select(.readiness.status != "ready")] and
        .packets == [.ready[] | {revision:$source.revision,ticket:.}]
    ' "$arm/projection.json" > /dev/null

    jq '.projects[0].revision = ("0" * 40)' "$arm/manifest.json" > "$arm/stale-manifest.json"
    status=0
    "$WORK_XSH" "$projector" "$arm/stale-manifest.json" > "$arm/stale-projection.json" || status=$?
    test "$status" -eq 1
    jq -e '.status == "incomplete" and .packets == [] and .errors[0].code == "stale_snapshot"' "$arm/stale-projection.json" > /dev/null
}

replay_arm "$out/proposed"
replay_arm "$out/corrected"
jq -e --slurpfile proposed "$out/proposed/snapshot.json" '
    del(.tickets[].depends_on, .tickets[].readiness) ==
    ($proposed[0] | del(.tickets[].depends_on, .tickets[].readiness))
' "$out/corrected/snapshot.json" > /dev/null

# Exercise the legacy counter inference only in a second disposable TODO.
mkdir "$out/counter-gap"
awk '
    /^### / { target = ($2 == "XSH-233") }
    { print }
    target && /^- \*\*Effort:\*\*/ { print "- **Blocked by:** XSH-229" }
' "$backlog/TODO.md" > "$out/counter-gap/TODO.md"
backlog=$out/counter-gap
legacy tree XSH-233 > "$out/counter-gap/tree.json"
legacy ready > "$out/counter-gap/ready.json"
jq -e '.roots[0].blocked_by[0] | .ref == "XSH-229" and .status == "closed"' "$out/counter-gap/tree.json" > /dev/null
jq -e 'any(.tickets[]; .id == "XSH-233")' "$out/counter-gap/ready.json" > /dev/null
jq -e --arg repo "$repo" '.ticket.readiness.reasons ==
    [{code:"dependency-missing",ref:{id:"XSH-229",repo:$repo}}]' "$out/proposed/show-XSH-233.json" > /dev/null

for name in proposed corrected; do
    jq -S -n --arg name "$name" --arg review_commit "$review_commit" \
        --slurpfile mapping "$mapping" --slurpfile list "$out/legacy-list.json" \
        --slurpfile ready "$out/legacy-ready.json" --slurpfile snapshot "$out/$name/snapshot.json" \
        --slurpfile projection "$out/$name/projection.json" --rawfile absent "$out/absent.txt" \
        -f "$here/reconcile.jq" > "$out/$name/reconciliation.json"
done
cmp "$here/expected.json" "$out/proposed/reconciliation.json"
cmp "$here/expected-corrected.json" "$out/corrected/reconciliation.json"
printf '%s\n' 'Both shadows matched. Corrected packets are query results. Cutover requirements remain open.'
trap - 0
exit 1
