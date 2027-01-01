##! Tests for `src/su-exec.c`: the identity it gives a command, and the arguments it refuses. A case that changes identity needs root. It runs in a mount namespace of its own with a made-up /etc/passwd and /etc/group, so the host's accounts are neither used nor changed.

use xsh_test
use sdk

let source = p".".resolve()?

const PASSWD = """root:x:0:0:root:/root:/bin/sh
alice:x:4001:4002:made-up user:/home/alice:/bin/sh
"""
const GROUP = """root:x:0:
alice:x:4002:
team:x:4003:alice
extra:x:4004:alice
"""
# Runs `su-exec SPEC COMMAND...` as root on the made-up accounts: DIR SPEC COMMAND...
const ENTER = """
set -eu
mount --bind "$1/passwd" /etc/passwd
mount --bind "$1/group" /etc/group
cd /
tool=$1/su-exec
shift
exec "$tool" "$@"
"""
# Prints the real, effective, saved and file-system ids, the supplementary groups and HOME.
const IDENTITY = "while read -r key rest; do case $key in Uid:|Gid:|Groups:) set -- $rest; printf '%s%s ' \"$key\" \"$*\" ;; esac; done </proc/self/status; printf 'HOME:%s' \"$HOME\""

proc build(dir: Path) -> Result[Path, Error] {
  let tool = fp"{dir}/su-exec"
  let closure = sdk.acquire(source / ".work/tmp/su-exec-compiler")?
  sdk.compile_static(closure, source / "src/su-exec.c", tool, ["-Wall", "-Wextra", "-Werror"])?
  fp"{dir}/passwd".write(PASSWD)?
  fp"{dir}/group".write(GROUP)?
  fp"{dir}/enter".write(ENTER)?
  Ok(tool)
}

# How to become root in a mount namespace of its own: directly as root, through sudo on a GitHub runner, or null.
proc privileged() -> Result[List[Str]?, Error] {
  let hosted = (env.get("GITHUB_ACTIONS") ?? "") == "true"
  let enter = if hosted { ["sudo", "-n", "unshare", "-m"] } else { ["unshare", "-m"] }
  let entered = match xsh_test.exec(enter + ["true"], source) {
    Ok(ran) => ran.code == 0
    Err(_) => false
  }
  return Ok(enter) when entered
  xsh_test.expect(!hosted, "this runner cannot become root in a mount namespace")?
  print "note: identity cases need root and a mount namespace, so they did not run"
  Ok(null)
}

type Privileged = {enter: List[Str], dir: Path}

proc as_root(p: Privileged, spec: Str, command: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(p.enter + ["sh", f"{p.dir}/enter", p.dir.display(), spec] + command, source, {HOME: "/keep"})
}

proc becomes(p: Privileged, spec: Str, uid: Int, gid: Int, groups: Str, home: Str) -> Result[Unit, Error] {
  let ran = as_root(p, spec, ["sh", "-c", IDENTITY])?
  let ids = f"Uid:{uid} {uid} {uid} {uid} Gid:{gid} {gid} {gid} {gid} Groups:{groups} HOME:{home}"
  xsh_test.same(f"identity for {json.encode(spec)?}", f"{ran.code} {ran.out}{ran.err}", f"0 {ids}")
}

proc accounts(p: Privileged) -> Result[Unit, Error] {
  becomes(p, "alice", 4001, 4002, "4002 4003 4004", "/home/alice")?
  becomes(p, "alice:", 4001, 4002, "4002 4003 4004", "/home/alice")?
  becomes(p, "4001", 4001, 4002, "4002 4003 4004", "/home/alice")?
  becomes(p, "root", 0, 0, "0", "/root")
}

# A named group replaces the account's own group and all its supplementary groups.
proc explicit_groups(p: Privileged) -> Result[Unit, Error] {
  becomes(p, "alice:team", 4001, 4003, "4003", "/home/alice")?
  becomes(p, "alice:4003", 4001, 4003, "4003", "/home/alice")?
  becomes(p, "alice:5006", 4001, 5006, "5006", "/home/alice")?
  becomes(p, "alice:4294967294", 4001, 4294967294, "4294967294", "/home/alice")
}

