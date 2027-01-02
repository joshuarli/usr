##! The rig the recovery, rollback and concurrency tests share: real sync processes started in their own sessions on a disposable home, one-shot gates they block at until released or killed, patched copies of the executor sources, and comparisons of the homes they leave.
##!
##! A replay never runs Python. Each home a Python run hands to XSH is restored from the recording of that run, and each home XSH hands to Python is checked against the recorded one (hand_over()).

use xsh_prepared as xp
use xsh_tools_builds as b
use xsh_tools_rig as rig
use xsh_home_capture as hc

## The executors a home can be handed between.
export enum Executor: Str { Python = "python", Xsh = "xsh" }

## Both executors, in the order the recordings were made.
export const EXECUTORS: List[Executor] = [.Python, .Xsh]
const CLAIM_KINDS = ["F", "D", "E", "K", "S"]
const STEPS = 30000
const LAYERS = [["base/.bashrc", "bash"], ["base/.config/mpv/mpv.conf", "mpv"], ["base/agent/.sym-dir", ""], ["base/agent/keep", "keep"],
                ["base/.agents/instructions/AGENTS.md", "agents"], ["base/.profile", "profile"]]
const STEADY_HIDDEN = [".sym-dir", ".bashrc", ".profile", ".config", ".agents", ".local", ".cache", ".claude"]
const GATE = r"""#!/bin/sh
gates='@GATES@'
[ -e "$gates/$1.armed" ] || exit 0
mkdir "$gates/$1.taken" 2>/dev/null || exit 0
printf '%s\n' "$$" > "$gates/$1.pid"
mv "$gates/$1.pid" "$gates/$1.reached"
exec dd if="$gates/$1.fifo" of=/dev/null bs=1 count=1 2>/dev/null
"""
const HOLD = r"""exec 3>"$1"
printf '\n' >&3
while kill -0 "$2" 2>/dev/null; do sleep 0.02; done
"""

## Whether this run starts the executor: a replay starts no Python.
export proc runnable(executor: Executor) -> Bool {
  executor == .Xsh
}

## The other executor.
export proc other(executor: Executor) -> Executor {
  if executor == .Python { .Xsh } else { .Python }
}

## The executor's name.
export proc label(executor: Executor) -> Str {
  if executor == .Python { "python" } else { "xsh" }
}

## One sync process started in its own session, its output in the logs directory.
export type Running = {executor: Executor, child: ProcessHandle, index: Int}

## One task's report line by name.
export type Report = Map[Map[Any]]

proc logs(c: xp.Case) -> Path {
  fp"{c.root}/logs"
}

proc gates(c: xp.Case) -> Path {
  fp"{c.root}/gates"
}

proc relock(c: xp.Case) -> Result[Unit, Error] {
  let triple = b.triple(c)?
  let location = fp"{c.root}/tools.lock.json"
  let lock = json.read(location)?.require(Map[Any])?
  var tools: Map[Any] = {}
  for pair in lock.get("tools")?.require(Map[Map[Any]])? {
    let assets = pair.value.get("assets")?.require(Map[Map[Any]])?
    xp.expect(assets.len() == 1, f"{pair.key} locks {assets.len()} assets")?
    var rekeyed: Map[Any] = {}
    for asset in assets { rekeyed = rekeyed.set(triple, asset.value.set("name", asset.value.get("name")?.require(Str)?.replace(asset.key, with: triple))) }
    tools = tools.set(pair.key, pair.value.set("assets", rekeyed))
  }
  location.write(json.encode(lock.set("tools", tools))?)
}

proc git_in_root(c: xp.Case, args: List[Str]) -> Result[Unit, Error] {
  let ran = xp.exec(["/usr/bin/git"] + args, rig.environment(c)?, c.root)?
  xp.expect(ran.code == 0, f"git {args.join(separator: " ")}: {ran.out}{ran.err}")
}

