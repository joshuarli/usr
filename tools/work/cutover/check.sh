#!/bin/sh
# Reconcile the inert fixture under the legacy oracle and the pinned reader.
set -eu
cd "$(dirname "$0")"
: "${WORK_XSH:?set WORK_XSH to the usr-locked executable}"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
trap 'exit 1' HUP INT TERM
catalog=$scratch/catalog
manifest=$scratch/manifest.json
scan=$scratch/scan.json
legacy=$scratch/legacy.md
work=../work

digest() {
    sha256sum < "$1" | cut -d ' ' -f 1
}

catalog_digest() {
    for file in "$1"/*.json; do
        jq -cn --arg path "${file##*/}" --arg sha "$(digest "$file")" '{key:$path,value:$sha}'
    done | jq -csSj from_entries | sha256sum | cut -d ' ' -f 1
}

edit() {
    file=$1
    shift
    jq "$@" "$file" > "$scratch/edited.json"
    mv "$scratch/edited.json" "$file"
}

reset() {
    rm -rf "$catalog"
    cp -R "$scratch/base" "$catalog"
    cp manifest.json "$manifest"
    cp scan.json "$scan"
    cp legacy.md "$legacy"
}

refresh_catalog() {
    edit "$manifest" --arg sha "$(catalog_digest "$catalog")" ".catalog.sha256 = \$sha"
}

refresh_scan() {
    edit "$manifest" --arg sha "$(digest "$scan")" ".scan_sha256 = \$sha"
}

reject() {
    needle=$1
    shift
    status=0
    "$work" cutover-dry-run "$manifest" "$scan" "$legacy" "$catalog" "$@" > "$scratch/invalid.out" 2> "$scratch/invalid.err" || status=$?
    test "$status" -eq 1 || test "$status" -eq 2
    test ! -s "$scratch/invalid.out"
    grep -F -- "$needle" "$scratch/invalid.err" > /dev/null
}

mkdir "$scratch/base"
for file in project.json gate-linux-fixture.json ticket-6.json ticket-7.json; do
    cp "../fixtures/$file" "$scratch/base/$file"
done
jq '.required_tickets |= map(select(.id == "WRK-6" or .id == "WRK-7"))' ../fixtures/campaign-reader.json > "$scratch/base/campaign.json"
jq --arg reference "sha256:$(digest receipt.txt)" ".reference = \$reference" ../fixtures/evidence-exact.json > "$scratch/base/evidence.json"
reset

# Independently run the pinned legacy oracle, using the file whose digest is cited.
todo=$(CDPATH='' cd -- ../../todo/src && pwd)/todo.py
(
    cd "$scratch"
    python3 -I "$todo" --file legacy.md list --json > legacy-list.json
    python3 -I "$todo" --file legacy.md ready --json > legacy-ready.json
)
jq -e --slurpfile list "$scratch/legacy-list.json" --slurpfile ready "$scratch/legacy-ready.json" '
    [.tickets[] | {id:.ref.id,title,priority}] == [$list[0].tickets[] | {id,title,priority}] and
    [.tickets[] | select(.ready).ref.id] == [$ready[0].tickets[].id]
' "$scan" > /dev/null
jq -e --arg reference "sha256:$(digest receipt.txt)" '.checked_receipts[0].reference == $reference' "$scan" > /dev/null

"$work" cutover-dry-run "$manifest" "$scan" "$legacy" "$catalog" > "$scratch/report.json"
"$work" cutover-dry-run "$manifest" "$scan" "$legacy" "$catalog" > "$scratch/retry.json"
cmp expected.json "$scratch/report.json"
cmp "$scratch/report.json" "$scratch/retry.json"
diff -r "$scratch/base" "$catalog"
cmp manifest.json "$manifest"
cmp scan.json "$scan"
cmp legacy.md "$legacy"

