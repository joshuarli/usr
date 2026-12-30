#!/bin/sh
set -eu
entry=$(realpath "$0")
here=${entry%/*}
root=$(CDPATH='' cd -- "$here/../../.." && pwd)
host=$(uname -sm)
case "$host" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'todo parity: unsupported XSH host: %s\n' "$host" >&2; exit 2 ;;
esac
TMPDIR=$(CDPATH='' cd -- "${TMPDIR:-$root/.work/tmp}" && pwd -P)
XSH_PREPARED_CACHE=$TMPDIR/todo-prepared
SYNC_XSH_CACHE=${SYNC_XSH_CACHE:-$TMPDIR/todo-runtime}
export TMPDIR XSH_PREPARED_CACHE SYNC_XSH_CACHE
launcher=$root/dotfiles/base/.local/bin/todo
entry=$root/tools/todo/run.sh
[ ! -L "$entry" ]
footer="Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"
"$launcher" --version >/dev/null
python3 -I - "$launcher" "$footer" <<'PTYTEST'
import errno
import os
import pty
import subprocess
import sys
launcher, footer = sys.argv[1:3]
line = "todo 0.1.0 (source tree)\n"
for argv in (["--version"], ["version"]):
    captured = subprocess.run([launcher] + argv, capture_output=True, text=True, stdin=subprocess.DEVNULL)
    assert (captured.returncode, captured.stdout, captured.stderr) == (0, line, ""), (argv, captured)
    master, slave = pty.openpty()
    child = subprocess.Popen([launcher] + argv, stdin=subprocess.DEVNULL, stdout=slave, stderr=subprocess.PIPE)
    os.close(slave)
    chunks = []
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
    os.close(master)
    assert child.wait(timeout=30) == 0, argv
    assert child.stderr.read() == b"", argv
    child.stderr.close()
    terminal = b"".join(chunks).decode().replace("\r\n", "\n")
    assert terminal == line + "\n" + footer + "\n", (argv, terminal)
    assert terminal.count("Maintained by Joshua Li") == 1, argv
print("todo version: terminal and captured forms agree")
PTYTEST
# A standalone project uses its own workspace root, with the older setting as a fallback.
workspace=$(mktemp -d "$TMPDIR/todo-workspace.XXXXXXXX")
trap 'rm -rf -- "$workspace"' EXIT
mkdir -p "$workspace/home/repos/example/standalone" "$workspace/empty"
project=$workspace/home/repos/example/standalone
git -c init.templateDir= init -q "$project"
git -C "$project" remote add origin https://example.invalid/example/standalone.git
printf 'Prefix: TST\nNext: 1\n' > "$project/TODO.md"
(cd "$project" && "$launcher" add --json - >/dev/null <<'JSON'
{"priority":"P2","title":"Standalone fixture","area":"Workspace","where":"README","problem":"Fixture","recommendation":"Test the declared root","acceptance":"It passes.","fix_with":"none","effort":"S"}
JSON
)
# P0 is the top priority: it is accepted, sorts first, and round-trips through check.
(cd "$project" && "$launcher" add --json - >/dev/null <<'JSON'
{"priority":"P0","title":"Owner priority fixture","area":"Workspace","where":"README","problem":"Fixture","recommendation":"Sort it first","acceptance":"It passes.","fix_with":"none","effort":"S"}
JSON
)
check_entry() {
  status=0
  "$@" > "$workspace/actual-out" 2> "$workspace/actual-err" || status=$?
  [ "$status" -eq "$expected_status" ]
  cmp "$workspace/expected-out" "$workspace/actual-out"
  cmp "$workspace/expected-err" "$workspace/actual-err"
}
compare_entry() {
  expected_status=$1
  shift
  status=0
  "$launcher" "$@" > "$workspace/expected-out" 2> "$workspace/expected-err" || status=$?
  [ "$status" -eq "$expected_status" ]
  check_entry "$entry" "$@"
  check_entry sh "$entry" "$@"
}
(
  cd "$project"
  compare_entry 0 --help
  compare_entry 0 --file TODO.md list --priority P0,P2 --json
  compare_entry 1 --file missing.md list
)
printf 'todo checkout entry: direct and sh invocations match launcher\n'
(cd "$project" && "$launcher" check && "$launcher" fmt --check && "$launcher" list --json) > "$workspace/p0"
first=$(sed -n 's/.*"id": *"\([A-Z]*-[0-9]*\)".*/\1/p' "$workspace/p0" | head -n 1)
[ "$first" = TST-2 ] || { printf 'todo parity: P0 did not sort first: %s\n' "$first" >&2; exit 1; }
(
  cd "$workspace/empty"
  export HOME="$workspace/home"
  unset TODO_REPOS_ROOT REPOMOD_ROOT
  "$launcher" show TST-1 > "$workspace/default"
  TODO_REPOS_ROOT="$HOME/repos" REPOMOD_ROOT=relative "$launcher" show TST-1 > "$workspace/explicit"
  REPOMOD_ROOT="$HOME/repos" "$launcher" show TST-1 > "$workspace/legacy"
  cmp "$workspace/default" "$workspace/explicit"
  cmp "$workspace/default" "$workspace/legacy"
  if TODO_REPOS_ROOT=relative "$launcher" show TST-1 > "$workspace/out" 2> "$workspace/error"; then exit 1; fi
  grep -Fx 'todo: TODO_REPOS_ROOT must be an absolute directory' "$workspace/error"
)
rm -rf -- "$workspace"
trap - EXIT
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/typed.xsh" "$launcher"
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/parity.xsh" "$root" "$root/dotfiles/base/.local/bin/todo"
