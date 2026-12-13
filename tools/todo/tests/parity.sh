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
exec sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/parity.xsh" "$root" "$root/dotfiles/base/.local/bin/todo"