## Builds the disposable checkout: the tools fixture with the host files and layers the home graph commands read, a git repository over the layers, the gate script and the logs directory, as the Linux host the recordings were made on.
export proc open(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, home_files: true)?
  rig.signing_stubs(c)?
  rig.setenv(c, "SYNC_VERBOSE", "1")?
  rig.setenv(c, "SYNC_JOBS", "1")?
  for layer in LAYERS {
    let location = fp"{c.root}/dotfiles/{layer[0]}"
    location.parent().mkdir(parents: true)?
    location.write(layer[1])?
  }
  git_in_root(c, ["init", "-q", c.root.display()])?
  git_in_root(c, ["-C", c.root.display(), "add", "dotfiles"])?
  gates(c).mkdir()?
  rig.script(c, "bin/gate", GATE.replace("@GATES@", with: gates(c).display()))?
  logs(c).mkdir()?
  rig.use_platform(c, .Linux)?
  relock(c)
}

## Empties the home, reseeds its tool cache and empties the scratch directory.
export proc reset_home(c: xp.Case) -> Result[Unit, Error] {
  rig.reset_home(c)?
  let scratch = fp"{c.root}/tmp"
  scratch.remove()?
  scratch.mkdir()
}

proc pgid_of(pid: Int) -> Result[Int?, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/pgid"
  let status = process.run(process.command_argv("ps", ["ps", "-o", "pgid=", "-p", f"{pid}"], stdout: out, stderr: p"/dev/null"))?
  return Ok(null) when status.exit_code()? != 0
  let text = out.read_text()?.replace(" ", with: "").replace("\n", with: "")
  return Ok(null) when text == ""
  Ok(text.parse_int()?)
}

proc kill_gate(pid: Int) -> Result[Unit, Error] {
  let leader = pgid_of(pid)?
  let own = pgid_of(process.current_pid()?)?
  if let found = leader {
    if found != own { let _ = process.kill_group(found, "KILL") }
  }
  let _ = process.kill(pid, "KILL")
  Ok()
}

## SIGKILLs the process group of each process still blocked at a gate: executors start their children in groups of their own.
##
## A gate's reached marker exists only while its process blocks: releasing or disarming the gate removes it.
export proc kill_gates(c: xp.Case) -> Result[Unit, Error] {
  let found = fs.children(gates(c))? |> collect()
  for entry in found {
    continue when !entry.name.ends_with(".reached")
    kill_gate(entry.path.read_text()?.replace("\n", with: "").parse_int()?)?
    entry.path.remove()?
  }
  Ok()
}

## Removes the armed and reached markers of a gate and its taken claim.
export proc disarm(c: xp.Case, name: Str) -> Result[Unit, Error] {
  for suffix in ["armed", "reached"] { fp"{gates(c)}/{name}.{suffix}".remove()? }
  fp"{gates(c)}/{name}.taken".remove()?
  Ok()
}

## Arms a one-shot gate and returns the shell command a fake program runs to pass it.
export proc gate(c: xp.Case, name: Str) -> Result[Str, Error] {
  kill_gates(c)?
  disarm(c, name)?
  let fifo = fp"{gates(c)}/{name}.fifo"
  if !xp.has_entry(fifo) { fs.mkfifo(fifo, 0o600)? }
  fp"{gates(c)}/{name}.armed".write("")?
  Ok(f"sh '{c.root}/bin/gate' {name}")
}

proc count_started(c: xp.Case) -> Result[Int, Error] {
  Ok([each for each in (fs.children(logs(c))? |> collect()) if each.name.ends_with(".out")].len())
}

## Starts "sh sync ARGS" in its own session with the case environment.
export proc start(c: xp.Case, executor: Executor, args: List[Str]) -> Result[Running, Error] {
  let found = rig.environment(c)?
  xp.verify(found, c.root)?
  let index = count_started(c)?
  let words = ["/usr/bin/env", "-i"] + xp.assignments_for(found) + ["/bin/sh", f"{c.root}/sync"] + args
  let child = spawn process.command_argv("/usr/bin/env", words, cwd: c.root, stdin: p"/dev/null", stdout: fp"{logs(c)}/{index}.out",
                                          stderr: fp"{logs(c)}/{index}.err", new_session: true)?
  fp"{logs(c)}/{index}.pid".write(f"{child.pid}")?
  Ok(Running(executor: executor, child: child, index: index))
}

## The run's standard output and then standard error.
export proc output(c: xp.Case, running: Running) -> Result[Str, Error] {
  Ok(fp"{logs(c)}/{running.index}.out".read_text()? + fp"{logs(c)}/{running.index}.err".read_text()?)
}

