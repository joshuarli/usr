##! What an agent on this machine may do to a boxes environment.
##!
##! Every operation is a command that "boxes exec" runs inside the environment. Nothing here opens, or even learns, the
##! place on this machine where a workspace is kept: code inside can have planted links, Git hooks and Git settings
##! there. Whatever an operation returns was written by the environment, and is data.

use text

## Why an operation did not happen. `Refused` is a decision made here, and `Failed` is what boxes or the environment reported.
export error EnvironmentError = Refused | Failed

## What separates an environment from the machine that holds it.
export enum Isolation { Native, Container, Vm }

## One environment, and the boxes that reaches it. An empty `host` is this machine.
export type Environment = {boxes: Path, host: Str, name: Str}

## What a command printed, cut at a limit, and how it ended.
export type Reply = {status: Int, output: Bytes, errors: Str, cut: Bool, timed_out: Bool}

## What a command may use: time, and bytes of output.
export type Bounds = {seconds: Int, bytes: Int}

## Something in a directory.
export type Entry = {kind: Str, name: Str}

type Inspected = {name: Str, isolation: Str, state: Str}

## The largest file that a tool reads or writes as a whole.
export const FILE_BYTES = 1048576
## Bounds for the interface's own short commands.
export const SHORT = Bounds(seconds: 60, bytes: FILE_BYTES)

const ERROR_BYTES = 65536
# How long boxes may take beyond the command's own limit before it is ended here.
const GRACE_SECONDS = 20
# What boxes itself needs. Everything else of this process's variables, such as a model credential, stays here.
const PASSED = ["PATH", "HOME", "USER", "LOGNAME", "TMPDIR", "BOXES_DATA", "XDG_CACHE_HOME", "XDG_DATA_HOME"]

# Runs boxes and keeps the start of what it prints. An environment that sends more than LIMITED lets through has changed
# the programs that LIMITED uses, so boxes is then cut off.
const BOUNDED = r"""bytes=$1 error_bytes=$2 kept=$3
shift 3
{ { { "$@" 3>&-; echo "$?" >"$kept/status"; } 2>&1 >&3 | head -c "$error_bytes" >"$kept/errors"; } 3>&1; } | head -c "$bytes" >"$kept/output"
"""
# Runs a command inside with limits on its time and output. The rest of the output is dropped inside: the container
# engine serves others too, and must not carry what nobody reads. Killing boxes does not end what it started in a
# container, so the time limit is kept inside as well. A command ends with everything it started, which would hold the
# output open. Those processes are found by a variable that they inherit, because one that starts a session of its own
# leaves the process group. Only one that also drops its variables is missed. Where there is no /proc, the process group
# has to do. The image's own programs come first here, because an environment can write to directories on its PATH.
const LIMITED = r"""limit=$1 bytes=$2 error_bytes=$3 mark=SWARM_CALL=$4
shift 4
theirs=$PATH
PATH=/usr/bin:/bin:$PATH
head=$(command -v head) cat=$(command -v cat) date=$(command -v date) sleep=$(command -v sleep) grep=$(command -v grep) env=$(command -v env)
PATH=$theirs
bound() { "$head" -c "$1"; "$cat" >/dev/null; }
started() { [ ! -d /proc/self ] || "$grep" -l "$mark" /proc/[0-9]*/environ 2>/dev/null; }
signal() {
  for file in $(started); do
    file=${file%/environ}
    kill "-$1" "${file#/proc/}" 2>/dev/null
  done
  [ -d /proc/self ] || kill "-$1" "-$command" 2>/dev/null
}
timed() {
  exec 8>&2 2>/dev/null
  [ -d /proc/self ] || set -m
  began=$("$date" +%s)
  "$env" "$mark" "$@" <&7 2>&8 7<&- 8>&- &
  command=$!
  { "$env" "$mark" "$sleep" "$limit" && signal TERM && "$env" "$mark" "$sleep" 5; signal KILL; } >/dev/null 7<&- 8>&- &
  watch=$!
  wait "$command"
  ended=$?
  [ "$(($("$date" +%s) - began))" -lt "$limit" ] || ended=124
  tries=0
  signal KILL
  while [ -n "$(started)" ] && [ "$tries" -lt 100 ]; do
    signal KILL
    tries=$((tries + 1))
  done
  [ -d /proc/self ] || kill -KILL "-$watch" 2>/dev/null
  return "$ended"
}
exec 4>&1 5>&2 7<&0
status=$({ { { timed "$@" 3>&- 4>&- 5>&- 6>&-; echo "$?" >&3; } 2>&6 | bound "$bytes" >&4; } 6>&1 | bound "$error_bytes" >&5; } 3>&1)
exit "$status"
"""
# A relative path gets a prefix, so that no path is taken for an option.
const PLACE = r"""case $1 in /*) at=$1 ;; *) at=./$1 ;; esac
"""
const READ = PLACE + r"""[ -e "$at" ] || { echo "there is no such file" >&2; exit 1; }
[ -f "$at" ] || { echo "not a regular file" >&2; exit 1; }
exec head -c "$2" "$at"
"""
const WRITE = PLACE + r"""held=$(mktemp) || exit
trap 'rm -f "$held"' 0
cat >"$held" || exit
[ "$(wc -c <"$held")" -eq "$2" ] || { echo "the content did not arrive whole, so nothing was written" >&2; exit 1; }
mkdir -p "${at%/*}/" && cat "$held" >"$at"
"""
const LIST = PLACE + r"""cd "$at" || exit
for entry in * .[!.]* ..?*; do
  if [ -L "$entry" ]; then kind=link
  elif [ -d "$entry" ]; then kind=directory
  elif [ -f "$entry" ]; then kind=file
  elif [ -e "$entry" ]; then kind=other
  else continue; fi
  printf '%s/%s\0' "$kind" "$entry"
done
"""

