#!/bin/sh
# Tests for perf-gate-ready: the gate decides on load per core, and status mode reports load with memory, swap and disk.
# The Linux paths read a stand-in /proc.

root=$(CDPATH='' cd -P "$(dirname "$0")/.." && pwd -P)
script="$root/dotfiles/base/.local/bin/perf-gate-ready"
nfailed=0

mkdir -p "$root/.work/tmp"
scratch=$(mktemp -d "$root/.work/tmp/perf-gate-ready.XXXXXX") || exit 1
trap 'rm -rf "$scratch"' 0

# Help must exit before reading host state or invoking external commands.
ln -s /bin/cat "$scratch/cat"
for option in -h --help; do
    out=$(PATH="$scratch" /bin/sh "$script" "$option" 2>&1)
    got=$?
    case "$got:$out" in
        0:*'usage: perf-gate-ready'*) printf 'ok: help %s\n' "$option" ;;
        *) printf 'FAIL: help %s (exit %s: %s)\n' "$option" "$got" "$out"; nfailed=$((nfailed + 1)) ;;
    esac
    printf '%s\n' "$out" | grep -Fxq 'Examples:' || nfailed=$((nfailed + 1))
    printf '%s\n' "$out" | grep -Fxq '  perf-gate-ready -1' || nfailed=$((nfailed + 1))
    printf '%s\n' "$out" | grep -Fxq '  perf-gate-ready -s .' || nfailed=$((nfailed + 1))
    printf '%s\n' "$out" | grep -Fq -- '-1       check' || nfailed=$((nfailed + 1))
    printf '%s\n' "$out" | grep -Fq -- '-s       report' || nfailed=$((nfailed + 1))
done

# proc <name> <MemAvailable kB> <SwapFree kB>: a 32 GiB host with 8 GiB of swap
proc () {
    mkdir -p "$scratch/$1"
    printf '3.21 2.00 1.00 1/100 1\n' > "$scratch/$1/loadavg"
    printf 'MemTotal:       33554432 kB\nMemAvailable:   %s kB\nSwapTotal:       8388608 kB\nSwapFree:        %s kB\n' "$2" "$3" > "$scratch/$1/meminfo"
}

# expect <wanted exit> <description> <proc dir name> <wanted text in output or ''> [VAR=value ...]
expect () {
    wanted=$1; what=$2; dir=$3; text=$4; shift 4
    out=$(env PERF_GATE_PROC="$scratch/$dir" "$@" sh "$script" -s "$scratch" 2>&1)
    got=$?
    case "$out" in *"$text"*) found=yes ;; *) found=no ;; esac
    if [ "$got" = "$wanted" ] && [ "$found" = yes ]; then
        printf 'ok: %s\n' "$what"
    else
        printf 'FAIL: %s (wanted exit %s with "%s", got exit %s: %s)\n' "$what" "$wanted" "$text" "$got" "$out"
        nfailed=$((nfailed + 1))
    fi
}

proc roomy 16777216 8388608
proc lowmem 1048576 8388608
proc swapping 16777216 1048576

expect 0 'plenty of memory and swap is roomy' roomy 'perf-gate-ready: ok' PERF_GATE_MIN_DISK_GIB=0
expect 0 'the line reports free memory in GiB' roomy 'mem_free=50% (16.0 of 32.0 GiB)' PERF_GATE_MIN_DISK_GIB=0
expect 0 'lanes follow free memory over the lane size' roomy 'lanes_by_memory=4' PERF_GATE_MIN_DISK_GIB=0 PERF_GATE_LANE_GIB=4
expect 0 'load is reported per core and never decides the verdict' roomy 'load=3.21' PERF_GATE_MIN_DISK_GIB=0
expect 75 'low free memory is constrained' lowmem 'memory 3% free' PERF_GATE_MIN_DISK_GIB=0
expect 75 'heavy swap use is constrained' swapping 'swap 88% used' PERF_GATE_MIN_DISK_GIB=0
expect 75 'low free disk is constrained' roomy 'disk' PERF_GATE_MIN_DISK_GIB=100000000
expect 0 'a lowered memory threshold accepts the same host' lowmem 'perf-gate-ready: ok' PERF_GATE_MIN_DISK_GIB=0 PERF_GATE_MIN_MEM_PCT=1

mkdir -p "$scratch/empty"
printf '0.5 0.5 0.5 1/1 1\n' > "$scratch/empty/loadavg"
expect 1 'a stand-in without meminfo is an error' empty 'no meminfo'

# gate <wanted exit> <description> <proc dir name> [VAR=value ...]: gate mode, one check
gate () {
    wanted=$1; what=$2; dir=$3; shift 3
    out=$(env PERF_GATE_PROC="$scratch/$dir" "$@" sh "$script" -1 2>&1)
    got=$?
    if [ "$got" = "$wanted" ]; then
        printf 'ok: %s\n' "$what"
    else
        printf 'FAIL: %s (wanted exit %s, got exit %s: %s)\n' "$what" "$wanted" "$got" "$out"
        nfailed=$((nfailed + 1))
    fi
}