## The exit status of the run (the negated signal number for a death by signal), or null while it still runs after waiting up to wait.
export proc exit_code(c: xp.Case, running: Running, patience: Duration = 1ms) -> Result[Int?, Error] {
  let place = fp"{logs(c)}/{running.index}.status"
  if xp.has_file(place) { return Ok(place.read_text()?.parse_int()?) }
  let done = process.wait_timeout([running.child], patience)?
  guard let finished = done else { return Ok(null) }
  let code = if finished.status.signaled() { 0 - finished.status.signal_number()? } else { finished.status.exit_code()? }
  place.write(f"{code}")?
  Ok(code)
}

## Polls until the gate has been reached; fails at once if the run exits first.
export proc reached(c: xp.Case, running: Running, name: Str) -> Result[Unit, Error] {
  for _ in range(STEPS) {
    return Ok() when xp.has_entry(fp"{gates(c)}/{name}.reached")
    let code = exit_code(c, running)?
    if code != null { return xp.fail(f"{label(running.executor)} exited {code} before gate {name}:\n{output(c, running)?}") }
    time.sleep(20ms)?
  }
  xp.fail(f"{label(running.executor)} did not reach gate {name}:\n{output(c, running)?}")
}

proc holds_lease(pid: Int) -> Result[Bool, Error] {
  let descriptors = fp"/proc/{pid}/fd"
  var names: List[Str] = []
  if xp.has_dir(descriptors) {
    let entry_list = fs.children(descriptors)? |> collect()
    for entry in entry_list {
      match entry.path.readlink() {
        Ok(target) => { names = names.push(target.display()) }
        Err(_) => {}
      }
    }
  } else {
    let scratch = fs.tempdir()?
    defer { scratch.close()? }
    let out = fp"{scratch.host_path()?}/files"
    let _ = process.run(process.command_argv("/usr/sbin/lsof", ["lsof", "-nP", "-a", "-p", f"{pid}", "-Fn"], stdout: out, stderr: p"/dev/null"))?
    for line in rig.lines_of(out.read_text()?) { if line.starts_with("n") { names = names.push(line[1..line.byte_len()]) } }
  }
  Ok([each for each in names if each.ends_with("/dl-owned.lock")].len() > 0)
}

## Polls until the run has the writer lease file open, which it only does to wait for or hold the lease.
export proc waiting_on_lease(c: xp.Case, running: Running) -> Result[Unit, Error] {
  for _ in range(STEPS) {
    return Ok() when holds_lease(running.child.pid)?
    let code = exit_code(c, running)?
    if code != null { return xp.fail(f"{label(running.executor)} exited {code} before the writer lease:\n{output(c, running)?}") }
    time.sleep(20ms)?
  }
  xp.fail(f"{label(running.executor)} did not reach the writer lease:\n{output(c, running)?}")
}

## Lets the process blocked at gate name continue: it reads one byte from the FIFO and exits.
##
## The FIFO stays open for writing until the gate has exited: on macOS a gate reader whose writer opened and closed the FIFO around the reader's own open was seen blocked in its read with neither data nor end of file.
export proc release_gate(c: xp.Case, name: Str) -> Result[Unit, Error] {
  let reached = fp"{gates(c)}/{name}.reached"
  let pid = reached.read_text()?.replace("\n", with: "")
  let status = process.run(process.command_argv("/bin/sh", ["/bin/sh", "-c", HOLD, "sh", f"{gates(c)}/{name}.fifo", pid], stdin: p"/dev/null", timeout: 600s))?
  xp.same_int(f"gate {name} did not pass", status.exit_code()?, 0)?
  reached.remove()
}

## SIGKILLs the run, then the gate it is blocked at and whatever else is left in its session.
export proc kill(c: xp.Case, running: Running) -> Result[Unit, Error] {
  let _ = process.kill(running.child.pid, "KILL")
  let _ = exit_code(c, running, 10s)?
  kill_gates(c)?
  let _ = process.kill_group(running.child.pid, "KILL")
  Ok()
}

