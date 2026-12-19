#!/bin/sh
# Tests for host/update: host autodetection and routing. The upgrader
# itself is faked, so no host state is touched; `plan` (the default)
# and `apply` must reach the alpine upgrader, escalated through doas
# or sudo, and every other host must refuse.
set -eu

root=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
update=$root/host/update

TMPDIR=${TMPDIR:-/tmp}
tmp=$(mktemp -d "$TMPDIR/update-test.XXXXXX")
trap 'rm -rf "$tmp"' 0
trap 'exit 1' HUP INT TERM

fail() { printf 'update-test: %s\n' "$*" >&2; exit 1; }

# Fake host: a copy of the dispatcher plus a recording upgrader.
mkdir -p "$tmp/fake-host/alpine"
cp "$update" "$tmp/fake-host/update"
chmod +x "$tmp/fake-host/update"
cat >"$tmp/fake-host/alpine/upgrade.sh" <<'FAKE'
#!/bin/sh
printf '%s\n' "$*" > "$UPDATE_LOG"
FAKE
chmod +x "$tmp/fake-host/alpine/upgrade.sh"

# Escalation stubs: log the call, then run the real command.
mkdir -p "$tmp/doas-bin" "$tmp/sudo-bin"
cat >"$tmp/doas-bin/doas" <<'DOAS'
#!/bin/sh
printf 'doas %s\n' "$*" >> "$DOAS_LOG"
exec "$@"
DOAS
cat >"$tmp/sudo-bin/sudo" <<'SUDO'
#!/bin/sh
printf 'sudo %s\n' "$*" >> "$SUDO_LOG"
exec "$@"
SUDO
chmod +x "$tmp/doas-bin/doas" "$tmp/sudo-bin/sudo"
# The root branch cannot be faked: `id` is a busybox builtin in /bin/sh,
# so no PATH stub shadows it. It is the same check host/setup.sh uses,
# and upgrade.sh refuses non-root itself.

printf 'ID=alpine\n' >"$tmp/alpine"
printf 'ID=debian\n' >"$tmp/debian"
# Escalation tests run the dispatcher with a fake doas/sudo, so they
# simulate a process that may elevate: NoNewPrivs off. The harness and
# GNU make both set it on, which would trip the guard before doas.
printf 'NoNewPrivs:\t0\n' >"$tmp/nnp-off-status"

# Default (no verb) plans, escalating through doas when doas is present.
status=0
env OS_RELEASE="$tmp/alpine" PROC_STATUS="$tmp/nnp-off-status" UPDATE_LOG="$tmp/plan.log" PATH="$tmp/doas-bin:$PATH" DOAS_LOG="$tmp/doas.log" \
	sh "$tmp/fake-host/update" >"$tmp/plan.out" 2>"$tmp/plan.err" || status=$?
[ "$status" -eq 0 ] || { cat "$tmp/plan.err"; fail "alpine plan exited $status"; }
grep -qx 'plan' "$tmp/plan.log" || fail "default verb passed wrong argv: $(cat "$tmp/plan.log" 2>/dev/null)"
grep -q '^doas sh ' "$tmp/doas.log" || fail "plan did not escalate through doas: $(cat "$tmp/doas.log" 2>/dev/null)"

# Explicit apply reaches the upgrader with apply.
status=0
env OS_RELEASE="$tmp/alpine" PROC_STATUS="$tmp/nnp-off-status" UPDATE_LOG="$tmp/apply.log" PATH="$tmp/doas-bin:$PATH" DOAS_LOG="$tmp/doas.log" \
	sh "$tmp/fake-host/update" apply >"$tmp/apply.out" 2>"$tmp/apply.err" || status=$?
[ "$status" -eq 0 ] || { cat "$tmp/apply.err"; fail "alpine apply exited $status"; }
grep -qx 'apply' "$tmp/apply.log" || fail "apply passed wrong argv: $(cat "$tmp/apply.log" 2>/dev/null)"

# sudo is the fallback when doas is absent. PATH holds only the stub
# plus symlinked coreutils, so the real /usr/bin/doas cannot win.
mkdir -p "$tmp/sudo-only"
ln -sf /bin/sh "$tmp/sudo-only/sh"
for tool in awk dirname env; do
	# Busybox applets report bare names from `command -v`; their files
	# live at /usr/bin/<name> as symlinks to /bin/busybox.
	if [ -x "/usr/bin/$tool" ]; then
		ln -sf "/usr/bin/$tool" "$tmp/sudo-only/$tool"
	else
		fail "no executable $tool for isolated test"
	fi
done
ln -sf "$tmp/sudo-bin/sudo" "$tmp/sudo-only/sudo"
status=0
UPDATE_LOG="$tmp/sudo.log" env OS_RELEASE="$tmp/alpine" PROC_STATUS="$tmp/nnp-off-status" \
	PATH="$tmp/sudo-only" SUDO_LOG="$tmp/sudo-call.log" \
	sh "$tmp/fake-host/update" plan >"$tmp/sudo.out" 2>"$tmp/sudo.err" || status=$?
[ "$status" -eq 0 ] || { cat "$tmp/sudo.err"; fail "sudo plan exited $status"; }
grep -qx 'plan' "$tmp/sudo.log" || fail "sudo plan passed wrong argv"
grep -q '^sudo sh ' "$tmp/sudo-call.log" || fail "plan did not fall back to sudo: $(cat "$tmp/sudo-call.log" 2>/dev/null)"