## The boxes command on this machine.
export proc locate_boxes() -> Result[Path, Error] {
  if let Ok(found) = process.which("boxes") { return Ok(found) }
  let checkout = fp"{env.get("HOME")?}/repos/boxes/bin/boxes"
  if checkout.exists()? { return Ok(checkout) }
  Err(EnvironmentError.Failed("boxes is neither on PATH nor at ~/repos/boxes/bin/boxes"))
}

proc passed_variables(host: Str) -> List[Str] {
  let names = PASSED + (if host == "" { [] } else { ["SSH_AUTH_SOCK"] })
  [f"{name}={env.get(name) ?? ""}" for name in names if env.get(name) is Ok(_)]
}

pure boxes_words(environment: Environment, words: List[Str]) -> List[Str] {
  [environment.boxes.display()] + (if environment.host == "" { [] } else { ["--host", environment.host] }) + words
}

# Run boxes, and leave what it printed in `kept`/output.
proc call(environment: Environment, words: List[Str], input: Bytes, bounds: Bounds, kept: Path) -> Result[Reply, Error] {
  let argv = ["env", "-i"] + passed_variables(environment.host) + ["/bin/sh", "-c", BOUNDED, "sh", f"{bounds.bytes + 1}", f"{ERROR_BYTES * 2}", kept.display()] +
    boxes_words(environment, words)
  let plan = process.command_argv("/usr/bin/env", argv, stdin: input, timeout: time.seconds(bounds.seconds + GRACE_SECONDS))
  let began = time.monotonic()?
  let overdue = match process.run(plan) {
    Ok(_) => false
    Err(ProcessError.Timeout {..}) => true
    Err(failure) => { return Err(failure) }
  }
  let status = if overdue { 124 } else { fp"{kept}/status".read_text()?.trim().parse_int()? }
  let output = fp"{kept}/output".read_bytes() ?? bytes.from_text("")
  let errors = text.decoded(fp"{kept}/errors".read_bytes() ?? bytes.from_text(""))
  Ok(Reply(status:, output: output.slice(0, if output.len() > bounds.bytes { bounds.bytes } else { output.len() }), errors:,
    cut: output.len() > bounds.bytes, timed_out: overdue or (status == 124 and time.monotonic()? - began >= bounds.seconds * 1000000000)))
}

## Run a program inside, in the workspace, and leave what it printed in `kept`/output. `words` reach it as they are.
export proc inside_to(environment: Environment, words: List[Str], input: Bytes, bounds: Bounds, kept: Path) -> Result[Reply, Error] {
  call(environment, ["exec", environment.name, "--", "/bin/sh", "-c", LIMITED, "sh", f"{bounds.seconds}", f"{bounds.bytes + 1}", f"{ERROR_BYTES}", f"{process.current_pid()?}-{time.monotonic()?}"] + words, input, bounds, kept)
}

## Run a program inside, in the workspace. `words` reach it as they are.
export proc inside(environment: Environment, words: List[Str], input: Bytes, bounds: Bounds) -> Result[Reply, Error] {
  tempdir kept { inside_to(environment, words, input, bounds, kept)? }
}

proc script(environment: Environment, source: Str, words: List[Str], input: Bytes, bounds: Bounds) -> Result[Reply, Error] {
  for word in words { if "\0" in word { return Err(EnvironmentError.Refused("a name or pattern cannot contain a NUL character")) } }
  inside(environment, ["/bin/sh", "-c", source, "sh"] + words, input, bounds)
}

