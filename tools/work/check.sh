#!/bin/sh
# Exercise the opt-in launcher with only disposable records.
set -eu

cd "$(dirname "$0")"
: "${WORK_XSH:?set WORK_XSH to the absolute path of the verified usr XSH runtime}"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM

base=$scratch/base
cp -R fixtures "$base"
case_dir=$scratch/case
remote=$scratch/remote

edit() {
    file=$1
    shift
    jq "$@" "$file" > "$scratch/edited.json"
    mv "$scratch/edited.json" "$file"
}

reset() {
    rm -rf "$case_dir"
    cp -R "$base" "$case_dir"
}

reject() {
    message=$1
    shift
    status=0
    ./work "$@" > "$scratch/invalid.out" 2> "$scratch/invalid.err" || status=$?
    test "$status" = 1
    test ! -s "$scratch/invalid.out"
    grep -F -- "$message" "$scratch/invalid.err" > /dev/null
}

expect_block() {
    id=$1
    code=$2
    shift 2
    ./work show "$id" "$case_dir" "$@" |
        jq -e --arg code "$code" '.accepted == false and .ticket.readiness.status == "blocked"
            and any(.ticket.readiness.reasons[]; .code == $code)' > /dev/null
}

./work validate "$base"
./work snapshot "$base" > "$scratch/snapshot.json"
./work ready "$base" > "$scratch/ready.json"
./work show WRK-7 "$base" > "$scratch/show.json"
jq -e '
    keys == ["repo","revision","schema","tickets"] and
    .schema == "work-snapshot/1" and .repo == "fixture/usr" and (.revision | length) == 40 and
    [.tickets[].ref.id] == ["WRK-1","WRK-2","WRK-3","WRK-4","WRK-5","WRK-6","WRK-7","WRK-8"] and
    all(.tickets[]; keys == ["campaign","depends_on","gate_ids","priority","readiness","ref","scope","state","title"]) and
    [.tickets[] | [.readiness.status, [.readiness.reasons[].code]]] == [
        ["ready", []],
        ["blocked", ["dependency-unaccepted"]],
        ["blocked", ["dependency-missing"]],
        ["not-eligible", ["campaign-paused"]],
        ["blocked", ["evidence-stale", "ticket-closed"]],
        ["not-eligible", ["ticket-closed"]],
        ["ready", []],
        ["blocked", ["dependency-unavailable"]]
    ] and
    .tickets[1].readiness.reasons[0].ref == .tickets[0].ref and
    .tickets[2].readiness.reasons[0].ref == {"repo":"fixture/usr","id":"WRK-99"} and
    .tickets[7].readiness.reasons[0].ref == {"repo":"fixture/elsewhere","id":"WRK-3"}
' "$scratch/snapshot.json" > /dev/null
jq -e 'keys == ["repo","revision","tickets"] and [.tickets[].ref.id] == ["WRK-1","WRK-7"]' "$scratch/ready.json" > /dev/null
jq -e '
    .ticket.ref.id == "WRK-7" and .ticket.scope == ["tools/work"] and
    .prerequisites[0].ticket.ref.id == "WRK-6" and .prerequisites[0].accepted and
    .gates[0].targets == ["linux-x86-64"] and .gates[0].tool == "fixture-check@1" and
    .campaign.id == "reader" and .evidence == []
' "$scratch/show.json" > /dev/null
./work show WRK-6 "$base" |
    jq -e '.accepted and .acceptance.source_revision == .evidence[0].source_revision
           and .acceptance.source_revision != .revision' > /dev/null

# Change filename order without changing record identity.
reset
mv "$case_dir/ticket-1.json" "$case_dir/z-last.json"
mv "$case_dir/ticket-8.json" "$case_dir/a-first.json"
./work snapshot "$case_dir" > "$scratch/reordered.json"
cmp "$scratch/snapshot.json" "$scratch/reordered.json"
./work show WRK-7 "$case_dir" > "$scratch/reordered.json"
cmp "$scratch/show.json" "$scratch/reordered.json"
./work ready "$case_dir" > "$scratch/reordered.json"
cmp "$scratch/ready.json" "$scratch/reordered.json"

# Each component of the scoped evidence identity is independently required.
for change in '
    .source_revision = ("4" * 40)' '
    .input_digest = ("b" * 64)' '
    .scope = ["tools/work/unrelated"]' '
    .target = "linux-arm64"' '
    .tool = "fixture-check@other"' '
    .ticket.id = "WRK-5"' '
    .gate = "other-gate"'
do
    reset
    edit "$case_dir/evidence-exact.json" "$change"
    expect_block WRK-6 evidence-stale
    expect_block WRK-7 dependency-unaccepted
done
for outcome in fail skipped incomplete; do
    reset
    edit "$case_dir/evidence-exact.json" --arg outcome "$outcome" ".result = \$outcome"
    expect_block WRK-6 evidence-not-passing
