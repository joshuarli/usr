#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) exit 2 ;;
esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
export XSH_MODULE_PATH="$root/tools/mdtool"
runner="$root/bootstrap/xsh-run"
lock="$root/bootstrap/xsh-runtime.lock"
entry="$root/dotfiles/base/.local/bin/mdtool"
sh "$runner" "$triple" "$lock" --startup
mdtool() { "$entry" "$@"; }
expect_status() {
    expected=$1
    phrase=$2
    shift 2
    status=0
    mdtool "$@" > "$tmp/out" 2> "$tmp/err" || status=$?
    if test "$status" -ne "$expected"; then cat "$tmp/out" "$tmp/err" >&2; exit 1; fi
    test ! -s "$tmp/out"
    grep -F -e "$phrase" "$tmp/err" >/dev/null
}
cat > "$tmp/commands" <<'AUDITS'
links
anchors
refs
consumers
pointers
dups
router
check
AUDITS
mdtool commands > "$tmp/out" 2> "$tmp/err"
diff -u "$tmp/commands" "$tmp/out"
test ! -s "$tmp/err"
mdtool --help > "$tmp/help" 2> "$tmp/err"
test ! -s "$tmp/err"
grep -F 'Examples:' "$tmp/help" >/dev/null
grep -F '  mdtool check --since HEAD' "$tmp/help" >/dev/null
grep -F 'Full reference: mdtool -h' "$tmp/help" >/dev/null
grep '^  mdtool ' "$tmp/help" | sed -n '/^  mdtool links \[OPTIONS\]/,/^  mdtool version$/p' | awk '{print $2}' > "$tmp/help-order"
printf 'commands\nselftest\nversion\n' > "$tmp/meta"
cat "$tmp/commands" "$tmp/meta" > "$tmp/order"
diff -u "$tmp/order" "$tmp/help-order"
while IFS= read -r command; do
    mdtool "$command" -h > "$tmp/out"
    diff -u "$tmp/help" "$tmp/out"
done < "$tmp/order"
version=0.1.0
footer=$(sed -n '/^Maintained by Joshua Li:/,$p' "$tmp/help")
test "$(printf '%s\n' "$footer" | head -n 1)" = 'Maintained by Joshua Li: https://github.com/joshuarli/usr'
python3 - "$version" "$footer" "$runner" "$triple" "$lock" "$entry" <<'PTYTEST'
import errno
import os
import pty
import subprocess
import sys

version, footer, runner, target, lock, entry = sys.argv[1:]
prefix = [entry]
line = f"mdtool {version} (source tree)\n"
for arg in ("--version", "version"):
    cmd = prefix + [arg]
    pipe = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=10)
    assert (pipe.returncode, pipe.stdout, pipe.stderr) == (0, line, ""), pipe
    master, slave = pty.openpty()
    child = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=slave, stderr=subprocess.PIPE)
    os.close(slave)
    chunks = []
    try:
        while True:
            try:
                chunk = os.read(master, 4096)
            except OSError as error:
                if error.errno == errno.EIO:
                    break
                raise
            if not chunk:
                break
            chunks.append(chunk)
    finally:
        os.close(master)
    assert child.wait(timeout=10) == 0
    assert child.stderr.read() == b""
    child.stderr.close()
    assert b"".join(chunks).decode().replace("\r\n", "\n") == line + "\n" + footer + "\n"
PTYTEST
expect_status 2 'version takes no options' version extra
expect_status 2 'commands takes no options' commands --quiet
expect_status 2 'selftest takes no options' selftest extra
expect_status 2 'selftest takes no options' selftest --root .
mkdir "$tmp/selftest"
printf '{invalid metadata\n' > "$tmp/selftest/mdtool.json"
(cd "$tmp/selftest" && mdtool selftest > "$tmp/out" 2> "$tmp/err") || { cat "$tmp/err" >&2; exit 1; }
test ! -s "$tmp/out"
printf 'mdtool selftest: 7/7 checks passed\n' > "$tmp/selftest-expected"
diff -u "$tmp/selftest-expected" "$tmp/err"
test "$(ls -A "$tmp/selftest")" = mdtool.json
expect_status 2 'anchors requires at least one path' anchors
expect_status 2 'unknown ignore code: ZZZ' links --ignore ZZZ
expect_status 2 'invalid choice' not-a-command
expect_status 2 'unrecognized arguments: --nonsense' links --nonsense
expect_status 2 '--json and --verbose are mutually exclusive' links --json --verbose
expect_status 2 '--code is only valid for dups or check' links --code
expect_status 2 '--max-lines must be positive' router --max-lines 0
expect_status 2 'argument --root: expected one argument' links --root
(
# The plain-directory fixture must not inherit a checkout-local TMPDIR's Git root.
GIT_CEILING_DIRECTORIES=$(CDPATH='' cd -- "$tmp" && pwd -P)
export GIT_CEILING_DIRECTORIES
mkdir "$tmp/repo"
if git -C "$tmp/repo" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo 'non-Git mdtool fixture unexpectedly inherited a checkout' >&2
    exit 1
fi
printf '# Good\n' > "$tmp/repo/topic.md"
printf '[missing](absent.md)\n' > "$tmp/repo/index.md"
printf '# Dash\n' > "$tmp/repo/-dash.md"
mdtool --quiet anchors --root="$tmp/repo" -- -dash.md > "$tmp/out"
grep -F -- '-dash.md:1' "$tmp/out" >/dev/null
mdtool --root "$tmp/repo" links index.md --ignore=L001 --json --quiet > "$tmp/out"
test ! -s "$tmp/out"

# In an actual Git root, explicit untracked paths still need an opt-in.
git -C "$tmp/repo" init -q
expect_status 2 'scope matches no files: index.md' links --root "$tmp/repo" index.md --ignore=L001 --json --quiet
mdtool --root "$tmp/repo" links --untracked index.md --ignore=L001 --json --quiet > "$tmp/out"
test ! -s "$tmp/out"

# A document that isn't UTF-8 text is named, and the rest is still checked.
printf '# Caf\351\n' > "$tmp/repo/latin.md"
git -C "$tmp/repo" add -A
git -C "$tmp/repo" -c user.name=T -c user.email=t@example.test commit -qm one
note='latin.md:1:1: note IO01 file is missing or unreadable: latin.md'
broken='index.md:1:1: error L001 destination does not exist or escapes root: absent.md'
for command in links check; do
    status=0
    mdtool "$command" --root "$tmp/repo" --verbose --quiet --ignore T000 > "$tmp/out" || status=$?
    test "$status" -eq 1
    printf '%s\n%s\n' "$broken" "$note" | diff -u - "$tmp/out"
    mdtool "$command" --root "$tmp/repo" --verbose --quiet --ignore T000 --since HEAD > "$tmp/out"
    printf '%s\n' "$note" | diff -u - "$tmp/out"
done
)
printf 'mdtool native dispatcher/help/version contract passed\n'