## SIGKILLs every run that was started and never finished, and every gate still blocked.
export proc reap(c: xp.Case) -> Result[Unit, Error] {
  let entry_list = fs.children(logs(c))? |> collect()
  for entry in entry_list {
    continue when !entry.name.ends_with(".pid")
    let index = entry.name.replace(".pid", with: "")
    continue when xp.has_file(fp"{logs(c)}/{index}.status")
    let _ = process.kill(entry.path.read_text()?.parse_int()?, "KILL")
  }
  kill_gates(c)
}

## Waits for a run; status is the exit status it must have, or any status when any is set.
export proc finish(c: xp.Case, running: Running, status: Int = 0, any: Bool = false) -> Result[xp.Run, Error] {
  let code = exit_code(c, running, 600s)?
  guard let done = code else { return Err(xp.TestError.Failed(f"{label(running.executor)} did not finish:\n{output(c, running)?}")) }
  let ran = xp.Run(code: done, out: fp"{logs(c)}/{running.index}.out".read_text()?, err: fp"{logs(c)}/{running.index}.err".read_text()?)
  if !any { xp.expect(done == status, f"{label(running.executor)}: expected status {status}, got {done}: {ran.out}{ran.err}")? }
  xp.lacks("python was attempted", ran.err, "python-attempted")?
  Ok(ran)
}

## Starts a run and waits for it.
export proc complete(c: xp.Case, executor: Executor, args: List[Str], status: Int = 0, any: Bool = false) -> Result[xp.Run, Error] {
  finish(c, start(c, executor, args)?, status, any)
}

## The report's tasks by name.
export proc task_lines(ran: xp.Run) -> Result[Report, Error] {
  let rows = rig.lines_of(ran.out)
  let found = json.decode(rows[rows.len() - 1])?.require(Map[Any])?
  var named: Report = {}
  for task in found.get("tasks")?.require(List[Map[Any]])? { named = named.set(task.get("name")?.require(Str)?, task) }
  Ok(named)
}

## Runs with --json and maps each reported task name to its line.
export proc tasks(c: xp.Case, executor: Executor, args: List[Str], status: Int = 0, any: Bool = false) -> Result[Report, Error] {
  task_lines(complete(c, executor, args + ["--json"], status, any)?)
}

## The state a report gives the task, or an empty string when it has no such task.
export proc state_of(report: Report, name: Str) -> Result[Str, Error] {
  if name not in report { return Ok("") }
  Ok(report.get(name)?.get("state")?.require(Str)?)
}

## plan and doctor report every goal current and nothing in conflict.
export proc settled(c: xp.Case, executor: Executor, goals: List[Str]) -> Result[Unit, Error] {
  for command in ["plan", "doctor"] {
    let found = tasks(c, executor, [command], 0, command == "doctor")?
    var conflicts: List[Str] = []
    var open: List[Str] = []
    for pair in found {
      let state = state_of(found, pair.key)?
      if state == "conflict" { conflicts = conflicts.push(pair.key) }
    }
    for goal in goals {
      let state = state_of(found, goal)?
      if goal in found and state != "current" and state != "check" { open = open.push(goal) }
    }
    xp.same_json(f"{command} conflicts", conflicts, [])?
    xp.same_json(f"{command} goals", open, [])?
  }
  Ok()
}

proc indent_of(line: Str) -> Str {
  var count = 0
  while count < line.byte_len() and (line[count..count + 1] == " " or line[count..count + 1] == "\t") { count += 1 }
  line[0..count]
}

## Makes the copied executor source pass gate name beside the line containing anchor, which must be unique; only, when set, is the condition the call runs under.
export proc inject(c: xp.Case, source: Str, anchor: Str, name: Str, before: Bool = false, only: Str = "") -> Result[Unit, Error] {
  let place = fp"{c.root}/tools/sync/{source}"
  let saved = fp"{c.root}/originals/{source}"
  if !xp.has_file(saved) {
    saved.parent().mkdir(parents: true)?
    saved.write(place.read_text()?)?
  }
  var lines = place.read_text()?.split("\n")
  var found: List[Int] = []
  for index in range(lines.len()) { if anchor in lines[index] { found = found.push(index) } }
  xp.expect(found.len() == 1, f"{source}: {anchor}")?
  let call = "let _ = process.run(process.command_argv(\"sh\", [\"sh\", \"" + c.root.display() + "/bin/gate\", \"" + name + "\"]))?"
  let lead = indent_of(lines[found[0]])
  let statement = if only != "" { lead + "if " + only + " { " + call + " }" } else { lead + call }
  let at = if before { found[0] } else { found[0] + 1 }
  lines = lines[0..at] + [statement] + lines[at..lines.len()]
  place.write(lines.join(separator: "\n"))
}