done
reset
edit "$case_dir/gate-linux-fixture.json" '.targets += ["linux-arm64"]'
expect_block WRK-6 evidence-missing
jq '.id = "second" | .target = "linux-arm64"' "$base/evidence-exact.json" > "$case_dir/second.json"
edit "$case_dir/ticket-6.json" '.acceptance.evidence_ids += ["second"]'
./work show WRK-6 "$case_dir" | jq -e '.accepted' > /dev/null
jq '.id = "duplicate"' "$base/evidence-exact.json" > "$case_dir/extra.json"
edit "$case_dir/ticket-6.json" '.acceptance.evidence_ids += ["duplicate"]'
expect_block WRK-6 evidence-ambiguous

reset
edit "$case_dir/ticket-6.json" '.depends_on = [{"id":"WRK-5","repo":"fixture/usr"}]'
expect_block WRK-6 dependency-unaccepted
expect_block WRK-7 dependency-unaccepted
reset
edit "$case_dir/ticket-1.json" '.gate_ids = ["missing-gate"]'
expect_block WRK-1 gate-missing
reset
edit "$case_dir/project.json" '.capabilities = []'
expect_block WRK-1 capability-unavailable
./work snapshot "$case_dir" | jq -e '.schema == "work-snapshot/1" and (.tickets | length) == 8' > /dev/null
./work ready "$case_dir" | jq -e 'has("schema") == false and .tickets == []' > /dev/null

# A supplied dependency catalog resolves by its project identity with no network lookup.
reset
mkdir "$remote"
jq '.repo = "fixture/elsewhere"' "$base/project.json" > "$remote/project.json"
jq '.required_tickets = [{"id":"WRK-3","repo":"fixture/elsewhere"}]' "$base/campaign-reader.json" > "$remote/campaign.json"
cp "$base/gate-linux-fixture.json" "$remote/gate.json"
jq '.ref = {"id":"WRK-3","repo":"fixture/elsewhere"}' "$base/ticket-6.json" > "$remote/ticket.json"
jq '.ticket = {"id":"WRK-3","repo":"fixture/elsewhere"}' "$base/evidence-exact.json" > "$remote/evidence.json"
./work show WRK-8 "$case_dir" "$remote" |
    jq -e '.ticket.readiness.status == "ready" and .prerequisites[0].ticket.ref.repo == "fixture/elsewhere"' > /dev/null
edit "$remote/ticket.json" '.depends_on = [{"id":"WRK-8","repo":"fixture/usr"}]'
reject dependency-cycle snapshot "$case_dir" "$remote"
reject 'duplicate project' snapshot "$case_dir" "$base"

reset
edit "$case_dir/ticket-1.json" '.depends_on = [{"id":"WRK-2","repo":"fixture/usr"}]'
reject dependency-cycle ready "$case_dir"
reject dependency-cycle show WRK-7 "$case_dir"
reset
cp "$case_dir/ticket-1.json" "$case_dir/duplicate.json"
reject 'duplicate ticket' snapshot "$case_dir"
reset
edit "$case_dir/ticket-1.json" '.ref.unknown = true'
reject 'unexpected field' validate "$case_dir"
reset
edit "$case_dir/gate-linux-fixture.json" --arg command "touch '$scratch/work-command-ran'" ".command = \$command"
reject 'unexpected field' snapshot "$case_dir"
test ! -e "$scratch/work-command-ran"
reset
edit "$case_dir/ticket-1.json" '.version = 2'
reject 'unsupported record version' snapshot "$case_dir"
reset
edit "$case_dir/ticket-1.json" '.state = "closed"'
reject 'invalid ticket state' snapshot "$case_dir"
reset
edit "$case_dir/ticket-1.json" '.scope = ["tools/../outside"]'
reject 'scope' snapshot "$case_dir"
reset
edit "$case_dir/ticket-1.json" '.priority = false'
reject 'ticket-1.json' snapshot "$case_dir"
reset
printf '%s\n' '{"version":1,"\u0076ersion":1}' > "$case_dir/ticket-1.json"
reject 'duplicate key' snapshot "$case_dir"
reset
head -c 65537 /dev/zero > "$case_dir/ticket-1.json"
reject 'exceeds 64 KiB' snapshot "$case_dir"
reset
rm "$case_dir/ticket-1.json"
reject 'missing or unrelated ticket' snapshot "$case_dir"
ln -s "$base/ticket-1.json" "$case_dir/ticket-1.json"
reject 'regular JSON file' snapshot "$case_dir"
rm "$case_dir/ticket-1.json"
mkfifo "$case_dir/ticket-1.json"
reject 'regular JSON file' snapshot "$case_dir"
reject "$scratch/missing" snapshot "$scratch/missing"
mkdir "$scratch/empty"
reject "$scratch/empty" snapshot "$scratch/empty"
cp "$base/project.json" "$scratch/empty/project.json"
reject 'project has no tickets' snapshot "$scratch/empty"

