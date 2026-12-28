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
print "real disk replay rejects bypass, wrong arguments, wrong output and fallback"