gate 0 'a load under the per-core limit is quiet' roomy PERF_GATE_MAX_LOAD=100
gate 75 'a load over the per-core limit is busy' roomy PERF_GATE_MAX_LOAD=0.0001
gate 0 'memory pressure does not make the gate busy' lowmem PERF_GATE_MAX_LOAD=100

# A host whose /proc/stat advances during the sample window with <busy> of every 100 ticks
# non-idle: short-lived processes that never raise the load average still count. The gate
# scales the fraction by this host's core count, so the busy case uses half of every core.
sampled () {
    mkdir -p "$scratch/$1"
    printf '0.10 0.10 0.10 1/100 1\n' > "$scratch/$1/loadavg"
    printf 'cpu  1000 0 1000 100000 0 0 0 0 0 0\ncpu0 1 0 1 1 0 0 0 0 0 0\n' > "$scratch/$1/stat"
    awk -v b="$2" 'BEGIN { printf "cpu  %d 0 1000 %d 0 0 0 0 0 0\n", 1000 + 32 * b, 100000 + 32 * (100 - b) }' > "$scratch/$1/stat.next"
}
sampled_gate () {
    wanted=$1; what=$2; dir=$3; shift 3
    gate "$wanted" "$what" "$dir" PERF_GATE_SAMPLE_S=1 PERF_GATE_MAX_LOAD=100 PATH="$sample_bin:$PATH" "$@"
}

# The sample window's sleep advances the stand-in counters, so the test does not race the clock.
sample_bin="$scratch/sample-bin"
mkdir -p "$sample_bin"
printf '#!/bin/sh\n' > "$sample_bin/ps"
cat > "$sample_bin/sleep" <<'SLEEP'
#!/bin/sh
mv "$PERF_GATE_PROC/stat.next" "$PERF_GATE_PROC/stat"
SLEEP
chmod +x "$sample_bin/ps" "$sample_bin/sleep"
sampled idle-sampled 1
sampled bursty 50
sampled_gate 0 'an idle sampled host is quiet' idle-sampled
sampled_gate 75 'bursts of CPU time under a low load average make the host busy' bursty
for setting in PERF_GATE_SAMPLE_S=abc PERF_GATE_SAMPLE_S=0 PERF_GATE_MAX_BUSY_CORES=abc PERF_GATE_MAX_LOAD=1.2.3; do
    sampled invalid 50
    gate 2 "an invalid $setting is refused rather than passing the host" invalid PATH="$sample_bin:$PATH" "$setting"
done
sampled bursty-raised 50
sampled_gate 0 'a raised busy-core limit accepts the same bursts' bursty-raised PERF_GATE_MAX_BUSY_CORES=100000

ps_bin="$scratch/ps-bin"
mkdir -p "$ps_bin"
cat > "$ps_bin/ps" <<'EOF'
#!/bin/sh
cat <<'PROCESS_LIST'
0 1 0 1 0.0 0.0 128 4000 2-00:00:00 Ss /sbin/launchd
501 40 1 40 0.0 0.0 512 8000 01:00:00 S /usr/bin/manager --mode worker
501 41 40 41 150.0 0.1 4096 16000 00:10:00 R /Applications/Virtualization.app/Contents/MacOS/com.apple.Virtualization --vm guest
501 42 41 42 2.0 0.1 1024 8000 00:01:00 S /usr/bin/child --serve
501 43 40 43 0.0 0.1 1024 8000 00:01:00 S /usr/bin/sibling
PROCESS_LIST
EOF
cat > "$ps_bin/launchctl" <<'EOF'
#!/bin/sh
cat <<'LAUNCHD_INFO'
resource coalition = {
	ID = 1
	name = application.example.vmhost
	bundle ID = com.example.vmhost
}
LAUNCHD_INFO
EOF
chmod +x "$ps_bin/ps"
chmod +x "$ps_bin/launchctl"
tree_out=$(env PERF_GATE_PROC="$scratch/roomy" PERF_GATE_MAX_LOAD=100 PATH="$ps_bin:$PATH" sh "$script" -1 2>&1)
tree_status=$?
tree_found=yes
for expected in \
    'perf-gate-ready: hot process tree (>= 100% CPU)' \
    'pid=1 ppid=0' \
    'pid=40 ppid=1' \
    'pid=41 ppid=40' \
    'pid=42 ppid=41' \
    'command=/Applications/Virtualization.app/Contents/MacOS/com.apple.Virtualization --vm guest' \
    'perf-gate-ready: app bundle attribution pid=41 bundle_id=com.example.vmhost'
do
    if ! printf '%s\n' "$tree_out" | grep -F "$expected" >/dev/null; then
        tree_found=no
    fi