# Exercise one acceptance proposal with an existing accepted prerequisite.
request=$scratch/accept.json
fingerprint() {
    sha256sum < "$case_dir/ticket-7.json" | cut -d ' ' -f 1
}

accept_fixture() {
    reset
    jq '.id = "accept-seven" | .ticket.id = "WRK-7"' "$base/evidence-exact.json" > "$case_dir/accept-seven.json"
    jq -S --arg sha256 "$(fingerprint)" '
        {ref:.ticket,expected_sha256:$sha256,scope,
         acceptance:{source_revision,input_digest,evidence_ids:[.id]}}
    ' "$case_dir/accept-seven.json" > "$request"
}

reject_accept() {
    rm -rf "$scratch/before"
    cp -R "$case_dir" "$scratch/before"
    cp "$request" "$scratch/request-before.json"
    reject "$1" propose-accept "$request" "$case_dir"
    diff -r "$scratch/before" "$case_dir"
    cmp "$scratch/request-before.json" "$request"
}

accept_fixture
cp -R "$case_dir" "$scratch/unchanged"
./work propose-accept "$request" "$case_dir" > "$scratch/plan.json"
launcher=$PWD/work
(cd "$scratch" && "$launcher" propose-accept accept.json case) > "$scratch/plan-retry.json"
cmp "$scratch/plan.json" "$scratch/plan-retry.json"
diff -r "$scratch/unchanged" "$case_dir"
jq -e --slurpfile request "$request" --slurpfile ticket "$case_dir/ticket-7.json" '
    .outcome == "proposed" and
    .prior == {ref:$ticket[0].ref,catalog_revision:("1" * 40),path:"ticket-7.json",sha256:$request[0].expected_sha256} and
    .proposed == ($ticket[0] | .state = "closed" | .resolution = "accepted" | .acceptance = $request[0].acceptance)
' "$scratch/plan.json" > /dev/null

# Simulate an external application with the disposable fixture only.
jq -S .proposed "$scratch/plan.json" > "$case_dir/ticket-7.json"
reject_accept 'stale record fingerprint'
edit "$request" --arg digest "$(fingerprint)" ".expected_sha256 = \$digest"
./work propose-accept "$request" "$case_dir" |
    jq -e --arg sha256 "$(fingerprint)" '.outcome == "already-accepted" and
        .proposed == null and .prior.sha256 == $sha256' > /dev/null
edit "$case_dir/accept-seven.json" '.result = "skipped"'
reject_accept 'evidence-not-passing'
edit "$request" '.acceptance.input_digest = ("b" * 64)'
reject_accept 'already closed'

for change in '
    .source_revision = ("4" * 40)' '
    .target = "linux-arm64"' '
    .scope = ["tools/work/unrelated"]' '
    .input_digest = ("b" * 64)' '
    .tool = "fixture-check@other"'
do
    accept_fixture
    edit "$case_dir/accept-seven.json" "$change"
    reject_accept 'evidence-stale'
done
accept_fixture
rm "$case_dir/accept-seven.json"
reject_accept 'evidence-missing'
accept_fixture
edit "$case_dir/accept-seven.json" '.result = "skipped"'
reject_accept 'evidence-not-passing'
accept_fixture
edit "$case_dir/gate-linux-fixture.json" '.targets += ["linux-arm64"]'
jq '.id = "predecessor-arm" | .target = "linux-arm64"' "$base/evidence-exact.json" > "$case_dir/predecessor-arm.json"
edit "$case_dir/ticket-6.json" '.acceptance.evidence_ids += ["predecessor-arm"]'
reject_accept 'evidence-missing'
jq '.id = "accept-seven-arm" | .target = "linux-arm64"' "$case_dir/accept-seven.json" > "$case_dir/accept-seven-arm.json"
edit "$request" '.acceptance.evidence_ids += ["accept-seven-arm"]'
./work propose-accept "$request" "$case_dir" |
    jq -e '.outcome == "proposed" and .proposed.acceptance.evidence_ids == ["accept-seven","accept-seven-arm"]' > /dev/null
accept_fixture
edit "$request" '.scope = ["tools/work/unrelated"]'
reject_accept 'request scope does not match'
accept_fixture
edit "$case_dir/campaign-reader.json" '.disposition = "paused"'
reject_accept 'campaign-paused'
accept_fixture
edit "$case_dir/ticket-7.json" '.depends_on[0].id = "WRK-99"'
edit "$request" --arg digest "$(fingerprint)" ".expected_sha256 = \$digest"
reject_accept 'dependency-missing'
accept_fixture
edit "$case_dir/evidence-exact.json" '.result = "incomplete"'
reject_accept 'dependency-unaccepted'
accept_fixture
edit "$case_dir/ticket-6.json" '.depends_on = [{"id":"WRK-7","repo":"fixture/usr"}]'
reject_accept 'dependency-cycle'
accept_fixture
printf '\n' >> "$case_dir/ticket-7.json"
reject_accept 'stale record fingerprint'

printf '%s\n' 'work pilot checks passed'