## The output of a command that had to succeed completely.
export pure whole(reply: Reply, what: Str) -> Result[Bytes, Error] {
  if reply.timed_out { return Err(EnvironmentError.Failed(f"{what}: it took too long")) }
  # What sends more is cut off, so its status then tells nothing.
  if reply.cut { return Err(EnvironmentError.Failed(f"{what}: more than {reply.output.len()} bytes")) }
  if reply.status != 0 { return Err(EnvironmentError.Failed(f"{what}: {if reply.errors.trim() == "" { f"exit status {reply.status}" } else { reply.errors.trim() }}")) }
  Ok(reply.output)
}

pure parse_isolation(word: Str) -> Result[Isolation, Error] {
  match word {
    "native" => Ok(Native)
    "container" => Ok(Container)
    "vm" => Ok(Vm)
    else => Err(EnvironmentError.Refused(f"unknown isolation {word}"))
  }
}

## The word that boxes uses for a kind of isolation.
export pure isolation_name(isolation: Isolation) -> Str {
  match isolation {
    Native => "native"
    Container => "container"
    Vm => "vm"
  }
}

## Run boxes itself rather than a command inside, and return what it printed.
export proc manage(environment: Environment, words: List[Str], seconds: Int) -> Result[Str, Error] {
  tempdir kept {
    let reply = call(environment, words, bytes.from_text(""), Bounds(seconds:, bytes: SHORT.bytes), kept)?
    whole(reply, f"boxes {words.join(" ")}")?.utf8()?
  }
}

## Fail unless something separates the environment from its machine, or its owner allowed that nothing does.
export proc require_isolation(environment: Environment, allow_native: Bool) -> Result[Isolation, Error] {
  let found = json.decode(manage(environment, ["inspect", environment.name, "--json"], SHORT.seconds)?)?.require(Inspected)?
  let isolation = parse_isolation(found.isolation)?
  if isolation == Native and !allow_native {
    return Err(EnvironmentError.Refused(f"{environment.name} is a native environment, which isolates nothing: its commands run as you, on the host. Name it with --native to accept that"))
  }
  Ok(isolation)
}

## Run a line of shell in the workspace. Its output and errors come back together.
export proc command(environment: Environment, line: Str, bounds: Bounds) -> Result[Reply, Error] {
  script(environment, "exec 2>&1\nexec /bin/sh -c \"$1\"\n", [line], bytes.from_text(""), bounds)
}

## Run Git in the workspace. Its output and errors come back together.
export proc git(environment: Environment, words: List[Str], bounds: Bounds) -> Result[Reply, Error] {
  script(environment, "exec 2>&1\nexec git \"$@\"\n", words, bytes.from_text(""), bounds)
}

## The start of a file. `cut` says whether there is more.
export proc read(environment: Environment, location: Str, limit: Int) -> Result[Reply, Error] {
  let reply = script(environment, READ, [location, f"{limit + 1}"], bytes.from_text(""), Bounds(seconds: SHORT.seconds, bytes: limit))?
  if !reply.cut { let _ = whole(reply, location)? }
  Ok(reply)
}

## Replace a file, or make it and its directories.
export proc write(environment: Environment, location: Str, content: Bytes) -> Result[Unit, Error] {
  if content.len() > FILE_BYTES { return Err(EnvironmentError.Refused(f"{location}: more than {FILE_BYTES} bytes")) }
  let _ = whole(script(environment, WRITE, [location, f"{content.len()}"], content, SHORT)?, location)?
  Ok()
}

## Texts that a command ended with a NUL character each, which no name contains.
export pure separated(data: Bytes) -> List[Str] {
  let parts = text.decoded(data).split("\0")
  parts[..-1]
}

## What a directory holds, hidden entries included.
export proc list(environment: Environment, location: Str) -> Result[List[Entry], Error] {
  let found = whole(script(environment, LIST, [location], bytes.from_text(""), SHORT)?, location)?
  var entries: List[Entry] = []
  for item in separated(found) {
    let parts = item.split("/", 1)
    if parts.len() != 2 { return Err(EnvironmentError.Failed(f"{location}: its list has an unknown form")) }
    entries += [Entry(kind: parts[0], name: parts[1])]
  }
  Ok(entries)
}

## The lines that match an extended regular expression, in files that Git does not ignore.
export proc search(environment: Environment, pattern: Str, location: Str, bounds: Bounds) -> Result[Reply, Error] {
  let words = ["--literal-pathspecs", "grep", "-nIE", "--untracked", "--no-color", "-e", pattern, "--", location]
  let reply = script(environment, "exec git \"$@\"\n", words, bytes.from_text(""), bounds)?
  # Git grep reports with 1 that nothing matched.
  if reply.status != 1 and !reply.cut { let _ = whole(reply, "search")? }
  Ok(reply)
}