done
if printf '%s\n' "$tree_out" | grep -F 'pid=43' >/dev/null; then sibling_found=yes; else sibling_found=no; fi
if [ "$tree_status" = 0 ] && [ "$tree_found" = yes ] && [ "$sibling_found" = no ]; then
    printf 'ok: a hot process reports its full tree and macOS owner attribution\n'
else
    printf 'FAIL: hot process tree (wanted exit 0 with ancestors, descendants, full command and owner attribution, without siblings; got exit %s: %s)\n' "$tree_status" "$tree_out"
    nfailed=$((nfailed + 1))
fi

# Required commands that emit plausible output and then fail must not produce a verdict.
REAL_AWK=$(command -v awk) || exit 1
export REAL_AWK
fail_bin="$scratch/fail-bin"
mkdir -p "$fail_bin" "$scratch/mac"
cat > "$fail_bin/ps" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$fail_bin/getconf" <<'EOF'
#!/bin/sh
echo 8
EOF
cat > "$fail_bin/sysctl" <<'EOF'
#!/bin/sh
case "$*" in
    *vm.loadavg*) echo '{ 0.00 0.00 0.00 }' ;;
    *hw.memsize*) echo 17179869184 ;;
    *vm.swapusage*) echo 'total = 1024.00M  used = 0.00M  free = 1024.00M'; [ "${FAIL_SWAP:-0}" = 0 ] ;;
esac
EOF
cat > "$fail_bin/memory_pressure" <<'EOF'
#!/bin/sh
echo 'System-wide memory free percentage: 100%'
[ "${FAIL_MEM:-0}" = 0 ]
EOF
cat > "$fail_bin/df" <<'EOF'
#!/bin/sh
printf 'Filesystem 1024-blocks Used Available Capacity Mounted\nfixture 999999999 1 999999998 1%% /\n'
[ "${FAIL_DF:-0}" = 0 ]
EOF
cat > "$fail_bin/awk" <<'EOF'
#!/bin/sh
case "$*" in
    *MemAvailable*) failure=${FAIL_MEMINFO:-0} ;;
    *'l / c > m'*) failure=${FAIL_LOAD:-0} ;;
    *'u > m'*) failure=${FAIL_BUSY:-0} ;;
    *) failure=0 ;;
esac
if [ "$failure" != 0 ]; then
    case "$*" in *MemAvailable*) echo '33554432 16777216 8388608 8388608' ;; *) echo 0 ;; esac
    exit 47
fi
exec "$REAL_AWK" "$@"
EOF
cat > "$fail_bin/sleep" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$fail_bin"/*
expect 0 'valid macOS status output is accepted' mac 'perf-gate-ready: ok' PATH="$fail_bin:/usr/bin:/bin:/usr/sbin:/sbin" PERF_GATE_MIN_DISK_GIB=0
for failure in FAIL_SWAP FAIL_MEM FAIL_DF; do
    expect 1 "$failure with partial output is unreadable" mac 'cannot read' PATH="$fail_bin:/usr/bin:/bin:/usr/sbin:/sbin" "$failure=1" PERF_GATE_MIN_DISK_GIB=0
done
expect 1 'failed meminfo parsing with partial output is unreadable' roomy 'cannot read' PATH="$fail_bin:/usr/bin:/bin:/usr/sbin:/sbin" FAIL_MEMINFO=1
for failure in FAIL_LOAD FAIL_BUSY; do
    gate 1 "$failure with partial output is unreadable" idle-sampled PATH="$fail_bin:/usr/bin:/bin:/usr/sbin:/sbin" "$failure=1" PERF_GATE_MAX_LOAD=100
done

host_os=$(uname -s) || exit 1
if [ "$host_os" = Darwin ]; then
    out=$(env PATH=/usr/bin:/bin PERF_GATE_MIN_MEM_PCT=0 PERF_GATE_MAX_SWAP_PCT=100 PERF_GATE_MIN_DISK_GIB=0 sh "$script" -s "$scratch" 2>&1)
    got=$?
    case "$out" in
        *'sysctl: command not found'*|*'cannot read load average'*|*'cannot read memory size'*|*'cannot read memory pressure'*|*'cannot find sysctl'*) broken=yes ;;
        *) broken=no ;;
    esac
    case "$out" in
        *'load='*'mem_free='*'swap='*) reported=yes ;;
        *) reported=no ;;
    esac
    if [ "$got" = 0 ] && [ "$broken" = no ] && [ "$reported" = yes ]; then
        printf 'ok: sysctl is found with /usr/sbin off PATH\n'
    else
        printf 'FAIL: sysctl off PATH (wanted exit 0 with load, memory and swap, got exit %s: %s)\n' "$got" "$out"
        nfailed=$((nfailed + 1))
    fi
else
    printf 'ok: sysctl off PATH case skipped (not Darwin)\n'
fi

echo "testing finished."
[ "$nfailed" -eq 0 ]