# Without a user the caller's stays, and its account names the groups.
proc empty_user(p: Privileged) -> Result[Unit, Error] {
  becomes(p, ":team", 0, 4003, "4003", "/root")?
  becomes(p, "", 0, 0, "0", "/root")?
  becomes(p, ":", 0, 0, "0", "/root")
}

# As in the original su-exec, a number without an account keeps the caller's group, here root's.
proc numbers_without_an_account(p: Privileged) -> Result[Unit, Error] {
  becomes(p, "5005", 5005, 0, "0", "/")?
  becomes(p, "5005:5006", 5005, 5006, "5006", "/")?
  becomes(p, "4294967294:team", 4294967294, 4003, "4003", "/")
}

proc command_outcomes(p: Privileged) -> Result[Unit, Error] {
  let status = as_root(p, "alice", ["sh", "-c", "printf '%s|' \"$@\"; exit 7", "sh", "a b", ""])?
  xsh_test.same("the command's arguments and exit code", f"{status.code} {status.out}{status.err}", "7 a b||")?
  let missing = as_root(p, "alice", ["/no/such/command"])?
  xsh_test.same_int("missing command exit", missing.code, 1)?
  xsh_test.has("missing command message", missing.err, "/no/such/command: No such file or directory")
}

# A missing command is refused before anything changes, and exits 1 as su-exec 0.3 does.
proc usage_exit(tool: Path) -> Result[Unit, Error] {
  let bare = xsh_test.exec([tool.display()], source)?
  xsh_test.same_int("missing command exit", bare.code, 1)?
  xsh_test.has("missing command usage", bare.out, "Usage:")?
  let spec_only = xsh_test.exec([tool.display(), "alice"], source)?
  xsh_test.same_int("missing command exit with a user", spec_only.code, 1)?
  xsh_test.has("missing command usage with a user", spec_only.out, "Usage:")?
  Ok(())
}

# Refused before anything changes, so these need no root: the message shows that it was su-exec, not the kernel, that refused.
proc refuses(tool: Path, spec: Str, message: Str) -> Result[Unit, Error] {
  let ran = xsh_test.exec([tool.display(), spec, "echo", "ran"], source)?
  xsh_test.same(f"output for {json.encode(spec)?}", f"{ran.code} {ran.out}", "1 ")?
  xsh_test.has(f"message for {json.encode(spec)?}", ran.err, message)
}

proc numbers_out_of_range(tool: Path) -> Result[Unit, Error] {
  for number in ["4294967296", "4294967295", "4294971297", "18446744073709551616", "-1", "-4294967296", "-18446744073709551616"] {
    refuses(tool, number, f"user number out of range: {number}")?
    refuses(tool, f"{number}:0", f"user number out of range: {number}")?
    refuses(tool, f":{number}", f"group number out of range: {number}")?
    refuses(tool, f"0:{number}", f"group number out of range: {number}")?
  }
  Ok()
}

proc unknown_names(tool: Path) -> Result[Unit, Error] {
  refuses(tool, "no-such-user", "getpwnam(no-such-user)")?
  refuses(tool, "0x0", "getpwnam(0x0)")?
  refuses(tool, ":no-such-group", "getgrnam(no-such-group)")?
  refuses(tool, "0:0:0", "getgrnam(0:0)")
}

let scratch = fs.tempdir()?
defer { scratch.close()? }
let dir = scratch.host_path()?
let tool = build(dir)?
var failures = 0
if !xsh_test.report("numbers-out-of-range", numbers_out_of_range(tool)) { failures += 1 }
if !xsh_test.report("unknown-names", unknown_names(tool)) { failures += 1 }
if !xsh_test.report("usage-exit", usage_exit(tool)) { failures += 1 }
let enter = privileged()?
if enter != null {
  let p = Privileged(enter: enter, dir: dir)
  if !xsh_test.report("accounts", accounts(p)) { failures += 1 }
  if !xsh_test.report("explicit-groups", explicit_groups(p)) { failures += 1 }
  if !xsh_test.report("empty-user", empty_user(p)) { failures += 1 }
  if !xsh_test.report("numbers-without-an-account", numbers_without_an_account(p)) { failures += 1 }
  if !xsh_test.report("command-outcomes", command_outcomes(p)) { failures += 1 }
}
exit 1 when failures > 0
print "su-exec cases passed"
