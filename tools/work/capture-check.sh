#!/bin/sh
# Exercise the checkout-local writer on Linux with disposable catalogs.
set -eu
cd "$(dirname "$0")"
: "${WORK_XSH:?set WORK_XSH to the absolute path of the verified usr XSH runtime}"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/usr-work-capture.XXXXXX")
pids=
cleanup() {
    for pid in $pids; do kill "$pid" 2>/dev/null || :; done
    for pid in $pids; do wait "$pid" 2>/dev/null || :; done
    rm -rf "$scratch"
}
interrupt() {
    signal=$1
    trap - 0 "$signal"
    cleanup
    kill -s "$signal" "$$"
}
trap cleanup 0
trap 'interrupt HUP' HUP
trap 'interrupt INT' INT
trap 'interrupt QUIT' QUIT
trap 'interrupt TERM' TERM

checkout=$scratch/checkout
work=$checkout/tools/work/work
mkdir -p "$checkout/tools/work"
cp work work.xsh "$checkout/tools/work/"
capture_root=$checkout/.work/tmp/work-capture
catalog=$capture_root/nested/catalog
export WORK_SCRATCH_CATALOG="$catalog"
mkdir -p "$catalog/records"
cp -R fixtures "$scratch/legacy"
cp fixtures/project.json "$catalog/records"
"$work" capture 'Only a title' > "$scratch/first.json"
id=$(jq -er '.ref.id' "$scratch/first.json")
cmp "$scratch/first.json" "$catalog/records/$id.json"
jq -e '
    keys == ["kind","ref","state","title","version"] and
    .kind == "ticket" and .version == 2 and .state == "open" and
    .title == "Only a title" and .ref.repo == "fixture/usr" and
    (.ref.id | test("^WRK-1[0-9]{36}$"))
' "$scratch/first.json" > /dev/null
"$work" snapshot-v2 "$catalog/records" > "$scratch/first-snapshot.json"
jq -e --arg id "$id" '
    (.tickets | length) == 1 and .tickets[0] as $row |
    $row.ref.id == $id and $row.campaign == null and $row.priority == null and
    $row.scope == [] and $row.gate_ids == [] and
    $row.readiness == {status:"not-eligible",reasons:[{code:"untriaged",ref:$row.ref}]}
' "$scratch/first-snapshot.json" > /dev/null

reject() {
    code=$1
    shift
    actual=0
    "$@" > "$scratch/refused.out" 2> "$scratch/refused.err" || actual=$?
    test "$actual" = "$code"
    test ! -s "$scratch/refused.out"
}
reject 2 env -u WORK_SCRATCH_CATALOG "$work" capture 'Missing scratch catalog'
reject 2 env WORK_SCRATCH_CATALOG=relative "$work" capture 'Relative catalog'
outside=$scratch/outside/catalog
mkdir -p "$outside/records"
cp fixtures/project.json "$outside/records"
for invalid in "$outside" "$checkout" "$checkout/.work/tmp" "$capture_root" "$capture_root/" \
    "$catalog/.." "$catalog//" "$capture_root/../../../.."; do
    reject 2 env WORK_SCRATCH_CATALOG="$invalid" "$work" capture 'Scratch boundary'
done
prefix_sibling=$capture_root-other
mkdir -p "$prefix_sibling/records"
cp fixtures/project.json "$prefix_sibling/records"
reject 2 env WORK_SCRATCH_CATALOG="$prefix_sibling" "$work" capture 'Similar prefix'
ln -s "$outside" "$capture_root/linked-catalog"
ln -s "$catalog" "$capture_root/internal-alias"
ln -s "$scratch/outside" "$capture_root/linked-parent"
for alias in linked-catalog linked-catalog/ internal-alias linked-parent/catalog; do
    reject 2 env WORK_SCRATCH_CATALOG="$capture_root/$alias" "$work" capture 'Directory alias'
done