printf '\n' >> "$legacy"
reject 'stale or mismatched legacy input'
reset
edit "$manifest" '.source.revision = ("d" * 40)'
reject 'stale or mismatched legacy input'
reset
edit "$scan" '.tickets[0].ready = false'
reject 'stale or mismatched legacy input'
reset
printf '\n' >> "$catalog/ticket-7.json"
reject 'stale or mismatched catalog input'
reset
edit "$manifest" '.tickets += [.tickets[0]]'
reject 'duplicate, missing or unexpected ticket mapping'
reset
edit "$manifest" '.tickets = [.tickets[1]]'
reject 'duplicate, missing or unexpected ticket mapping'
reset
edit "$manifest" '.tickets[1].ownership = {"kind":"owner","holder":"someone-else"}'
reject 'competing ownership'
reset
edit "$manifest" '.review.revision = "unreviewed"'
reject 'invalid cohort review reference'
reset
edit "$manifest" '.tickets[0].ownership = null'
reject 'known ownership omitted'
reset
edit "$manifest" '.tickets[1].readiness.status = "blocked"'
reject 'unreviewed candidate disposition or readiness'
reset
edit "$scan" '.checked_receipts = []'
refresh_scan
reject 'missing or mismatched independently checked receipt'
reset
edit "$scan" '.checked_receipts[0].target = "different-target"'
refresh_scan
reject 'missing or mismatched independently checked receipt'
reset
edit "$catalog/evidence.json" '.reference = "worker-prompt"'
edit "$scan" '.checked_receipts[0].reference = "worker-prompt"'
refresh_catalog
refresh_scan
reject 'missing or mismatched independently checked receipt'
reset
edit "$manifest" '.writer = ["lane-89","second-writer"]'
reject 'writer'
reset
edit "$manifest" '.rollback.trigger = "when-needed"'
reject 'rollback must name'
reset
edit "$manifest" '.rollback.restore.revision = ("d" * 40)'
reject 'rollback must name'
reset
edit "$catalog/ticket-7.json" '.depends_on[0].id = "WRK-99"'
refresh_catalog
reject 'unresolved dependency closure'
reset
edit "$catalog/ticket-6.json" '.depends_on = [{"id":"WRK-7","repo":"fixture/usr"}]'
refresh_catalog
reject 'dependency-cycle'

# A1 has identical bytes on both queries. B2 invalidates B1's accepted prerequisite.
b1=$scratch/b1
b2=$scratch/b2
mkdir "$b1"
cp "$scratch/base/gate-linux-fixture.json" "$b1/gate.json"
jq '.repo = "fixture/elsewhere" | .revision = ("b" * 40)' "$scratch/base/project.json" > "$b1/project.json"
jq '.required_tickets = [{"id":"WRK-6","repo":"fixture/elsewhere"}]' "$scratch/base/campaign.json" > "$b1/campaign.json"
jq '.ref.repo = "fixture/elsewhere"' "$scratch/base/ticket-6.json" > "$b1/ticket.json"
jq '.ticket.repo = "fixture/elsewhere"' "$scratch/base/evidence.json" > "$b1/evidence.json"
cp -R "$b1" "$b2"
edit "$b2/project.json" '.revision = ("c" * 40)'
edit "$b2/evidence.json" '.result = "skipped"'
"$work" show WRK-6 "$b1" | jq -e '.accepted' > /dev/null
"$work" show WRK-6 "$b2" | jq -e '.accepted == false' > /dev/null
for dependent in 7 6; do
    reset
    edit "$catalog/ticket-$dependent.json" '.depends_on = [{"repo":"fixture/elsewhere","id":"WRK-6"}]'
    refresh_catalog
    a1_digest=$(catalog_digest "$catalog")
    "$work" snapshot "$catalog" "$b1" > "$scratch/a1-b1.json"
    "$work" snapshot "$catalog" "$b2" > "$scratch/a1-b2.json"
    test "$(catalog_digest "$catalog")" = "$a1_digest"
    jq -e --slurpfile old "$scratch/a1-b1.json" '
        .revision == $old[0].revision and
        ($old[0].tickets[] | select(.ref.id == "WRK-7") | .readiness.status == "ready") and
        (.tickets[] | select(.ref.id == "WRK-7") |
           .readiness.status == "blocked" and .readiness.reasons[0].code == "dependency-unaccepted")
    ' "$scratch/a1-b2.json" > /dev/null
    edit "$manifest" --slurpfile old "$scratch/a1-b1.json" "
        .tickets |= map(. as \$entry | .readiness = (\$old[0].tickets[] | select(.ref == \$entry.ref) | .readiness))
    "
    reject 'single-repository cutover' "$b2"
    reject "external dependency closure: fixture/usr:WRK-$dependent -> fixture/elsewhere:WRK-6"
done
printf '%s\n' 'Cutover dry-run fixtures passed'
