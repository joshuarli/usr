#!/bin/sh
# Prove on an emulated ThinkPad X200 that the public setup command works on a processor older than x86-64-v3. Run it by hand:
# it is slow, and no hook, default check or CI job starts it.
set -eu
usage() {
	cat <<'EOF'
usage: vm-x200.sh [--desktop] [--live | --revision REVISION] [--from STAGE] [--until STAGE] [--keep]

Install stock Alpine on ext4 in an emulated Core 2 Duo, run the public setup command from the
console once, answer what it asks, wait while it restarts and carries on by itself, and then use
the result: checks, repeated sync, and sync without a network.

  --desktop            choose desktop, not server, and use the graphical session
  --live               run the public setup command on the ISO with a blank disk
  --revision REVISION  test this committed revision of the checkout, such as HEAD, not what is
                       published
  --keep               keep the disks in .work/x200, about 8 GiB
  --from STAGE         start from the kept disk of a stage
  --until STAGE        stop when the disk of a stage is kept
  -h, --help           show this help

The stages are installed and provisioned. --from and --until keep the disks.
EOF
}
die() { printf 'x200: %s\n' "$*" >&2; exit 2; }

here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
work=$root/.work/x200
log=$root/.work/x200.log
keep=''
from=''
set -- "$@" --
while [ "$1" != -- ]; do
	case $1 in
	-h | --help) usage; exit 0 ;;
	--keep) keep=1; shift ;;
	--desktop | --live) set -- "$@" "$1"; shift ;;
	--revision | --from | --until)
		[ "$2" != -- ] || die "$1 needs a value"
		[ "$1" = --revision ] || keep=1
		[ "$1" != --from ] || from=$2
		set -- "$@" "$1" "$2"
		shift 2
		;;
	*) usage >&2; die "unknown option $1" ;;
	esac
done
shift

missing=''
for tool in qemu-system-x86_64 qemu-img curl unzip git ssh ssh-keygen; do
	command -v "$tool" >/dev/null || missing="$missing $tool"
done
[ -z "$missing" ] || die "missing:$missing"
[ -z "$from" ] || [ -f "$work/$from.qcow2" ] || die "there is no kept disk of the stage $from in $work"
mkdir -p "$work"
clean() { [ -n "$keep" ] || rm -rf "$work"; }
interrupted() {
	trap - "$1" 0
	clean
	printf 'x200: interrupted; %s has the progress\n' "$log" >&2
	kill -"$1" "$$"
}
trap clean 0
trap 'interrupted INT' INT
trap 'interrupted TERM' TERM
free=$(df -Pk "$work" | awk 'NR == 2 { print int($4 / 1048576) }')
[ "$free" -ge 12 ] || die "$work has $free GiB free and the disks need 12"
if [ -r /proc/meminfo ]; then
	free=$(awk '$1 == "MemAvailable:" { print int($2 / 1048576) }' /proc/meminfo)
	[ "$free" -ge 6 ] || die "$free GiB of memory is available and the machine needs 6"
fi

printf 'x200: started; %s has the progress\n' "$log"
set -- sh "$here/../vm/module.sh" run "$here/vm-x200.xsh" "$work" "$@"
if command -v agent-admit >/dev/null; then
	set -- agent-admit --class agent --name x200 --memory-max 5632M --wait 2h -- "$@"
fi
status=0
"$@" >"$log" 2>&1 || status=$?
if [ "$status" -ne 0 ] && [ -f "$work/console.log" ]; then cp "$work/console.log" "$log.console"; fi
if [ "$status" -eq 0 ]; then
	printf 'x200: PASS; %s\n' "$log"
else
	printf 'x200: FAIL (status %s); %s and %s.console\n' "$status" "$log" "$log" >&2
	exit 1
fi