# No escalation path at all: refuse instead of running unprivileged.
# /bin/sh is linked directly: `command -v sh` resolves to the user's sh
# shim, which needs a full PATH to find the real shell.
mkdir -p "$tmp/empty-bin"
ln -sf /bin/sh "$tmp/empty-bin/sh"
for tool in awk dirname; do
	if [ -x "/usr/bin/$tool" ]; then ln -sf "/usr/bin/$tool" "$tmp/empty-bin/$tool"; else fail "no executable $tool for isolated test"; fi
done
status=0
env OS_RELEASE="$tmp/alpine" PROC_STATUS="$tmp/nnp-off-status" UPDATE_LOG="$tmp/noesc.log" PATH="$tmp/empty-bin" \
	sh "$tmp/fake-host/update" plan >"$tmp/noesc.out" 2>"$tmp/noesc.err" || status=$?
[ "$status" -ne 0 ] || fail "unprivileged host without doas/sudo ran the upgrader"
grep -q 'requires root' "$tmp/noesc.err" || fail "no-escalation refusal unclear: $(cat "$tmp/noesc.err")"
[ ! -e "$tmp/noesc.log" ] || fail "upgrader ran despite missing escalation"

# NO_NEW_PRIVS (what GNU make sets on recipe shells) makes setuid
# elevation impossible, so refuse with the right invocation instead of
# letting doas fail with "not installed setuid".
printf 'NoNewPrivs:\t1\n' >"$tmp/nnp-status"
status=0
env OS_RELEASE="$tmp/alpine" PROC_STATUS="$tmp/nnp-status" UPDATE_LOG="$tmp/nnp.log" \
	PATH="$tmp/doas-bin:$PATH" DOAS_LOG="$tmp/doas.log" \
	sh "$tmp/fake-host/update" apply >"$tmp/nnp.out" 2>"$tmp/nnp.err" || status=$?
[ "$status" -ne 0 ] || fail "NO_NEW_PRIVS host dispatched anyway"
grep -q 'cannot escalate' "$tmp/nnp.err" || fail "NO_NEW_PRIVS refusal unclear: $(cat "$tmp/nnp.err")"
grep -q 'doas make update UPDATE_ARGS=apply' "$tmp/nnp.err" || fail "NO_NEW_PRIVS apply refusal omits the invocation: $(cat "$tmp/nnp.err")"
[ ! -e "$tmp/nnp.log" ] || fail "upgrader ran under NO_NEW_PRIVS"

status=0
env OS_RELEASE="$tmp/alpine" PROC_STATUS="$tmp/nnp-status" UPDATE_LOG="$tmp/nnp2.log" \
	PATH="$tmp/doas-bin:$PATH" DOAS_LOG="$tmp/doas.log" \
	sh "$tmp/fake-host/update" >"$tmp/nnp2.out" 2>"$tmp/nnp2.err" || status=$?
[ "$status" -ne 0 ] || fail "NO_NEW_PRIVS plan dispatched anyway"
grep -q 'run: doas make update$' "$tmp/nnp2.err" || fail "NO_NEW_PRIVS plan refusal unclear: $(cat "$tmp/nnp2.err")"

# Unknown hosts refuse and name the supported host.
status=0
env OS_RELEASE="$tmp/debian" UPDATE_LOG="$tmp/debian.log" PATH="$tmp/doas-bin:$PATH" DOAS_LOG="$tmp/doas.log" \
	sh "$tmp/fake-host/update" plan >"$tmp/debian.out" 2>"$tmp/debian.err" || status=$?
[ "$status" -ne 0 ] || fail "debian host was not refused"
grep -q 'no upgrader for host debian' "$tmp/debian.err" || fail "debian refusal unclear: $(cat "$tmp/debian.err")"
grep -q 'supported hosts: alpine' "$tmp/debian.err" || fail "debian refusal does not name alpine"
[ ! -e "$tmp/debian.log" ] || fail "upgrader ran for debian"

# A missing os-release is a refusal, not a dispatch to a guess.
status=0
env OS_RELEASE="$tmp/missing" PATH="$PATH" sh "$tmp/fake-host/update" >"$tmp/missing.out" 2>"$tmp/missing.err" || status=$?
[ "$status" -ne 0 ] || fail "missing os-release was not refused"

# Bad verbs are usage errors and never dispatch.
status=0
env OS_RELEASE="$tmp/alpine" PATH="$PATH" sh "$tmp/fake-host/update" frobnicate >"$tmp/bad.out" 2>"$tmp/bad.err" || status=$?
[ "$status" -ne 0 ] || fail "unknown verb was not refused"
grep -q 'unrecognized argument' "$tmp/bad.err" || fail "unknown verb did not report usage: $(cat "$tmp/bad.err")"

status=0
env OS_RELEASE="$tmp/alpine" PATH="$PATH" sh "$tmp/fake-host/update" plan extra >"$tmp/extra.out" 2>"$tmp/extra.err" || status=$?
[ "$status" -ne 0 ] || fail "extra argument was not refused"

# Help exits 0 without dispatching.
env OS_RELEASE="$tmp/alpine" PATH="$PATH" sh "$tmp/fake-host/update" --help >"$tmp/help.out" 2>"$tmp/help.err" || fail "help failed"
grep -q 'usage: update' "$tmp/help.out" || fail "help printed no usage"

# make update is wired to the dispatcher (dry run: nothing is upgraded).
make -n -C "$root" update | grep -q 'sh host/update' || fail "make update does not invoke host/update"

printf 'update-test: ok\n'
