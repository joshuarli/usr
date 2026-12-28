use replay_common as rc
use real_disk

let _ = rc.catch_interrupt()
let work = rc.work_path()
if !work.exists()? { work.mkdir(parents: true)? }
let scratch = fs.tempdir_in(work)?
defer { scratch.close()? }
let root = scratch.host_path()?
let binary = if args.is_empty() { rc.build_native(true)? } else { path.absolute(Path(args[0]))? }
let command = rc.production_command("disk", "PostToolUse")?
real_disk.check(root / "good", binary, command)?
assert real_disk.check(root / "bypass", binary, "true") is Err(_), "real disk replay accepted a bypass"
assert real_disk.check(root / "wrong-argv", binary, "exec \"$HOME/.local/bin/usr-hook\" mail") is Err(_), "real disk replay accepted the wrong arguments"
let bad = root / "bad"
bad.write("#!/bin/sh\nif [ \"$1\" = --version ]; then printf 'usr-hook test\\n'; else printf wrong; fi\n", mode: 0o755)?
assert real_disk.check(root / "wrong-output", bad, command) is Err(_), "real disk replay accepted wrong output"
let fallback = root / "fallback"
fallback.write("#!/bin/sh\nif [ \"$1\" = --version ]; then printf 'usr-hook test\\n'; else exec \"$HOME/.local/bin/agent-disk-pressure\" hook; fi\n", mode: 0o755)?
assert real_disk.check(root / "fallback-run", fallback, command) is Err(_), "real disk replay accepted a reference fallback"
let candidate = root / "candidate"
let modules = rc.root_path() / "tools/agent-disk-pressure/src"
let invoke = "XSH_MODULE_PATH=" + shlex.quote(modules.display()) + " exec " + shlex.quote(rc.xsh_exe()?.display()) + " " + shlex.quote((modules / "agent-disk-pressure.xsh").display()) + " -- \"$@\"\n"
candidate.write("#!/bin/sh\n" + invoke, mode: 0o755)?
real_disk.check(root / "three", binary, command, compiled: candidate)?
candidate.write("#!/bin/sh\nexit 0\n", mode: 0o755)?
assert real_disk.check(root / "silent", binary, command, compiled: candidate) is Err(_), "accepted a silent candidate"
candidate.write("#!/bin/sh\nif [ \"$1\" = hook ]; then printf wrong; exit 1; fi\n" + invoke, mode: 0o755)?
assert real_disk.check(root / "broken-hook", binary, command, compiled: candidate) is Err(_), "accepted a broken hook with working status"
assert real_disk.check(root / "launcher", binary, command, compiled: rc.root_path() / "dotfiles/base/.local/bin/agent-disk-pressure") is Err(_), "accepted the reference launcher as a compiled candidate"
print "real disk replay rejects bypass, wrong arguments, wrong output, fallback and broken candidates"
