##! The usr commands' --version: one plain line when redirected, with the maintainer footer once on a terminal.

use xsh_test

let root = p".".resolve()?
let scratch = fs.tempdir_in(fp"{root}/.work/tmp")?
let base = fp"{root}/dotfiles/base/.local/bin"
let cache = env.get_or("SYNC_XSH_CACHE", fp"{root}/.work/tmp/owned-version-xsh-cache".display())?

const MAINTAINER = "Maintained by Joshua Li: https://github.com/joshuarli/usr\n"
const NAMES = [
  "agent-admit", "agent-mail-check", "agent-run", "archive-branch", "cleanup-sessions", "close-stale-prs", "codex-api",
  "codex-campaign-closeout", "cpu-guard", "cpu-watch", "drive-artifacts", "gh-cancel-pr-runs", "gh-thread", "ghostty-fda-check",
  "gpu-gate-ready", "memtop", "perf-gate-ready", "pi-codex-api", "pk", "pr-watch", "sbx", "setup-git-client.sh", "spkill",
  "subagent-bridge", "subagent-bridge-reload", "sweep", "workflow-lint", "worktree-prepare", "worktree-retire", "experiment",
  "session-inspect",
]

proc commands() -> Map[Path] {
  var found: Map[Path] = {}
  for name in NAMES { found = found.set(name, fp"{base}/{name}") }
  if system.uname()?.sysname == "Linux" { found = found.set("cpu-slot", fp"{root}/dotfiles/linux/.local/bin/cpu-slot") }
  found
}

proc on_terminal(command: Path, dir: Path) -> Result[Str, Error] {
  let pty = unix.open_pty()?
  let overlay: Map[Bytes] = {SYNC_XSH_CACHE: bytes.from_text(cache)}
  let child = spawn process.command_argv(command, [command.display(), "--version"], cwd: dir, env: overlay,
    stdin: p"/dev/null", stdout: fp"{pty.name}")?
  unix.close_fd(pty.replica)?
  let output = xsh_test.pty_read(pty.master, "", 600)?
  let status = xsh_test.reaped([child], 30s)?
  let _ = unix.close_fd(pty.master)
  xsh_test.same_int(f"{command.name()} on a terminal", status.exit_code()?, 0)?
  Ok(output.text.replace("\r\n", with: "\n"))
}

proc version_case(name: Str, command: Path, line: Str) -> Result[Unit, Error] {
  let dir = scratch.host_path()?
  let ran = xsh_test.exec([command.display(), "--version"], dir, overlay: {SYNC_XSH_CACHE: cache}, limit: 180s)?
  xsh_test.expect(ran.code == 0, f"{name} --version exit {ran.code}: {ran.err}")?
  xsh_test.same(f"{name} redirected", ran.out, line)?
  let shown = on_terminal(command, dir)?
  xsh_test.expect(shown.starts_with(line + "\n" + MAINTAINER), f"{name} on a terminal: {shown}")?
  xsh_test.same_int(f"{name} footers", shown.split(MAINTAINER).len() - 1, 1)
}

proc rejected_case(name: Str) -> Result[Unit, Error] {
  let ran = xsh_test.exec([fp"{base}/{name}".display(), "--version"], scratch.host_path()?, input: "{}")?
  xsh_test.same_int(f"{name} --version", ran.code, 2)?
  xsh_test.same(f"{name} stdout", ran.out, "")?
  xsh_test.has(name, ran.err, f"(try {name} -h)")
}

var failures = 0
for {key: name, value: command} in commands() {
  if !xsh_test.report(name, version_case(name, command, f"{name} 1 (source tree)\n")) { failures += 1 }
}
if !xsh_test.report("git-tune", version_case("git-tune", fp"{base}/git-tune", "git-tune 2.0.0 (source tree)\n")) { failures += 1 }
if !xsh_test.report("harness-enabled", version_case("harness-enabled", fp"{base}/harness-enabled", "harness-enabled 1.0 (source tree)\n")) { failures += 1 }
for name in ["ecount", "gr", "worktree-create", "worktree-remove"] {
  if !xsh_test.report(f"{name} refuses --version", rejected_case(name)) { failures += 1 }
}
scratch.close()?
exit 1 when failures > 0