# Mock each ancestor independently. All point to valid catalogs outside the
# lexical scratch subtree, even though the supplied path has the right prefix.
for part in .work .work/tmp .work/tmp/work-capture; do
    mock=$(mktemp -d "$scratch/mock.XXXXXX")
    mkdir -p "$mock/tools/work"
    cp work work.xsh "$mock/tools/work/"
    path=$mock/.work/tmp/work-capture/catalog
    link=$mock/$part
    external=$mock/external/${path#"$link/"}
    mkdir -p "$(dirname "$link")" "$external/records"
    cp fixtures/project.json "$external/records"
    ln -s "$mock/external" "$link"
    reject 2 env WORK_SCRATCH_CATALOG="$path" "$mock/tools/work/work" capture 'Linked ancestor'
    set -- "$external"/records/*
    test "$#" -eq 1
done

# Also refuse the direct XSH entry point outside the checkout scratch tree.
(
    cd "$outside"
    reject 2 env WORK_SCRATCH_CATALOG="$outside" "$WORK_XSH" \
        "$checkout/tools/work/work.xsh" capture 'Direct entry outside scratch'
)
set -- "$outside"/records/* "$prefix_sibling"/records/*
test "$#" -eq 2
reject 2 "$work" capture
reject 2 "$work" capture 'One argument' 'Too many'
reject 1 "$work" capture '   '
reject 1 "$work" capture "$(printf 'line one\nline two')"
oversize=$(awk 'BEGIN { for (i = 0; i < 65536; i++) printf "x" }')
reject 1 "$work" capture "$oversize"
grep -F 'record exceeds 64 KiB' "$scratch/refused.err" > /dev/null
mkdir "$capture_root/redirect"
ln -s "$catalog/records" "$capture_root/redirect/records"
reject 1 env WORK_SCRATCH_CATALOG="$capture_root/redirect" "$work" capture 'No redirection'
set -- "$catalog"/records/*
test "$#" -eq 2

# All processes submit the same title. Each result is a different saved ID.
i=0
while [ "$i" -lt 24 ]; do
    "$work" capture 'Same title' > "$scratch/race-$i.json" &
    child=$!
    pids="$pids $child"
    i=$((i + 1))
done
for pid in $pids; do wait "$pid"; done
pids=
jq -se 'length == 24 and ([.[].ref.id] | unique | length) == 24' "$scratch"/race-*.json > /dev/null
for receipt in "$scratch"/race-*.json; do
    filed=$(jq -er '.ref.id' "$receipt")
    cmp "$receipt" "$catalog/records/$filed.json"
done
"$work" snapshot-v2 "$catalog/records" > "$scratch/parallel.json"
jq -e '(.tickets | length) == 25' "$scratch/parallel.json" > /dev/null
entries=$(find "$catalog" -mindepth 1 -maxdepth 1)
test "$entries" = "$catalog/records"

# A real non-replacing rename is the visibility boundary. Inject a collision
# and kill a writer on each side of that boundary without timing races.
reject 1 strace -f -qq -e trace=renameat2 -e inject=renameat2:error=EEXIST:when=1 \
    -o "$scratch/collision.trace" "$work" capture 'Simulated destination collision'
grep -F RENAME_NOREPLACE "$scratch/collision.trace" > /dev/null
entries=$(find "$catalog" -mindepth 1 -maxdepth 1)
test "$entries" = "$catalog/records"
reject 137 strace -f -qq -e trace=renameat2 -e inject=renameat2:error=EINTR:signal=SIGKILL:when=1 \
    -o "$scratch/before.trace" "$work" capture 'Killed before publish'
grep -F 'killed by SIGKILL' "$scratch/before.trace" > /dev/null
"$work" snapshot-v2 "$catalog/records" > "$scratch/before.json"
cmp "$scratch/parallel.json" "$scratch/before.json"
reject 137 strace -f -qq -e trace=renameat2,fsync -e inject=fsync:error=EINTR:signal=SIGKILL:when=2 \
    -o "$scratch/after.trace" "$work" capture 'Published before acknowledgement'
grep -E 'renameat2\(.*RENAME_NOREPLACE\).* = 0' "$scratch/after.trace" > /dev/null
grep -F 'killed by SIGKILL' "$scratch/after.trace" > /dev/null
"$work" snapshot-v2 "$catalog/records" > "$scratch/after.json"
jq -e '
    (.tickets | length) == 26 and
    ([.tickets[] | select(.title == "Published before acknowledgement")] | length) == 1
' "$scratch/after.json" > /dev/null
"$work" capture 'Capture after process death' > "$scratch/recovered.json"

# The directory sync has completed when staging cleanup begins. A process
# kill there discards its buffered stdout but leaves one readable ticket.
reject 137 strace -f -qq -e trace=renameat2,fsync,unlinkat \
    -e inject=unlinkat:error=EINTR:signal=SIGKILL:when=1 \
    -o "$scratch/post-sync.trace" "$work" capture 'Published and synced before receipt'
awk '
    /renameat2.*RENAME_NOREPLACE.* = 0/ { published = 1 }
    published && /fsync.* = 0/ { synced = 1 }
    synced && /killed by SIGKILL/ { killed_after_sync = 1 }
    END { exit !killed_after_sync }
' "$scratch/post-sync.trace"
"$work" snapshot-v2 "$catalog/records" > "$scratch/post-sync.json"
jq -e '
    (.tickets | length) == 28 and
    ([.tickets[] | select(.title == "Published and synced before receipt")] | length) == 1
' "$scratch/post-sync.json" > /dev/null

# Fill a FIFO through a separate nonblocking open, then leave it unread.
# The first writer must publish while its receipt is blocked. The second
# writer can finish only if the first writer released the directory lock.
blocked_catalog=$capture_root/blocked-receipt
mkdir -p "$blocked_catalog/records"
cp fixtures/project.json "$blocked_catalog/records"
fifo=$scratch/receipts.fifo
mkfifo "$fifo"
exec 8<>"$fifo"
fill_status=0
LC_ALL=C dd if=/dev/zero of="$fifo" bs=4096 count=4096 oflag=nonblock 2> "$scratch/fill.err" || fill_status=$?
test "$fill_status" = 1
grep -F 'Resource temporarily unavailable' "$scratch/fill.err" > /dev/null
WORK_SCRATCH_CATALOG=$blocked_catalog timeout -k 1s 15s "$work" capture 'Blocked receipt' >&8 &
blocked_pid=$!
pids=$blocked_pid
started=$(date +%s)
deadline=$((started + 5))
while :; do
    set -- "$blocked_catalog"/records/WRK-*.json
    if [ -f "$1" ]; then break; fi
    now=$(date +%s)
    test "$now" -lt "$deadline"
done
kill -0 "$blocked_pid"
WORK_SCRATCH_CATALOG=$blocked_catalog timeout 5s "$work" capture 'Writer while stdout is blocked' > "$scratch/second-receipt.json"
kill -0 "$blocked_pid"
timeout 6s cat "$fifo" 8>&- > "$scratch/padded-receipt" &
drain_pid=$!
pids="$blocked_pid $drain_pid"
exec 8>&-
wait "$blocked_pid"
wait "$drain_pid"
pids=
tr -d '\000' < "$scratch/padded-receipt" > "$scratch/unblocked-receipt.json"
for result in "$scratch/unblocked-receipt.json" "$scratch/second-receipt.json"; do
    filed=$(jq -er '.ref.id' "$result")
    cmp "$result" "$blocked_catalog/records/$filed.json"
done
jq -e '.title == "Blocked receipt"' "$scratch/unblocked-receipt.json" > /dev/null
jq -e '.title == "Writer while stdout is blocked"' "$scratch/second-receipt.json" > /dev/null
set -- "$blocked_catalog"/records/*
test "$#" -eq 3

# A lost receipt is an observable failure even though one file was published.
# Two separate attempts with the same title still leave two distinct records.
lost_catalog=$capture_root/lost-receipt
mkdir -p "$lost_catalog/records"
cp fixtures/project.json "$lost_catalog/records"
for expected in 1 2; do
    status=0
    WORK_SCRATCH_CATALOG=$lost_catalog "$work" capture 'Same missing receipt' > /dev/full 2> "$scratch/lost.err" || status=$?
    test "$status" = 1
    grep -F 'record may already exist; inspect before retrying' "$scratch/lost.err" > /dev/null
    "$work" snapshot-v2 "$lost_catalog/records" > "$scratch/lost-$expected.json"
    jq -e --argjson expected "$expected" '
        (.tickets | length) == $expected and
        ([.tickets[].ref.id] | unique | length) == $expected and
        all(.tickets[]; .title == "Same missing receipt" and .state == "open")
    ' "$scratch/lost-$expected.json" > /dev/null
done
set -- "$lost_catalog"/records/*
test "$#" -eq 3

# Two independent callers compete for the reader's final supported slot.
limit=$capture_root/limit
mkdir -p "$limit/records"
cp fixtures/project.json "$limit/records"
awk -v directory="$limit/records" '
    BEGIN {
        for (i = 1; i <= 1022; i++) {
            file = directory "/WRK-" i ".json"
            printf "{\"kind\":\"ticket\",\"version\":2,\"ref\":{\"repo\":\"fixture/usr\",\"id\":\"WRK-%d\"},\"title\":\"Existing\",\"state\":\"open\"}\n", i > file
            close(file)
        }
    }
'
WORK_SCRATCH_CATALOG=$limit "$work" capture 'Last slot' > "$scratch/slot-a.json" 2> "$scratch/slot-a.err" &
slot_a=$!
WORK_SCRATCH_CATALOG=$limit "$work" capture 'Last slot' > "$scratch/slot-b.json" 2> "$scratch/slot-b.err" &
slot_b=$!
pids="$slot_a $slot_b"
status_a=0
status_b=0
wait "$slot_a" || status_a=$?
wait "$slot_b" || status_b=$?
pids=
case "$status_a:$status_b" in 0:1|1:0) ;; *) exit 1 ;; esac
"$work" snapshot-v2 "$limit/records" > "$scratch/full.json"
jq -e '
    (.tickets | length) == 1023 and ([.tickets[] | select(.title == "Last slot")] | length) == 1
' "$scratch/full.json" > /dev/null

# Replay into a disposable copy of the v1 fixture, then restore its untouched
# export. Irrespective of the new ID, every original row and file must match.
restore=$capture_root/restore
mkdir "$restore"
cp -R "$scratch/legacy" "$restore/records"
"$work" snapshot "$scratch/legacy" > "$scratch/legacy-v1.json"
"$work" snapshot-v2 "$scratch/legacy" > "$scratch/legacy-v2.json"
WORK_SCRATCH_CATALOG=$restore "$work" capture 'Temporary title' > "$scratch/temporary.json"
id=$(jq -er '.ref.id' "$scratch/temporary.json")
"$work" snapshot-v2 "$restore/records" > "$scratch/extended.json"
"$work" snapshot-v2 "$restore/records" > "$scratch/replayed.json"
cmp "$scratch/extended.json" "$scratch/replayed.json"
jq -cS --arg id "$id" '.tickets |= map(select(.ref.id != $id))' "$scratch/extended.json" > "$scratch/original-rows.json"
jq -cS . "$scratch/legacy-v2.json" > "$scratch/legacy-rows.json"
cmp "$scratch/original-rows.json" "$scratch/legacy-rows.json"
mv "$restore/records" "$scratch/extended-records"
cp -R "$scratch/legacy" "$restore/records"
diff -r "$scratch/legacy" fixtures
diff -r "$scratch/legacy" "$restore/records"
"$work" snapshot "$restore/records" > "$scratch/restored-v1.json"
cmp "$scratch/legacy-v1.json" "$scratch/restored-v1.json"
"$work" ready "$restore/records" > "$scratch/restored-ready.json"
"$work" ready "$scratch/legacy" > "$scratch/legacy-ready.json"
cmp "$scratch/restored-ready.json" "$scratch/legacy-ready.json"
printf '%s\n' 'Title capture passed: scratch aliases, 24 writers, final slot, collision, three kill points, blocked and lost receipts, legacy restore'