## Puts the executor sources back as they were before any inject().
export proc restore_sources(c: xp.Case) -> Result[Unit, Error] {
  let saved = fp"{c.root}/originals"
  return Ok() when !xp.has_dir(saved)
  let entry_list = fs.children(saved)? |> collect()
  for entry in entry_list { fp"{c.root}/tools/sync/{entry.name}".write(entry.path.read_text()?)? }
  saved.remove()
}

## What a finished run never leaves: hidden staging names, per-process leases, journals and scratch.
export proc leftovers(c: xp.Case) -> Result[List[Str], Error] {
  let home = fp"{c.root}/home"
  var found: List[Str] = []
  for entry in fs.walk(home, hidden: true, gitignore: false)? {
    continue when entry.path == home
    let relative = entry.path.relative_to(home).display()
    continue when relative.starts_with(".local/share/buildlib/cache")
    let name = entry.name
    if (name.starts_with(".") and name not in STEADY_HIDDEN) or name.ends_with(".claims") or name.ends_with(".pending-links") or ".tmp" in name {
      found = found.push(relative)
    }
  }
  Ok(found |> sort() |> collect())
}

## The names in the scratch directory.
export proc scratch_files(c: xp.Case) -> Result[List[Str], Error] {
  let names = [each.name for each in fs.children(fp"{c.root}/tmp")? |> collect()]
  Ok(names |> sort() |> collect())
}

## The home in the form the tests compare: normalized names, links, directory modes, records and manifests as data, and file digests.
export proc snapshot(c: xp.Case) -> Result[Map[List[Any]], Error] {
  rig.snapshot(c, rig.rules()?)
}

proc record_lines(entry: List[Any]) -> List[Str] {
  return [] when entry[0] != "record" or entry.len() != 3
  match entry[2].require(List[Str]) {
    Ok(lines) => lines
    Err(_) => []
  }
}

proc split_claim(line: Str) -> List[Str] {
  let parts = line.split("\t", maxsplit: 1)
  if parts.len() == 1 { [parts[0], ""] } else { parts }
}

proc dropped(claims: List[List[Str]], kind: Str, location: Str) -> Bool {
  for each in claims {
    if kind == each[0] and (location == each[1] or location.starts_with(each[1] + "/")) { return true }
  }
  false
}

## The snapshot with these claims, or any of the same kind beneath their path, dropped from the record and its proofs, and without a record or proof file left empty.
export proc without_claims(c: xp.Case, home: Map[List[Any]], claims: List[List[Str]]) -> Result[Map[List[Any]], Error] {
  let bases = [[each[0], f"{c.root}/home/{each[1]}"] for each in claims]
  var kept: Map[List[Any]] = {}
  for pair in home {
    let entry = pair.value
    if entry[0] != "record" or entry.len() != 3 {
      kept = kept.set(pair.key, entry)
      continue
    }
    match entry[2].require(List[Str]) {
      Ok(lines) => {
        let remaining = [line for line in lines if !dropped(bases, split_claim(line)[0], split_claim(line)[1])]
        if remaining.len() > 0 {
          let row: List[Any] = [entry[0], entry[1], remaining]
          kept = kept.set(pair.key, row)
        }
      }
      Err(_) => {
        let document = entry[2].require(Map[Any])?
        var proofs: Map[Any] = {}
        for proof in document.get("entries")?.require(Map[Map[Any]])? {
          if !dropped(bases, proof.value.get("kind")?.require(Str)?, proof.key) { proofs = proofs.set(proof.key, proof.value) }
        }
        if proofs.len() > 0 {
          let row: List[Any] = [entry[0], entry[1], document.set("entries", proofs)]
          kept = kept.set(pair.key, row)
        }
      }
    }
  }
  Ok(kept)
}

proc has_lines(entry: List[Any]) -> Bool {
  return false when entry[0] != "record" or entry.len() != 3
  match entry[2].require(List[Str]) {
    Ok(_) => true
    Err(_) => false
  }
}

## The snapshot with each ownership record's lines sorted: a run that records a claim it could not record before activating it appends it.
export proc ordered(home: Map[List[Any]]) -> Map[List[Any]] {
  var found: Map[List[Any]] = {}
  for pair in home {
    let lines = record_lines(pair.value)
    if has_lines(pair.value) {
      let sorted_lines = lines |> sort() |> collect()
      let row: List[Any] = [pair.value[0], pair.value[1], sorted_lines]
      found = found.set(pair.key, row)
    } else {
      found = found.set(pair.key, pair.value)
    }
  }
  found
}

## The claims of kinds in the uninterrupted run's record whose paths exist in home but whose record lacks them: what a killed Python run created and no later run records.
export proc unrecorded(c: xp.Case, home: Map[List[Any]], reference: Map[List[Any]], kinds: List[Str]) -> Result[List[List[Str]], Error] {
  var recorded: List[Str] = []
  for pair in home { recorded = recorded + record_lines(pair.value) }
  let base = f"{c.root}/home/"
  var found: List[List[Str]] = []
  for pair in reference {
    for line in record_lines(pair.value) {
      let claim = split_claim(line)
      if claim[0] in kinds and line not in recorded and xp.has_entry(Path(claim[1])) {
        found = found.push([claim[0], if claim[1].starts_with(base) { claim[1][base.byte_len()..claim[1].byte_len()] } else { claim[1] }])
      }
    }
  }
  Ok(found)
}

## What uninstall would refuse: a recorded path that exists without a verified fingerprint matching the test's reference.
export proc unverified(c: xp.Case) -> Result[List[Str], Error] {
  var found: List[Str] = []
  var owned: List[Path] = []
  for entry in fs.walk(fp"{c.root}/home", hidden: true, gitignore: false)? { if entry.name == "dl-owned" { owned = owned.push(entry.path) } }
  for record in owned {
    let manifest = fp"{record}.verified.json"
    let proofs: Map[Any] = if xp.has_file(manifest) { json.read(manifest)?.require(Map[Any])?.get("entries")?.require(Map[Any])? } else { {} }
    var claims: List[Str] = []
    for line in rig.lines_of(record.read_text()?) {
      let claim = split_claim(line)
      if "\t" in line and claim[0] in CLAIM_KINDS and claim[1] != "" and line not in claims { claims = claims.push(line) }
    }
    let line_list = claims |> sort() |> collect()
    for line in line_list {
      let claim = split_claim(line)
      continue when claim[0] == "E"
      let kind = claim[0].require(xp.ClaimKind)?
      let identity = xp.fingerprint(Path(claim[1]), kind)?
      continue when identity == null
      let want: Map[Any] = {kind: claim[0], fingerprint: identity ?? ""}
      if json.encode(proofs.get(claim[1]) ?? null)? != json.encode(want)? { found = found.push(f"{claim[0]} {claim[1]}") }
    }
  }
  Ok(found)
}

## The home a run of each command leaves after an uninterrupted run by executor, from the home reset and prepared as prepare did.
export proc reference(c: xp.Case, executor: Executor, commands: List[List[Str]]) -> Result[Map[List[Any]], Error] {
  for command in commands { let _ = complete(c, executor, command)? }
  snapshot(c)
}

## Hands the home from the previous step's executor to the next: where Python hands it to XSH it is restored from the recorded run, and where XSH hands it to Python it is checked against the recorded one.
export proc hand_over(c: xp.Case, previous: Executor?, executor: Executor) -> Result[Unit, Error] {
  let home = fp"{c.root}/home"
  if previous == .Python and executor == .Xsh { hc.restore(xp.given(c.fixture)?, home, c.root)? }
  if previous == .Xsh and executor == .Python { xp.check(c.fixture, hc.capture(home, c.root)?)? }
  Ok()
}

## Asserts that two snapshots are equal, in any key order.
export proc same_home(label: Str, got: Map[List[Any]], want: Map[List[Any]]) -> Result[Unit, Error] {
  let first = json.encode(got)?
  let second = json.encode(want)?
  xp.expect(first == second, f"{label}: homes differ")
}
